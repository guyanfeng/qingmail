import Foundation

struct FetchedMail: Sendable {
    let serverID: String
    let flags: Set<String>
    let internalDate: Date?
    let size: Int
    let headerData: Data
}

struct MailFlags: Equatable, Sendable {
    let isUnread: Bool
    let isFlagged: Bool
    let isAnswered: Bool

    init(isUnread: Bool, isFlagged: Bool, isAnswered: Bool) {
        self.isUnread = isUnread
        self.isFlagged = isFlagged
        self.isAnswered = isAnswered
    }

    init(imapFlags: Set<String>) {
        let normalized = Set(imapFlags.map { $0.uppercased() })
        isUnread = !normalized.contains(#"\SEEN"#)
        isFlagged = normalized.contains(#"\FLAGGED"#)
        isAnswered = normalized.contains(#"\ANSWERED"#)
    }
}

struct MailInventoryEntry: Codable, Equatable, Sendable {
    let serverID: String
    let ordinal: Int
}

struct MailInventory: Equatable, Sendable {
    let uidValidity: UInt32?
    let entries: [MailInventoryEntry]
}

enum MailGeneration {
    static func make(account: MailAccount, uidValidity: UInt32?) -> String {
        let base = [
            account.mailProtocol.rawValue,
            account.id.uuidString.lowercased(),
            account.host.lowercased(),
            String(account.port)
        ]
        switch account.mailProtocol {
        case .imap:
            return (base + [uidValidity.map(String.init) ?? "none"]).joined(separator: "|")
        case .pop3:
            return base.joined(separator: "|")
        }
    }
}

struct MailSyncResult: Equatable, Sendable {
    let fetched: [MailMessage]
    let removedServerIDs: [String]
    let hasMore: Bool
    let inventory: MailInventory
    let generation: String
}

protocol MailSession: Actor {
    func connectAndLogin() async throws
    func fetchInventory() async throws -> MailInventory
    func fetchHeaders(serverIDs: [String]) async throws -> [FetchedMail]
    func fetchInbox(limit: Int) async throws -> [FetchedMail]
    func fetchMessage(serverID: String) async throws -> Data
    func setUnread(_ isUnread: Bool, serverIDs: [String]) async throws
    func moveToTrash(serverIDs: [String]) async throws
    func refreshFlags(serverIDs: [String]) async throws -> [String: MailFlags]
    func logout() async
}

extension MailSession {
    func fetchInbox(limit: Int) async throws -> [FetchedMail] {
        let inventory = try await fetchInventory()
        let selected = inventory.entries
            .sorted { $0.ordinal < $1.ordinal }
            .suffix(max(0, limit))
        guard !selected.isEmpty else { return [] }

        let serverIDs = selected.map(\.serverID)
        let headers = try await fetchHeaders(serverIDs: serverIDs)
        let byID = Dictionary(
            headers.map { ($0.serverID, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        return serverIDs.compactMap { byID[$0] }
    }

    func setUnread(_ isUnread: Bool, serverIDs: [String]) async throws {
        throw MailError.unsupportedOperation("当前邮件服务器不支持修改已读状态")
    }

    func moveToTrash(serverIDs: [String]) async throws {
        throw MailError.unsupportedOperation("当前邮件服务器不支持移至废纸篓")
    }

    func refreshFlags(serverIDs: [String]) async throws -> [String: MailFlags] {
        throw MailError.unsupportedOperation("当前邮件服务器不支持读取邮件状态")
    }
}

protocol MailServicing: Sendable {
    func loadInbox(limit: Int) async throws -> [MailMessage]
    func syncInbox(
        existing: [MailMessage],
        knownGeneration: String?,
        knownServerIDs: Set<String>,
        pageSize: Int
    ) async throws -> MailSyncResult
    func loadMoreInbox(
        existing: [MailMessage],
        knownGeneration: String?,
        knownServerIDs: Set<String>,
        pageSize: Int
    ) async throws -> MailSyncResult
    func loadRawBody(for message: MailMessage) async throws -> Data
    func loadBody(for message: MailMessage) async throws -> ParsedMessageBody
    func setUnread(_ isUnread: Bool, serverIDs: [String]) async throws
    func moveToTrash(serverIDs: [String]) async throws
    func refreshFlags(serverIDs: [String]) async throws -> [String: MailFlags]
    func close() async
}

extension MailServicing {
    func syncInbox(
        existing: [MailMessage],
        pageSize: Int
    ) async throws -> MailSyncResult {
        try await syncInbox(
            existing: existing,
            knownGeneration: nil,
            knownServerIDs: [],
            pageSize: pageSize
        )
    }

    func loadMoreInbox(
        existing: [MailMessage],
        pageSize: Int
    ) async throws -> MailSyncResult {
        try await loadMoreInbox(
            existing: existing,
            knownGeneration: nil,
            knownServerIDs: [],
            pageSize: pageSize
        )
    }

    func setUnread(_ isUnread: Bool, serverIDs: [String]) async throws {
        throw MailError.unsupportedOperation("当前邮件服务不支持修改已读状态")
    }

    func moveToTrash(serverIDs: [String]) async throws {
        throw MailError.unsupportedOperation("当前邮件服务不支持移至废纸篓")
    }

    func refreshFlags(serverIDs: [String]) async throws -> [String: MailFlags] {
        throw MailError.unsupportedOperation("当前邮件服务不支持读取邮件状态")
    }
}
