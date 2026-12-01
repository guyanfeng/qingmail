import AppKit
import Darwin
import Foundation

enum AttachmentOpenError: LocalizedError, Equatable {
    case noDefaultApplication(String)
    case unsafeAttachment(String)
    case unavailableAttachment(String, String)
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .noDefaultApplication(let filename):
            return "没有可以打开“\(filename)”的应用"
        case .unsafeAttachment(let filename):
            return "“\(filename)”可能运行程序，只能保存"
        case .unavailableAttachment(let filename, let reason):
            return "“\(filename)”内容不可用：\(reason)"
        case .failed(let reason):
            return reason
        }
    }
}

actor AttachmentOpener {
    static let shared = AttachmentOpener()

    private static let retentionInterval: TimeInterval = 24 * 60 * 60
    private static let quarantineAttribute = "com.apple.quarantine"

    private let rootDirectory: URL
    private let fileManager: FileManager

    init(
        rootDirectory: URL = FileManager.default.temporaryDirectory
            .appendingPathComponent("QingMail-Open", isDirectory: true),
        fileManager: FileManager = .default
    ) {
        self.rootDirectory = rootDirectory
        self.fileManager = fileManager
    }

    func cleanupExpired(now: Date = Date()) {
        cleanupExpiredLocked(now: now)
    }

    func removeAccount(_ accountID: UUID) {
        try? fileManager.removeItem(at: accountDirectory(for: accountID))
    }

    func open(_ attachment: MailAttachment, accountID: UUID) async throws {
        let fileURL = try prepareTemporaryFile(
            for: attachment,
            accountID: accountID
        )

        let filename = AttachmentPolicy.sanitizedFilename(
            attachment.filename,
            fallback: "attachment"
        )

        let hasDefaultApplication = await MainActor.run {
            NSWorkspace.shared.urlForApplication(toOpen: fileURL) != nil
        }
        guard hasDefaultApplication else {
            try? fileManager.removeItem(at: fileURL.deletingLastPathComponent())
            throw AttachmentOpenError.noDefaultApplication(filename)
        }

        let didOpen = await MainActor.run {
            NSWorkspace.shared.open(fileURL)
        }
        guard didOpen else {
            throw AttachmentOpenError.failed("默认应用未能打开“\(filename)”")
        }
    }

    func prepareTemporaryFile(
        for attachment: MailAttachment,
        accountID: UUID
    ) throws -> URL {
        cleanupExpiredLocked(now: Date())

        let filename = AttachmentPolicy.sanitizedFilename(
            attachment.filename,
            fallback: "attachment"
        )
        guard attachment.isAvailable else {
            throw AttachmentOpenError.unavailableAttachment(
                filename,
                attachment.unavailableReason ?? "附件内容不可用"
            )
        }
        guard !AttachmentPolicy.isDangerous(
            filename: filename,
            contentType: attachment.contentType
        ) else {
            throw AttachmentOpenError.unsafeAttachment(filename)
        }

        let runDirectory = accountDirectory(for: accountID)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let fileURL = runDirectory.appendingPathComponent(filename, isDirectory: false)

        do {
            try createPrivateDirectory(at: runDirectory)
            try attachment.data.write(to: fileURL, options: .atomic)
            try Self.applyQuarantine(to: fileURL)
            try fileManager.setAttributes(
                [.posixPermissions: 0o400],
                ofItemAtPath: fileURL.path
            )
            return fileURL
        } catch {
            try? fileManager.removeItem(at: runDirectory)
            throw AttachmentOpenError.failed(
                "无法准备“\(filename)”：\(error.localizedDescription)"
            )
        }
    }

    func save(_ attachment: MailAttachment, to destination: URL) throws {
        guard attachment.isAvailable else {
            throw AttachmentOpenError.unavailableAttachment(
                AttachmentPolicy.sanitizedFilename(
                    attachment.filename,
                    fallback: "attachment"
                ),
                attachment.unavailableReason ?? "附件内容不可用"
            )
        }
        try attachment.data.write(to: destination, options: .atomic)
        try Self.applyQuarantine(to: destination)
    }

    private func createPrivateDirectory(at directory: URL) throws {
        let account = directory.deletingLastPathComponent()
        let root = account.deletingLastPathComponent()
        for url in [root, account, directory] {
            try fileManager.createDirectory(
                at: url,
                withIntermediateDirectories: true
            )
            try fileManager.setAttributes(
                [.posixPermissions: 0o700],
                ofItemAtPath: url.path
            )
        }
    }

    private func accountDirectory(for accountID: UUID) -> URL {
        rootDirectory.appendingPathComponent(accountID.uuidString, isDirectory: true)
    }

    private func cleanupExpiredLocked(now: Date) {
        let cutoff = now.addingTimeInterval(-Self.retentionInterval)
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .contentModificationDateKey]
        guard let accountDirectories = try? fileManager.contentsOfDirectory(
            at: rootDirectory,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        for accountDirectory in accountDirectories {
            guard let accountValues = try? accountDirectory.resourceValues(forKeys: keys),
                  accountValues.isDirectory == true,
                  let runDirectories = try? fileManager.contentsOfDirectory(
                      at: accountDirectory,
                      includingPropertiesForKeys: Array(keys),
                      options: [.skipsHiddenFiles]
                  ) else {
                continue
            }

            for runDirectory in runDirectories {
                guard let values = try? runDirectory.resourceValues(forKeys: keys),
                      values.isDirectory == true,
                      let modified = values.contentModificationDate,
                      modified < cutoff else {
                    continue
                }
                try? fileManager.removeItem(at: runDirectory)
            }

            if let remaining = try? fileManager.contentsOfDirectory(
                at: accountDirectory,
                includingPropertiesForKeys: nil
            ), remaining.isEmpty {
                try? fileManager.removeItem(at: accountDirectory)
            }
        }
    }

    private static func applyQuarantine(to url: URL) throws {
        let bundleName = Bundle.main.object(
            forInfoDictionaryKey: "CFBundleName"
        ) as? String
        let appName = (bundleName ?? "QingMail")
            .replacingOccurrences(of: ";", with: "_")
            .replacingOccurrences(of: "\n", with: "_")
        let value = Array("0081;\(appName);QingMail;".utf8)

        let result = url.path.withCString { path in
            Self.quarantineAttribute.withCString { name in
                value.withUnsafeBytes { bytes in
                    setxattr(path, name, bytes.baseAddress, bytes.count, 0, 0)
                }
            }
        }
        guard result == 0 else {
            throw NSError(
                domain: NSPOSIXErrorDomain,
                code: Int(errno),
                userInfo: [
                    NSLocalizedDescriptionKey:
                        "无法添加隔离标记：\(String(cString: strerror(errno)))"
                ]
            )
        }
    }
}
