import Foundation
import Testing
@testable import QingMail

struct MIMEParserTests {
    @Test
    func decodesEncodedHeadersAndAddresses() {
        let subject = HeaderDecoder.decode("=?UTF-8?B?5L2g5aW977yM6L+Z5piv5LiA5bCB6YKu5Lu2?=")
        #expect(subject == "你好，这是一封邮件")

        let addresses = HeaderDecoder.parseAddressList(
            "\"Doe, Jane\" <jane@example.com>, =?UTF-8?Q?=E6=9D=8E=E9=9B=B7?= <li@example.cn>"
        )
        #expect(addresses.count == 2)
        #expect(addresses[0].name == "Doe, Jane")
        #expect(addresses[0].address == "jane@example.com")
        #expect(addresses[1].name == "李雷")
    }

    @Test
    func quotedPrintableSoftBreaks() {
        let raw = Data("hello=20world=\r\nagain".utf8)
        let decoded = HeaderDecoder.decodeQuotedPrintable(raw)
        #expect(String(decoding: decoded, as: UTF8.self) == "hello worldagain")
    }

    @Test
    func decodesQEncodedWordUnderscoresAsSpaces() {
        let decoded = HeaderDecoder.decode("=?UTF-8?Q?hello_world?=")
        #expect(decoded == "hello world")
    }

    @Test
    func decodesEncodedAddressWithoutAngleBrackets() throws {
        let sender = try #require(
            HeaderDecoder.parseSingleAddress(
                "=?utf-8?q?forms=40example=2Ecom?="
            )
        )

        #expect(sender.name == nil)
        #expect(sender.address == "forms@example.com")
        #expect(sender.shortName == "forms")
    }

    @Test
    func decodesEncodedRecipientAddressList() {
        let addresses = HeaderDecoder.parseAddressList(
            "=?utf-8?q?alice=40example=2Ecom=2Cbob=40example=2Eorg?="
        )

        #expect(addresses.map(\.address) == [
            "alice@example.com",
            "bob@example.org"
        ])
        #expect(addresses.allSatisfy { $0.name == nil })
    }

    @Test
    func multipartAlternativePrefersHTMLAndInlinesCIDImage() {
        let source = """
        From: Alice <alice@example.com>
        To: Bob <bob@example.com>
        Subject: =?UTF-8?B?5L2g5aW9?=
        MIME-Version: 1.0
        Content-Type: multipart/alternative; boundary="OUTER"

        --OUTER
        Content-Type: text/plain; charset=utf-8
        Content-Transfer-Encoding: quoted-printable

        Plain =E4=BD=A0=E5=A5=BD
        --OUTER
        Content-Type: multipart/related; boundary="INNER"

        --INNER
        Content-Type: text/html; charset=utf-8
        Content-Transfer-Encoding: base64

        PGh0bWw+PGJvZHk+PHA+SGVsbG88L3A+PGltZyBzcmM9ImNpZDppbWcxIj48L2JvZHk+PC9odG1sPg==
        --INNER
        Content-Type: image/png
        Content-ID: <img1>
        Content-Transfer-Encoding: base64
        Content-Disposition: inline; filename="pixel.png"

        iVBORw0KGgo=
        --INNER--
        --OUTER--
        """

        let body = MIMEParser.parseMessage(Data(source.utf8))
        #expect(body.html?.contains("<p>Hello</p>") == true)
        #expect(body.html?.contains("data:image/png;base64,") == true)
        #expect(body.attachmentCount == 0)
        #expect(!body.hasRemoteImages)
    }

    @Test
    func extractsAttachmentsAlongsideNestedInlineImages() throws {
        let source = """
        Content-Type: multipart/mixed; boundary="MIX"

        --MIX
        Content-Type: multipart/related; boundary="RELATED"

        --RELATED
        Content-Type: multipart/alternative; boundary="ALTERNATIVE"

        --ALTERNATIVE
        Content-Type: text/plain; charset=utf-8

        Body text
        --ALTERNATIVE
        Content-Type: text/html; charset=utf-8

        <p>HTML body</p><img src="cid:preview@example.test">
        --ALTERNATIVE--
        --RELATED
        Content-Type: image/png
        Content-ID: <preview@example.test>
        Content-Disposition: inline; filename="preview.png"
        Content-Transfer-Encoding: base64

        iVBORw0KGgo=
        --RELATED--
        --MIX
        Content-Type: application/pdf
        Content-Disposition: attachment; filename="report.pdf"
        Content-Transfer-Encoding: base64

        JVBERi0xLjQK
        --MIX--
        """

        let body = MIMEParser.parseMessage(Data(source.utf8))
        let html = try #require(body.html)
        #expect(body.plain?.trimmingCharacters(in: .whitespacesAndNewlines) == "Body text")
        #expect(html.contains("<p>HTML body</p>"))
        #expect(html.contains(#"src="data:image/png;base64,iVBORw0KGgo=""#))
        #expect(body.attachments.count == 1)
        #expect(body.attachmentCount == 1)

        let attachment = try #require(body.attachments.first)
        #expect(attachment.filename == "report.pdf")
        #expect(attachment.contentType == "application/pdf")
        #expect(attachment.data == Data("%PDF-1.4\n".utf8))
    }

    @Test(arguments: [
        (
            "filename*0*=utf-8''%E8%B5%84%E4%BA%A7%E4%BA%A4%E6%98%93%E6%95%B0%E6%8D%AE;\n"
                + " filename*1*=%E6%8A%A5%E8%A1%A8_20261201090221.xlsx",
            "资产交易数据报表_20261201090221.xlsx"
        ),
        ("filename*=UTF-8''%E6%8A%A5%E8%A1%A8%20%E6%B5%8B%E8%AF%95.xlsx", "报表 测试.xlsx"),
        (#"filename="monthly report.xlsx""#, "monthly report.xlsx"),
        (#"filename="=?UTF-8?Q?=E6=8A=A5=E5=91=8A.xlsx?=""#, "报告.xlsx"),
        (#"filename="=?UTF-8?Q?monthly_?= =?UTF-8?Q?report.xlsx?=""#, "monthly report.xlsx"),
        ("filename*1*=%8A%A5%E5%91%8A.xlsx; filename*0*=UTF-8''%E6", "报告.xlsx"),
        (
            #"filename="fallback.xlsx"; filename*0*=UTF-8''%E6%8A%A; filename*1*=5%E5%91%8A.xlsx"#,
            "fallback.xlsx"
        ),
        (
            #"filename="fallback.xlsx"; filename*0*=UTF-8''report%GG; filename*1*=.xlsx"#,
            "fallback.xlsx"
        ),
        (
            #"filename="fallback.xlsx"; filename*0*=UTF-8''report; filename*2*=.xlsx"#,
            "fallback.xlsx"
        ),
        (
            #"filename="fallback.xlsx"; filename*1*=partial.xlsx"#,
            "fallback.xlsx"
        ),
        (
            #"filename="fallback.xlsx"; filename*0*=UTF-8''partial; filename*\#(Int.max)*=.xlsx"#,
            "fallback.xlsx"
        ),
        (
            #"filename="fallback.xlsx"; filename*\#(Int.max)0*=partial.xlsx"#,
            "fallback.xlsx"
        ),
        (
            #"filename="fallback.xlsx"; filename*0*=UTF-8''first.xlsx; filename*0*=UTF-8''second.xlsx"#,
            "fallback.xlsx"
        ),
        (#"filename="fallback.xlsx"; filename*=UTF-8''report%QZ.xlsx"#, "fallback.xlsx"),
        (#"filename="fallback.xlsx"; filename*=UTF-8''%FF.xlsx"#, "fallback.xlsx"),
        ("filename*=UTF-8''%3D%3FUTF-8%3FQ%3Ffixture_literal%3F%3D.xlsx", "=?UTF-8?Q?fixture_literal?=.xlsx")
    ])
    func decodesAttachmentFilenames(_ parameters: String, expectedFilename: String) throws {
        let contentType = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
        let payload = Data([0x50, 0x4b, 0x03, 0x04, 0x00, 0xff])
        let source = """
        MIME-Version: 1.0
        Content-Type: multipart/mixed; boundary="MIX"

        --MIX
        Content-Type: text/plain; charset=utf-8

        See the attached report.
        --MIX
        Content-Type: \(contentType)
        Content-Disposition: attachment;
         \(parameters)
        Content-Transfer-Encoding: base64

        \(payload.base64EncodedString())
        --MIX--
        """.replacingOccurrences(of: "\n", with: "\r\n")

        let body = MIMEParser.parseMessage(Data(source.utf8))
        #expect(body.attachmentCount == 1)
        let attachment = try #require(body.attachments.first)
        #expect(attachment.filename == expectedFilename)
        #expect(attachment.contentType == contentType)
        #expect(attachment.data == payload)
    }

    @Test(arguments: [#"filename="""#, #"filename="  ""#])
    func fallsBackToContentTypeNameWhenFilenameIsEmpty(_ filename: String) throws {
        let payload = Data([0x00, 0x41])
        let source = Self.part([
            #"Content-Type: application/pdf; name="fallback.pdf""#,
            "Content-Disposition: attachment; \(filename)",
            "Content-Transfer-Encoding: binary"
        ], payload)

        let body = MIMEParser.parseMessage(source)
        try #require(body.attachmentCount == 1)
        #expect(body.attachments[0].filename == "fallback.pdf")
        #expect(body.attachments[0].contentType == "application/pdf")
        #expect(body.attachments[0].data == payload)
    }

    @Test
    func usesTheSafeSavedFilenameForDisplay() throws {
        let encodedName = "UTF-8''..%2Ffiles%5C...review%3Afinal%01%E2%80%AE%E2%81%A0.pdf"
        let source = Self.part([
            "Content-Type: application/pdf",
            "Content-Disposition: attachment; filename*=\(encodedName)"
        ], "PDF")

        let body = MIMEParser.parseMessage(source)
        let attachment = try #require(body.attachments.first)
        #expect(attachment.filename == "review_final.pdf")
        #expect(AttachmentPolicy.sanitizedFilename(attachment.filename, fallback: "attachment") == attachment.filename)
    }

    @Test(arguments: [false, true])
    func limitsTheDisplayedFilenameInUTF8AndPreservesItsExtension(_ oversizedGrapheme: Bool) throws {
        let stem = oversizedGrapheme
            ? "a" + String(repeating: "\u{0301}", count: 150)
            : String(repeating: "表", count: 100)
        let source = Self.part([
            "Content-Type: application/octet-stream",
            "Content-Disposition: attachment; filename=\"\(stem).xlsx\""
        ], "sheet")

        let body = MIMEParser.parseMessage(source)
        let attachment = try #require(body.attachments.first)
        #expect(attachment.filename.utf8.count <= 255)
        #expect(attachment.filename.hasSuffix(".xlsx"))
        #expect(!attachment.filename.hasPrefix("."))
        #expect(AttachmentPolicy.sanitizedFilename(attachment.filename, fallback: "attachment") == attachment.filename)
        if !oversizedGrapheme {
            #expect(attachment.filename == String(repeating: "表", count: 83) + ".xlsx")
        }
    }

    @Test(arguments: [
        ("binary", "\r"), ("binary", "\n"), ("binary", "\r\n"), ("binary", "\r\n\r\n"),
        ("7bit", "\r\n"), ("7bit", "\r\n\r\n")
    ], [false, true])
    func preservesAttachmentLineEndingsBeforeTheBoundary(
        _ fixture: (transferEncoding: String, ending: String),
        _ attachmentLast: Bool
    ) throws {
        let prefix = fixture.transferEncoding == "binary" ? Data([0xff, 0x00, 0x41]) : Data("A".utf8)
        let payload = prefix + Data(fixture.ending.utf8)
        let part = Self.part([
            "Content-Type: application/octet-stream",
            #"Content-Disposition: attachment; filename="sample.bin""#,
            "Content-Transfer-Encoding: \(fixture.transferEncoding)"
        ], payload)
        let message = Self.part(["Content-Type: text/plain"], "Message body")
        let parts = attachmentLast ? [message, part] : [part, message]

        let body = MIMEParser.parseMessage(Self.multipart(transferEncoding: fixture.transferEncoding, parts: parts))
        #expect(body.plain == "Message body")
        try #require(body.attachmentCount == 1)
        #expect(body.attachments[0].data == payload)
    }

    @Test
    func stopsAtTheFirstClosingBoundary() {
        let hidden = Self.part([
            "Content-Type: application/octet-stream",
            #"Content-Disposition: attachment; filename="epilogue.bin""#
        ], "This is epilogue text.")
        let epilogue = Data("--MIX\r\n".utf8) + hidden + Data("\r\n--MIX--\r\n".utf8)
        let source = Self.multipart(
            parts: [Self.part(["Content-Type: text/plain"], "Message body")],
            epilogue: epilogue
        )

        let body = MIMEParser.parseMessage(source)
        #expect(body.plain == "Message body")
        #expect(body.attachments.isEmpty)
    }

    @Test
    func acceptsAnEmptyHeaderBlockAndAnEmptyAttachmentBody() async throws {
        let emptyAttachment = Self.part([
            "Content-Type: application/octet-stream",
            #"Content-Disposition: attachment; filename="empty.bin""#,
            "Content-Transfer-Encoding: base64"
        ], Data())
        let source = Self.multipart(parts: [Self.part([], "Headerless body"), emptyAttachment])
        let body = MIMEParser.parseMessage(source)

        #expect(body.plain == "Headerless body")
        try #require(body.attachmentCount == 1)
        let attachment = body.attachments[0]
        #expect(attachment.filename == "empty.bin")
        #expect(attachment.data.isEmpty)
        #expect(attachment.isAvailable)
        #expect(attachment.unavailableReason == nil)

        let root = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let opener = AttachmentOpener(rootDirectory: root.appendingPathComponent("opening"))
        let saved = root.appendingPathComponent(attachment.filename)
        try await opener.save(attachment, to: saved)
        #expect(try Data(contentsOf: saved) == Data())
    }

    @Test
    func decodesWrappedBase64IntoTheOriginalBytes() throws {
        let part = Self.part([
            "Content-Type: application/octet-stream",
            #"Content-Disposition: attachment; filename="sample.bin""#,
            "Content-Transfer-Encoding: base64"
        ], "AAH/\r\nAg==")
        let body = MIMEParser.parseMessage(Self.multipart(parts: [part]))

        try #require(body.attachmentCount == 1)
        #expect(body.attachments[0].data == Data([0x00, 0x01, 0xff, 0x02]))
    }

    @Test(arguments: [
        ("base64", "QQ==!"),
        ("base64", "Q=Q="),
        ("base64", "QUJ"),
        ("x-qingmail-fixture", "raw attachment")
    ])
    func keepsUndecodableAttachmentsVisibleWithoutReturningEncodedBytes(
        _ transferEncoding: String,
        _ encodedBody: String
    ) async throws {
        let part = Self.part([
            "Content-Type: application/pdf",
            #"Content-Disposition: attachment; filename="sample.pdf""#,
            "Content-Transfer-Encoding: \(transferEncoding)"
        ], encodedBody)
        let body = MIMEParser.parseMessage(Self.multipart(parts: [part]))

        try #require(body.attachmentCount == 1)
        let attachment = body.attachments[0]
        #expect(attachment.filename == "sample.pdf")
        #expect(attachment.data.isEmpty)
        #expect(!attachment.isAvailable)
        let reason = try #require(attachment.unavailableReason)
        #expect(!reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        if transferEncoding != "base64" {
            #expect(attachment.contentType == "application/octet-stream")
        }

        let root = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let opener = AttachmentOpener(rootDirectory: root.appendingPathComponent("opening"))
        let saved = root.appendingPathComponent(attachment.filename)
        let openError = await #expect(throws: AttachmentOpenError.self) {
            _ = try await opener.prepareTemporaryFile(for: attachment, accountID: UUID())
        }
        let saveError = await #expect(throws: AttachmentOpenError.self) {
            try await opener.save(attachment, to: saved)
        }
        #expect(openError?.localizedDescription.contains(reason) == true)
        #expect(saveError?.localizedDescription.contains(reason) == true)
        #expect(!FileManager.default.fileExists(atPath: saved.path))
    }

    @Test
    func quotedPrintableRemovesOnlyUnencodedTrailingWhitespaceAndSoftLineBreaks() throws {
        let encoded = "first=20line = \t\r\ncontinues \t\r\nsecond=20=09 \t"
        let part = Self.part([
            "Content-Type: text/plain; charset=us-ascii",
            #"Content-Disposition: attachment; filename="sample.txt""#,
            "Content-Transfer-Encoding: quoted-printable"
        ], encoded)
        let body = MIMEParser.parseMessage(Self.multipart(parts: [part]))

        try #require(body.attachmentCount == 1)
        #expect(body.attachments[0].data == Data("first line continues\r\nsecond \t".utf8))
    }

    @Test
    func countsImageAttachmentWithContentID() {
        let source = """
        Content-Type: multipart/mixed; boundary="MIX"

        --MIX
        Content-Type: text/plain; charset=utf-8

        See the attached photo.
        --MIX
        Content-Type: text/html; charset=utf-8

        <p>See the attached photo.</p><img src="cid:photo@example.com">
        --MIX
        Content-Type: image/png
        Content-ID: <photo@example.com>
        Content-Disposition: attachment; filename="photo.png"
        Content-Transfer-Encoding: base64

        iVBORw0KGgo=
        --MIX--
        """
        let body = MIMEParser.parseMessage(Data(source.utf8))
        #expect(body.attachmentCount == 1)
        #expect(body.attachments.first?.filename == "photo.png")
        #expect(body.attachments.first?.contentType == "image/png")
        #expect(body.attachments.first?.data == Data([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]))
        #expect(body.html?.contains(#"src="cid:photo@example.com""#) == true)
    }

    @Test
    func keepsUnreferencedAndEmptyCIDImagesAsAttachments() throws {
        let htmlPart = Self.part(
            ["Content-Type: text/html"],
            #"<p>Chosen body</p><img src="cid:empty@example.test">"#
        )
        let unused = Self.cidImage("unused", "unused.png", "AQ==")
        let empty = Self.cidImage("empty", "empty.png", "")
        let body = MIMEParser.parseMessage(Self.multipart(
            "related", parameters: #"; type="text/html""#, parts: [htmlPart, unused, empty]
        ))

        let html = try #require(body.html)
        #expect(html.contains("<p>Chosen body</p>"))
        #expect(!html.contains("data:image/png;base64,"))
        #expect(body.attachments.map(\.filename) == ["unused.png", "empty.png"])
        #expect(body.attachments.map(\.data) == [Data([0x01]), Data()])
    }

    @Test(arguments: ["mixed", "alternative"])
    func usesCIDResourcesFromTheSelectedBodyBranch(_ subtype: String) {
        let first = Self.multipart("related", boundary: "FIRST", parameters: #"; type="text/html""#, parts: [
            Self.part(["Content-Type: text/html"], #"<p>First body</p><img src="cid:shared@example.test">"#),
            Self.cidImage("shared", "first.png", "AQ==")
        ])
        let second = Self.multipart("related", boundary: "SECOND", parameters: #"; type="text/html""#, parts: [
            Self.part(["Content-Type: text/html"], #"<p>Second body</p><img src="cid:shared@example.test">"#),
            Self.cidImage("shared", "second.png", "Ag==")
        ])
        let body = MIMEParser.parseMessage(Self.multipart(subtype, parts: [first, second]))

        if subtype == "mixed" {
            #expect(body.html == #"<p>First body</p><img src="data:image/png;base64,AQ==">"#)
            #expect(body.attachments.map(\.filename) == ["second.png"])
            #expect(body.attachments.map(\.data) == [Data([0x02])])
        } else {
            #expect(body.html == #"<p>Second body</p><img src="data:image/png;base64,Ag==">"#)
            #expect(body.attachments.isEmpty)
        }
    }

    @Test
    func selectsTheRelatedRootNamedByStart() throws {
        let first = Self.part(["Content-Type: text/html", "Content-ID: <first@example.test>"], "<p>First body</p>")
        let last = Self.part(["Content-Type: text/html", "Content-ID: <last@example.test>"], "<p>Last body</p>")
        let chosen = Self.part(
            ["Content-Type: text/html", "Content-ID: <chosen@example.test>"],
            #"<p>Related root</p><img src="cid:asset@example.test">"#
        )
        let asset = Self.part([
            #"Content-Type: image/png; name="asset.png""#,
            "Content-ID: <asset@example.test>",
            "Content-Transfer-Encoding: base64"
        ], "AQ==")
        let source = Self.multipart(
            "related",
            parameters: #"; start="<chosen@example.test>"; type="text/html""#,
            parts: [first, chosen, last, asset]
        )

        let body = MIMEParser.parseMessage(source)
        let html = try #require(body.html)
        #expect(html.contains("<p>Related root</p>"))
        #expect(!html.contains("<p>First body</p>"))
        #expect(!html.contains("<p>Last body</p>"))
        #expect(html.contains(#"src="data:image/png;base64,AQ==""#))
        #expect(!body.attachments.contains { $0.filename == "asset.png" })
    }

    @Test
    func usesTheFirstRelatedPartWhenStartIsAbsent() {
        let root = Self.cidImage("root", "root.png", "AQ==")
        let later = Self.part(["Content-Type: text/html"], "<p>Other related part</p>")
        let source = Self.multipart("related", parameters: #"; type="image/png""#, parts: [root, later])
        let body = MIMEParser.parseMessage(source)

        #expect(body.html == nil)
        #expect(body.plain == nil)
        #expect(body.attachments.map(\.filename) == ["root.png"])
        #expect(body.attachments.map(\.data) == [Data([0x01])])
    }

    @Test
    func leavesACIDInOrdinaryHTMLTextUnchanged() {
        let text = "<p>Reference cid:asset@example.test is ordinary text.</p>"
        let html = Self.part(["Content-Type: text/html"], text)
        let asset = Self.cidImage("asset", "asset.png", "AQ==")
        let body = MIMEParser.parseMessage(Self.multipart(
            "related", parameters: #"; type="text/html""#, parts: [html, asset]
        ))

        #expect(body.html == text)
        #expect(body.attachments.map(\.filename) == ["asset.png"])
        #expect(body.attachments.map(\.data) == [Data([0x01])])
    }

    @Test
    func showsNamedInlineTextAsTheBody() {
        let inline = Self.part([
            "Content-Type: text/plain; charset=utf-8",
            #"Content-Disposition: inline; filename="note.txt""#
        ], "Inline text")

        let body = MIMEParser.parseMessage(Self.multipart(parts: [inline]))
        #expect(body.plain == "Inline text")
        #expect(body.attachments.isEmpty)
    }

    @Test
    func keepsNamedTextWithAnUnknownDispositionAsAnAttachment() throws {
        let payload = Data("Downloadable text".utf8)
        let unknown = Self.part([
            "Content-Type: text/plain",
            #"Content-Disposition: x-qingmail-fixture; filename="note.txt""#
        ], payload)
        let message = Self.part(["Content-Type: text/plain"], "Message body")
        let body = MIMEParser.parseMessage(Self.multipart(parts: [unknown, message]))

        #expect(body.plain == "Message body")
        try #require(body.attachmentCount == 1)
        #expect(body.attachments[0].filename == "note.txt")
        #expect(body.attachments[0].contentType == "text/plain")
        #expect(body.attachments[0].data == payload)
    }

    @Test
    func keepsExplicitMultipartAttachmentOpaque() throws {
        let payload = Data("--PACK\r\nContent-Type: text/html\r\n\r\n<p>Inside bundle</p>\r\n--PACK--\r\n".utf8)
        let attached = Self.part([
            "Content-Type: multipart/mixed; boundary=PACK",
            #"Content-Disposition: attachment; filename="bundle.mime""#
        ], payload)
        let outer = Self.part(["Content-Type: text/plain"], "Outer text")
        let source = Self.multipart(parts: [outer, attached])
        let entity = MIMEParser.parseEntity(source)
        try #require(entity.children.count == 2)
        #expect(entity.children[1].children.isEmpty)
        #expect(entity.children[1].body == payload)

        let body = MIMEParser.parseMessage(source)
        #expect(body.plain == "Outer text")
        #expect(body.html == nil)
        try #require(body.attachmentCount == 1)
        #expect(body.attachments[0].filename == "bundle.mime")
        #expect(body.attachments[0].contentType == "multipart/mixed")
        #expect(body.attachments[0].data == payload)
    }

    @Test(arguments: [false, true])
    func keepsAnAttachedEmailSeparateFromTheBody(_ usesDigestDefault: Bool) throws {
        let inner = Self.part(["Subject: Forwarded message", "Content-Type: text/html"], "<p>Inner body</p>\r\n")
        let attached: Data
        if usesDigestDefault {
            attached = Self.multipart("digest", boundary: "DIGEST", parts: [Self.part([], inner)])
        } else {
            attached = Self.part([
                "Content-Type: message/rfc822",
                #"Content-Disposition: attachment; filename="forwarded.eml""#
            ], inner)
        }
        let outer = Self.part(["Content-Type: text/plain"], "Outer text")
        let body = MIMEParser.parseMessage(Self.multipart(parts: [outer, attached]))

        #expect(body.plain == "Outer text")
        #expect(body.html == nil)
        try #require(body.attachmentCount == 1)
        #expect(body.attachments[0].contentType == "message/rfc822")
        #expect(body.attachments[0].data == inner)
    }

    @Test
    func exposesAMultipartPartWithoutABoundary() throws {
        let payload = Data("Unparsed multipart data\r\n".utf8)
        let unparsed = Self.part(["Content-Type: multipart/mixed"], payload)
        let outer = Self.part(["Content-Type: text/plain"], "Outer text")
        let source = Self.multipart(parts: [outer, unparsed])
        let entity = MIMEParser.parseEntity(source)
        try #require(entity.children.count == 2)
        #expect(entity.children[1].children.isEmpty)
        #expect(entity.children[1].body == payload)

        let body = MIMEParser.parseMessage(source)
        #expect(body.plain == "Outer text")
        #expect(body.attachments.map(\.contentType) == ["multipart/mixed"])
        #expect(body.attachments.map(\.data) == [payload])
    }

    @Test
    func exposesTheMultipartPartAtTheNestingLimit() throws {
        let payload = Data("--DEEPEST\r\nContent-Type: text/html\r\n\r\n<p>Past the depth limit</p>\r\n--DEEPEST--\r\n".utf8)
        var nested = Self.part(["Content-Type: multipart/mixed; boundary=DEEPEST"], payload)
        for depth in (0..<MIMEParser.maxMultipartDepth).reversed() {
            nested = Self.multipart(boundary: "N\(depth)-END", parts: [nested])
        }

        var entity = MIMEParser.parseEntity(nested)
        for _ in 0..<MIMEParser.maxMultipartDepth {
            try #require(entity.children.count == 1)
            entity = entity.children[0]
        }
        #expect(entity.children.isEmpty)
        #expect(entity.body == payload)

        let body = MIMEParser.parseMessage(nested)
        #expect(body.html == nil)
        #expect(body.attachments.map(\.contentType) == ["multipart/mixed"])
        #expect(body.attachments.map(\.data) == [payload])
    }

    @Test
    func ignoresEmptyHTMLWhenChoosingTheSupportedAlternative() {
        let plain = Self.part(["Content-Type: text/plain"], "Plain fallback")
        let empty = Self.part(["Content-Type: text/html"], Data())
        let supported = Self.part(["Content-Type: text/html"], "<p>HTML alternative</p>")
        let body = MIMEParser.parseMessage(Self.multipart("alternative", parts: [plain, empty, supported, empty]))

        #expect(body.html == "<p>HTML alternative</p>")
        #expect(body.plain == "Plain fallback")
        #expect(body.attachments.isEmpty)
    }

    @Test(arguments: [("mixed", "<p>First</p>"), ("alternative", "<p>Last</p>")])
    func selectsNonemptyHTMLInContainerOrder(_ subtype: String, expected: String) {
        let first = Self.part(["Content-Type: text/html"], "<p>First</p>")
        let last = Self.part(["Content-Type: text/html"], "<p>Last</p>")
        let body = MIMEParser.parseMessage(Self.multipart(subtype, parts: [first, last]))

        #expect(body.html == expected)
    }

    @Test
    func opensAndSavesSameNamedAttachmentsWithIndependentBytes() async throws {
        let headers = [
            "Content-Type: application/octet-stream",
            "Content-Disposition: attachment; filename*=UTF-8''folder%2F...sample%3Adata%01%E2%80%AE.bin",
            "Content-Transfer-Encoding: base64"
        ]
        let first = Self.part(headers, "AAE=")
        let second = Self.part(headers, "AgM=")
        let body = MIMEParser.parseMessage(Self.multipart(parts: [first, second]))
        let expected = [Data([0x00, 0x01]), Data([0x02, 0x03])]
        let expectedNames = ["sample_data.bin", "sample_data.bin"]

        #expect(body.attachments.map(\.filename) == expectedNames)
        #expect(body.attachments.map(\.data) == expected)
        #expect(Set(body.attachments.map(\.id)).count == 2)

        let root = try Self.temporaryDirectory()
        let opener = AttachmentOpener(rootDirectory: root.appendingPathComponent("opening"))
        defer { try? FileManager.default.removeItem(at: root) }

        let accountID = UUID()
        var openingURLs: [URL] = []
        var savedURLs: [URL] = []
        for (offset, attachment) in body.attachments.enumerated() {
            openingURLs.append(try await opener.prepareTemporaryFile(for: attachment, accountID: accountID))
            let saveFolder = root.appendingPathComponent("saved-\(offset)", isDirectory: true)
            try FileManager.default.createDirectory(at: saveFolder, withIntermediateDirectories: true)
            let filename = AttachmentPolicy.sanitizedFilename(attachment.filename, fallback: "attachment")
            #expect(filename == attachment.filename)
            let destination = saveFolder.appendingPathComponent(filename)
            try await opener.save(attachment, to: destination)
            savedURLs.append(destination)
        }
        #expect(Set(openingURLs).count == 2)
        #expect(openingURLs.map(\.lastPathComponent) == expectedNames)
        #expect(savedURLs.map(\.lastPathComponent) == expectedNames)
        #expect(try openingURLs.map { try Data(contentsOf: $0) } == expected)
        #expect(try savedURLs.map { try Data(contentsOf: $0) } == expected)
    }

    @Test
    func detectsRemoteImages() {
        let source = """
        Content-Type: text/html; charset=utf-8

        <p>Hi</p><img src="https://example.com/pixel.png">
        """
        let body = MIMEParser.parseMessage(Data(source.utf8))
        #expect(body.hasRemoteImages)
    }

    @Test
    func detectsRemoteImagesInSourceSet() {
        let source = """
        Content-Type: text/html; charset=utf-8

        <img srcset="https://example.com/photo.png 1x, https://example.com/photo-2x.png 2x" alt="Photo">
        """
        let body = MIMEParser.parseMessage(Data(source.utf8))
        #expect(body.hasRemoteImages)
    }

    @Test(arguments: [
        (#"<picture><source srcset="https://example.com/photo.png"><img src="fallback.png" alt="Photo"></picture>"#, true),
        (#"<img srcset="data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7 1x" alt="Photo">"#, false),
        (#"<img srcset="data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7, https://example.com/photo.png 2x" alt="Photo">"#, true),
        (#"<video><source src="https://example.com/clip.mp4" type="video/mp4"></video>"#, false),
        (#"<img data-src="https://example.com/photo.png" src="data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7" alt="Photo">"#, false),
        (#"<picture><!-- <source srcset="https://example.com/photo.png"> --><img src="fallback.png"></picture>"#, false),
        (#"<img alt='Example src="https://example.com/photo.png"' src="fallback.png">"#, false)
    ])
    func classifiesRemoteImageSources(_ html: String, expected: Bool) {
        let source = "Content-Type: text/html; charset=utf-8\r\n\r\n\(html)"
        let body = MIMEParser.parseMessage(Data(source.utf8))
        #expect(body.hasRemoteImages == expected)
    }

    @Test
    func capsMultipartNestingDepth() {
        var source = "Content-Type: text/plain\n\nleaf"
        for index in (0..<128).reversed() {
            source = """
            Content-Type: multipart/mixed; boundary="B\(index)"

            --B\(index)
            \(source)
            --B\(index)--
            """
        }

        let root = MIMEParser.parseEntity(Data(source.utf8))
        #expect(
            Self.depth(of: root) == MIMEParser.maxMultipartDepth + 1,
            "depth=\(Self.depth(of: root)) children=\(root.children.count)"
        )
    }

    private static func depth(of part: MIMEPart) -> Int {
        1 + (part.children.map { depth(of: $0) }.max() ?? 0)
    }

    @Test
    func doesNotTreatLongerBoundaryAsDelimiter() {
        let source = """
        Content-Type: multipart/mixed; boundary="B1"

        --B1
        Content-Type: text/plain

        first
        --B10
        Content-Type: text/plain

        second
        --B1--
        """

        let root = MIMEParser.parseEntity(Data(source.utf8))
        #expect(root.children.count == 1)
        let body = String(decoding: root.children[0].body, as: UTF8.self)
        #expect(body.contains("--B10"))
        #expect(body.contains("second"))
    }

    private static func part(_ headers: [String], _ text: String) -> Data {
        part(headers, Data(text.utf8))
    }

    private static func part(_ headers: [String], _ body: Data) -> Data {
        let separator = headers.isEmpty ? "\r\n" : "\r\n\r\n"
        return Data((headers.joined(separator: "\r\n") + separator).utf8) + body
    }

    private static func multipart(
        _ subtype: String = "mixed",
        boundary: String = "MIX",
        parameters: String = "",
        transferEncoding: String? = nil,
        parts: [Data],
        epilogue: Data = Data()
    ) -> Data {
        let delimiter = Data("--\(boundary)\r\n".utf8)
        let lineBreak = Data("\r\n".utf8)
        var body = Data()
        for part in parts {
            body.append(delimiter)
            body.append(part)
            body.append(lineBreak)
        }
        body.append(Data("--\(boundary)--\r\n".utf8))
        body.append(epilogue)
        var headers = ["Content-Type: multipart/\(subtype); boundary=\(boundary)\(parameters)"]
        if let transferEncoding {
            headers.append("Content-Transfer-Encoding: \(transferEncoding)")
        }
        return part(headers, body)
    }

    private static func cidImage(_ cid: String, _ filename: String, _ encodedBody: String) -> Data {
        part([
            "Content-Type: image/png",
            "Content-ID: <\(cid)@example.test>",
            "Content-Disposition: inline; filename=\"\(filename)\"",
            "Content-Transfer-Encoding: base64"
        ], encodedBody)
    }

    private static func temporaryDirectory() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("QingMailMIMEParserTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }
}
