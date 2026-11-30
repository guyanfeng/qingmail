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
        #expect(body.html?.contains(#"src="cid:photo@example.com""#) == true)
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
}
