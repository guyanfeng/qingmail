import Foundation

enum MailProtocol: String, Codable, CaseIterable, Identifiable, Sendable {
    case imap
    case pop3

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .imap: return "IMAP"
        case .pop3: return "POP3"
        }
    }

    var defaultPort: Int {
        switch self {
        case .imap: return 993
        case .pop3: return 995
        }
    }
}

enum MailAuthentication: String, Codable, CaseIterable, Identifiable, Sendable {
    case password
    case microsoftOAuth2

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .password:
            return "密码或授权码"
        case .microsoftOAuth2:
            return "Microsoft 登录"
        }
    }
}

struct MailAccount: Codable, Identifiable, Hashable, Sendable {
    static let microsoftOAuthHost = "outlook.office365.com"

    let id: UUID
    var displayName: String
    var email: String
    var mailProtocol: MailProtocol
    var authentication: MailAuthentication
    var host: String
    var port: Int

    init(
        id: UUID = UUID(),
        displayName: String,
        email: String,
        mailProtocol: MailProtocol = .imap,
        authentication: MailAuthentication = .password,
        host: String,
        port: Int? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.email = email
        self.mailProtocol = mailProtocol
        self.authentication = authentication
        self.host = host
        self.port = port ?? mailProtocol.defaultPort
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case displayName
        case email
        case mailProtocol
        case authentication
        case host
        case port
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        displayName = try container.decode(String.self, forKey: .displayName)
        email = try container.decode(String.self, forKey: .email)
        mailProtocol = try container.decodeIfPresent(MailProtocol.self, forKey: .mailProtocol) ?? .imap
        authentication = try container.decodeIfPresent(
            MailAuthentication.self,
            forKey: .authentication
        ) ?? .password
        host = try container.decode(String.self, forKey: .host)
        port = try container.decodeIfPresent(Int.self, forKey: .port) ?? mailProtocol.defaultPort
    }

    var title: String {
        let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? email : trimmed
    }

    var initial: String {
        let source = displayName.isEmpty ? email : displayName
        return String(source.trimmingCharacters(in: .whitespacesAndNewlines).prefix(1)).uppercased()
    }

    func hasSameConnection(as other: MailAccount) -> Bool {
        mailProtocol == other.mailProtocol
            && email == other.email
            && host == other.host
            && port == other.port
    }

    var hasValidOAuthEndpoint: Bool {
        guard authentication == .microsoftOAuth2 else { return true }
        return host.caseInsensitiveCompare(Self.microsoftOAuthHost) == .orderedSame
            && port == mailProtocol.defaultPort
    }
}

struct MailAddress: Hashable, Codable, Sendable {
    var name: String?
    var address: String

    var displayName: String {
        if let name, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return name
        }
        return address
    }

    var shortName: String {
        if let name, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return name
        }
        let localPart = address.split(separator: "@").first.map(String.init) ?? address
        return localPart.isEmpty ? address : localPart
    }
}

struct MailMessage: Identifiable, Hashable, Sendable {
    let accountID: UUID
    let accountEmail: String
    let serverID: String
    let mailbox: String
    let subject: String
    let sender: MailAddress
    let recipients: [MailAddress]
    let date: Date
    let size: Int
    let isUnread: Bool
    let isFlagged: Bool
    let isAnswered: Bool
    let serverOrdinal: Int
    let isLocalCopy: Bool

    init(
        accountID: UUID,
        accountEmail: String,
        serverID: String,
        mailbox: String,
        subject: String,
        sender: MailAddress,
        recipients: [MailAddress],
        date: Date,
        size: Int,
        isUnread: Bool,
        isFlagged: Bool,
        isAnswered: Bool,
        serverOrdinal: Int = 0,
        isLocalCopy: Bool = false
    ) {
        self.accountID = accountID
        self.accountEmail = accountEmail
        self.serverID = serverID
        self.mailbox = mailbox
        self.subject = subject
        self.sender = sender
        self.recipients = recipients
        self.date = date
        self.size = size
        self.isUnread = isUnread
        self.isFlagged = isFlagged
        self.isAnswered = isAnswered
        self.serverOrdinal = serverOrdinal
        self.isLocalCopy = isLocalCopy
    }

    var id: String {
        "\(accountID.uuidString):\(mailbox):\(serverID)"
    }
}

struct MailAttachment: Identifiable, Hashable, Sendable {
    let id: String
    let filename: String
    let contentType: String
    let data: Data
    let availability: MailAttachmentAvailability

    init(
        id: String,
        filename: String,
        contentType: String,
        data: Data,
        availability: MailAttachmentAvailability = .available
    ) {
        self.id = id
        self.filename = filename
        self.contentType = contentType
        self.data = data
        self.availability = availability
    }

    var isAvailable: Bool {
        availability == .available
    }

    var unavailableReason: String? {
        guard case .unavailable(let reason) = availability else { return nil }
        return reason
    }
}

enum MailAttachmentAvailability: Hashable, Sendable {
    case available
    case unavailable(String)
}

struct ParsedMessageBody: Sendable {
    let html: String?
    let plain: String?
    let attachments: [MailAttachment]
    let hasRemoteImages: Bool

    var attachmentCount: Int {
        attachments.count
    }

    var hasVisibleContent: Bool {
        if let html, !html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return true
        }
        if let plain, !plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return true
        }
        return false
    }
}

struct AccountDraft: Equatable {
    var displayName = ""
    var email = ""
    var password = ""
    var mailProtocol: MailProtocol = .imap
    var authentication: MailAuthentication = .password
    var host = ""
    var port = "993"

    var account: MailAccount? {
        makeAccount()
    }

    func makeAccount(id: UUID = UUID()) -> MailAccount? {
        let email = email.trimmingCharacters(in: .whitespacesAndNewlines)
        let host = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard email.contains("@"), !host.isEmpty, let port = Int(port), (1...65535).contains(port) else {
            return nil
        }
        return MailAccount(
            id: id,
            displayName: displayName.trimmingCharacters(in: .whitespacesAndNewlines),
            email: email,
            mailProtocol: mailProtocol,
            authentication: authentication,
            host: host,
            port: port
        )
    }

    init() {}

    init(account: MailAccount) {
        displayName = account.displayName
        email = account.email
        mailProtocol = account.mailProtocol
        authentication = account.authentication
        host = account.host
        port = String(account.port)
        applyFixedOAuthEndpoint()
    }

    mutating func applyFixedOAuthEndpoint() {
        guard authentication == .microsoftOAuth2 else { return }
        host = MailAccount.microsoftOAuthHost
        port = String(mailProtocol.defaultPort)
    }
}

enum MailError: LocalizedError, Sendable {
    case invalidInput(String)
    case connection(String)
    case tls(String)
    case protocolFailure(String)
    case unsupportedOperation(String)
    case authentication(String)
    case messageUnavailable(String)
    case timedOut

    var errorDescription: String? {
        switch self {
        case .invalidInput(let message):
            return message
        case .connection(let message):
            return "无法连接邮件服务器：\(message)"
        case .tls(let message):
            return "TLS 安全连接失败：\(message)"
        case .protocolFailure(let message):
            return "邮件服务器返回异常：\(message)"
        case .unsupportedOperation(let message):
            return message
        case .authentication(let message):
            return "登录失败：\(message)"
        case .messageUnavailable(let message):
            return message
        case .timedOut:
            return "连接服务器超时"
        }
    }
}

enum AutoRefreshInterval: Int, CaseIterable, Identifiable, Sendable {
    case manual = 0
    case fiveMinutes = 300
    case fifteenMinutes = 900
    case thirtyMinutes = 1_800

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .manual: return "手动"
        case .fiveMinutes: return "5 分钟"
        case .fifteenMinutes: return "15 分钟"
        case .thirtyMinutes: return "30 分钟"
        }
    }
}

enum ReadingTheme: String, CaseIterable, Identifiable, Sendable {
    case followSystem
    case alwaysLight

    var id: String { rawValue }

    var title: String {
        switch self {
        case .followSystem: return "跟随系统"
        case .alwaysLight: return "始终浅色"
        }
    }
}
