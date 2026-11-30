import Foundation
import Testing
@testable import QingMail

struct MailStoreMutationTests {
    private let accountID = UUID()
    private let otherAccountID = UUID()
    private let generation = "uidvalidity-888"
    private let staleGeneration = "uidvalidity-777"
    private let selectedServerIDs = ["10", "30"]
    private let rawBody = Data("Subject: Fixture\r\n\r\nFixture body\r\n".utf8)

    @Test
    func persistsBatchUnreadWithinTheAccountAndGeneration() throws {
        try withTemporaryStore { store in
            let original = try seed(store)
            let selected = original.filter(isSelected)

            try store.setUnread(false, accountID: accountID, generation: staleGeneration, serverIDs: selectedServerIDs)
            #expect(Set(try store.loadAllMessages()) == Set(original))
            #expect(try store.mailboxState(accountID: accountID)?.generation == generation)

            try store.setUnread(false, accountID: accountID, generation: generation, serverIDs: selectedServerIDs)
            let reopened = try MailStore(databaseURL: store.databaseURL)
            let afterRead = try reopened.loadAllMessages()
            #expect(Set(afterRead.map(\.id)) == Set(original.map(\.id)))
            #expect(Set(afterRead.filter { !$0.isUnread }.map(\.id)) == Set(selected.map(\.id)))
            #expect(Set(afterRead.filter(\.isFlagged).map(\.id)) == Set(original.filter(\.isFlagged).map(\.id)))
            #expect(Set(afterRead.filter(\.isAnswered).map(\.id)) == Set(original.filter(\.isAnswered).map(\.id)))

            try reopened.setUnread(true, accountID: accountID, generation: generation, serverIDs: selectedServerIDs)
            let reopenedAgain = try MailStore(databaseURL: store.databaseURL)
            #expect(Set(try reopenedAgain.loadAllMessages()) == Set(original))
        }
    }

    @Test
    func deletesBatchMessagesAndBodiesWithinTheAccountAndGeneration() throws {
        try withTemporaryStore { store in
            let original = try seed(store)
            for message in original {
                try store.saveBody(
                    rawBody, accountID: message.accountID, generation: generation, serverID: message.serverID
                )
            }

            try store.deleteMessages(accountID: accountID, generation: staleGeneration, serverIDs: selectedServerIDs)
            #expect(Set(try store.loadAllMessages()) == Set(original))
            #expect(try store.cachedBodyByteCount() == original.count * rawBody.count)
            #expect(try store.mailboxState(accountID: accountID)?.generation == generation)

            try store.deleteMessages(accountID: accountID, generation: generation, serverIDs: selectedServerIDs)
            let reopened = try MailStore(databaseURL: store.databaseURL)
            let surviving = original.filter { !isSelected($0) }
            #expect(Set(try reopened.loadAllMessages()) == Set(surviving))
            #expect(try reopened.cachedBodyByteCount() == surviving.count * rawBody.count)

            for message in original {
                let cached = try reopened.body(
                    accountID: message.accountID, generation: generation, serverID: message.serverID
                )
                #expect(cached == (isSelected(message) ? nil : rawBody))
            }
        }
    }

    @Test
    func normalizesEncodedAddressesLoadedFromLegacyCache() throws {
        try withTemporaryStoreURL { url in
            let encodedEmail = "=?utf-8?q?forms=40example=2Ecom?="
            let legacy = MailMessage(
                accountID: accountID,
                accountEmail: "reader@example.test",
                serverID: "encoded",
                mailbox: "INBOX",
                subject: "=?utf-8?q?Weekly_report?=",
                sender: MailAddress(name: encodedEmail, address: encodedEmail),
                recipients: [
                    MailAddress(
                        name: "=?utf-8?q?alice=40example=2Ecom=2Cbob=40example=2Eorg?=",
                        address: "=?utf-8?q?alice=40example=2Ecom=2Cbob=40example=2Eorg?="
                    )
                ],
                date: Date(timeIntervalSince1970: 1_800_000_000),
                size: 0,
                isUnread: true,
                isFlagged: false,
                isAnswered: false
            )
            do {
                let store = try MailStore(databaseURL: url)
                try store.upsertMessages(
                    [legacy],
                    accountID: accountID,
                    generation: generation
                )
            }
            do {
                let database = try SQLiteDatabase(url: url)
                try database.execute("PRAGMA user_version = 1")
            }

            let loaded = try #require(
                try MailStore(databaseURL: url).loadAllMessages().first
            )
            #expect(loaded.subject == "Weekly report")
            #expect(loaded.sender.name == nil)
            #expect(loaded.sender.address == "forms@example.com")
            #expect(loaded.recipients.map(\.address) == [
                "alice@example.com",
                "bob@example.org"
            ])
        }
    }

    @Test
    func preservesLiteralEncodedTextAfterCurrentCacheRoundTrip() throws {
        try withTemporaryStoreURL { url in
            let literal = "=?UTF-8?Q?fixture_literal?="
            let message = MailMessage(
                accountID: accountID,
                accountEmail: "reader@example.test",
                serverID: "literal",
                mailbox: "INBOX",
                subject: literal,
                sender: MailAddress(name: literal, address: "sender@example.test"),
                recipients: [
                    MailAddress(name: literal, address: "recipient@example.test")
                ],
                date: Date(timeIntervalSince1970: 1_800_000_000),
                size: 0,
                isUnread: true,
                isFlagged: false,
                isAnswered: false
            )
            do {
                let store = try MailStore(databaseURL: url)
                try store.upsertMessages(
                    [message],
                    accountID: accountID,
                    generation: generation
                )
            }

            let loaded = try #require(
                try MailStore(databaseURL: url).loadAllMessages().first
            )
            #expect(loaded.subject == literal)
            #expect(loaded.sender.name == literal)
            #expect(loaded.recipients.first?.name == literal)
        }
    }

    private func withTemporaryStore(_ test: (MailStore) throws -> Void) throws {
        try withTemporaryStoreURL { url in
            try test(MailStore(databaseURL: url))
        }
    }

    private func withTemporaryStoreURL(_ test: (URL) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("QingMailStoreMutationTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try test(directory.appendingPathComponent("mail.sqlite"))
    }

    private func seed(_ store: MailStore) throws -> [MailMessage] {
        let messages = ["10", "20", "30"].map { message(serverID: $0, accountID: accountID) }
        let other = message(serverID: "10", accountID: otherAccountID)
        try store.upsertMessages(messages, accountID: accountID, generation: staleGeneration)
        try store.upsertMessages(messages, accountID: accountID, generation: generation)
        try store.upsertMessages([other], accountID: otherAccountID, generation: generation)
        return messages + [other]
    }

    private func isSelected(_ message: MailMessage) -> Bool {
        message.accountID == accountID && selectedServerIDs.contains(message.serverID)
    }

    private func message(serverID: String, accountID: UUID) -> MailMessage {
        MailMessage(
            accountID: accountID,
            accountEmail: "reader@example.test",
            serverID: serverID,
            mailbox: "INBOX",
            subject: "Fixture message \(serverID)",
            sender: MailAddress(name: nil, address: "sender@example.test"),
            recipients: [],
            date: Date(timeIntervalSince1970: 1_800_000_000),
            size: rawBody.count,
            isUnread: true,
            isFlagged: serverID == "10",
            isAnswered: serverID == "30"
        )
    }
}
