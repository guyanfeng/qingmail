import Darwin
import Foundation
import Testing
@testable import QingMail

struct AttachmentOpenerTests {
    @Test
    func preparesTemporaryAttachmentWithQuarantineAndReadOnlyPermissions() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("QingMailAttachmentOpenerTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let opener = AttachmentOpener(rootDirectory: root)
        let attachment = MailAttachment(
            id: "attachment-1",
            filename: "周报.xlsx",
            contentType: "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
            data: Data("spreadsheet".utf8)
        )

        let fileURL = try await opener.prepareTemporaryFile(
            for: attachment,
            accountID: UUID()
        )

        #expect(fileURL.lastPathComponent == "周报.xlsx")
        #expect(fileURL.path.hasPrefix(root.path + "/"))
        #expect(try Data(contentsOf: fileURL) == attachment.data)

        let attributes = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o400)

        let quarantine = try extendedAttribute(
            "com.apple.quarantine",
            at: fileURL.path
        )
        #expect(quarantine.hasPrefix("0081;"))
        #expect(quarantine.contains(";QingMail;"))
    }

    private func extendedAttribute(_ name: String, at path: String) throws -> String {
        let size = path.withCString {
            getxattr($0, name, nil, 0, 0, 0)
        }
        guard size >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }

        var data = Data(count: size)
        let result = data.withUnsafeMutableBytes { bytes in
            path.withCString {
                getxattr($0, name, bytes.baseAddress, bytes.count, 0, 0)
            }
        }
        guard result >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        if result < data.count {
            data.removeSubrange(result..<data.count)
        }
        return String(decoding: data, as: UTF8.self)
    }
}
