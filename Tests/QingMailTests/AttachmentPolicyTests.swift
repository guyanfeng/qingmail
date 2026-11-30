import Testing
@testable import QingMail

struct AttachmentPolicyTests {
    @Test(arguments: [
        ("../../reports/report.pdf", "report.pdf"),
        (#"C:\temp\..\scan.png"#, "scan.png"),
        ("invoice\u{202E}\u{2060}.pdf", "invoice.pdf"),
        ("...notes.txt", "notes.txt"),
        ("review:final.docx", "review_final.docx")
    ])
    func sanitizesUnsafeFilenames(_ raw: String, _ expected: String) {
        #expect(AttachmentPolicy.sanitizedFilename(raw, fallback: "download") == expected)
    }

    @Test(arguments: ["", ".", ".."])
    func usesFallbackForEmptyOrDotNames(_ raw: String) {
        #expect(AttachmentPolicy.sanitizedFilename(raw, fallback: "download.bin") == "download.bin")
    }

    @Test
    func boundsUTF8FilenameSizeAndKeepsExtension() {
        let stem = String(repeating: "附件📄", count: 100)
        let filename = AttachmentPolicy.sanitizedFilename("\(stem).xlsx", fallback: "download.xlsx")

        #expect(filename.utf8.count <= 255)
        #expect(filename.hasSuffix(".xlsx"))
        let shortenedStem = String(filename.dropLast(".xlsx".count))
        #expect(!shortenedStem.isEmpty)
        #expect(stem.hasPrefix(shortenedStem))
    }

    @Test(arguments: ["app", "command", "sh", "pkg", "dmg", "jar", "py", "ps1", "workflow", "exe"])
    func warnsOnDangerousExtensionsWithSafeMIME(_ fileExtension: String) {
        #expect(AttachmentPolicy.isDangerous(
            filename: "report.\(fileExtension.uppercased())", contentType: "text/plain"
        ))
    }

    @Test(arguments: [
        " Application/X-ShellScript; charset=utf-8 ",
        "application/vnd.microsoft.portable-executable"
    ])
    func warnsOnDangerousMIMEWithSafeExtension(_ contentType: String) {
        #expect(AttachmentPolicy.isDangerous(filename: "report.pdf", contentType: contentType))
    }

    @Test(arguments: [
        ("report.pdf", "application/pdf"),
        ("draft.docx", "application/vnd.openxmlformats-officedocument.wordprocessingml.document"),
        ("table.xlsx", "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"),
        ("scan.png", "image/png"),
        ("notes.txt", "text/plain; charset=utf-8")
    ])
    func acceptsOrdinaryDocumentsAndImages(_ filename: String, _ contentType: String) {
        #expect(!AttachmentPolicy.isDangerous(filename: filename, contentType: contentType))
    }
}
