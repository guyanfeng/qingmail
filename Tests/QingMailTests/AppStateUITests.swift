import Foundation
import Testing
@testable import QingMail

@MainActor
struct AppStateUITests {
    @Test
    func togglesSidebarVisibilityAndIncrementsSearchFocusToken() throws {
        try withTemporaryAppState { state, _ in
            #expect(state.isSidebarVisible)
            state.toggleSidebar()
            #expect(!state.isSidebarVisible)
            state.toggleSidebar()
            #expect(state.isSidebarVisible)

            let initialToken = state.searchFocusRequestToken
            state.requestSearchFocus()
            #expect(state.searchFocusRequestToken == initialToken + 1)
            state.requestSearchFocus()
            #expect(state.searchFocusRequestToken == initialToken + 2)
        }
    }

    @Test
    func totalUnreadCountStaysInvariantAcrossAccountSelection() throws {
        let accountA = MailAccount(
            displayName: "Work",
            email: "work@example.test",
            host: "imap.example.test"
        )
        let accountB = MailAccount(
            displayName: "Personal",
            email: "personal@example.test",
            host: "imap.example.test"
        )
        let seededMessages = [
            makeMessage(account: accountA, serverID: "1", isUnread: true),
            makeMessage(account: accountA, serverID: "2", isUnread: true),
            makeMessage(account: accountB, serverID: "3", isUnread: true),
            makeMessage(account: accountB, serverID: "4", isUnread: false),
            makeMessage(account: accountB, serverID: "5", isUnread: true, isLocalCopy: true),
        ]

        try withTemporaryAppState(accounts: [accountA, accountB], messages: seededMessages) { state, _ in
            #expect(state.totalUnreadCount == 3)
            #expect(state.unreadCount == 3)

            state.selectAccount(accountA.id)
            #expect(state.unreadCount == 2)
            #expect(state.totalUnreadCount == 3)

            state.selectAccount(accountB.id)
            #expect(state.unreadCount == 1)
            #expect(state.totalUnreadCount == 3)

            state.selectAccount(nil)
            #expect(state.unreadCount == 3)
            #expect(state.totalUnreadCount == 3)
        }
    }

    private func withTemporaryAppState(
        accounts: [MailAccount] = [],
        messages: [MailMessage] = [],
        body: (AppState, MailStore) throws -> Void
    ) throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("QingMailAppStateUITests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let accountStore = AccountStore(fileURL: directory.appendingPathComponent("accounts.json"))
        if !accounts.isEmpty {
            try accountStore.save(accounts)
        }

        let mailStore = try MailStore(databaseURL: directory.appendingPathComponent("mail.sqlite"))
        for account in accounts {
            let accountMessages = messages.filter { $0.accountID == account.id }
            try mailStore.upsertMessages(accountMessages, accountID: account.id, generation: "gen-1")
        }

        let state = AppState(
            accountStore: accountStore,
            passwordProvider: { _ in nil },
            serviceFactory: { _, _ in StubMailService() },
            mailStore: mailStore
        )
        try body(state, mailStore)
    }

    private func makeMessage(
        account: MailAccount,
        serverID: String,
        isUnread: Bool,
        isLocalCopy: Bool = false
    ) -> MailMessage {
        MailMessage(
            accountID: account.id,
            accountEmail: account.email,
            serverID: serverID,
            mailbox: "INBOX",
            subject: "Fixture \(serverID)",
            sender: MailAddress(name: "Sender", address: "sender@example.test"),
            recipients: [MailAddress(name: nil, address: account.email)],
            date: Date(timeIntervalSince1970: 1_800_000_000),
            size: 128,
            isUnread: isUnread,
            isFlagged: false,
            isAnswered: false,
            isLocalCopy: isLocalCopy
        )
    }
}

private struct StubMailService: MailServicing {
    func loadInbox(limit: Int) async throws -> [MailMessage] { [] }
    func syncInbox(
        existing: [MailMessage],
        knownGeneration: String?,
        knownServerIDs: Set<String>,
        pageSize: Int
    ) async throws -> MailSyncResult {
        MailSyncResult(
            fetched: [],
            removedServerIDs: [],
            hasMore: false,
            inventory: MailInventory(uidValidity: nil, entries: []),
            generation: knownGeneration ?? "gen-1"
        )
    }
    func loadMoreInbox(
        existing: [MailMessage],
        knownGeneration: String?,
        knownServerIDs: Set<String>,
        pageSize: Int
    ) async throws -> MailSyncResult {
        MailSyncResult(
            fetched: [],
            removedServerIDs: [],
            hasMore: false,
            inventory: MailInventory(uidValidity: nil, entries: []),
            generation: knownGeneration ?? "gen-1"
        )
    }
    func loadRawBody(for message: MailMessage) async throws -> Data { Data() }
    func loadBody(for message: MailMessage) async throws -> ParsedMessageBody {
        ParsedMessageBody(html: nil, plain: nil, attachments: [], hasRemoteImages: false)
    }
    func setUnread(_ isUnread: Bool, serverIDs: [String]) async throws {}
    func moveToTrash(serverIDs: [String]) async throws {}
    func refreshFlags(serverIDs: [String]) async throws -> [String: MailFlags] { [:] }
    func close() async {}
}
