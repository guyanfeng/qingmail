import Foundation
import Testing
@testable import QingMail

struct MailModelTests {
    @Test
    func decodesExistingAccountWithoutProtocol() throws {
        let json = """
        [{
            "id": "6D98E1B2-6F32-45D9-8AAE-CFB69FCBC442",
            "displayName": "Test inbox",
            "email": "reader@example.test",
            "host": "imap.example.test",
            "port": 1993
        }]
        """
        let accounts = try JSONDecoder().decode([MailAccount].self, from: Data(json.utf8))
        let account = try #require(accounts.first)

        #expect(account.mailProtocol == .imap)
        #expect(account.authentication == .password)
        #expect(account.id.uuidString == "6D98E1B2-6F32-45D9-8AAE-CFB69FCBC442")
        #expect(account.email == "reader@example.test")
        #expect(account.port == 1993)
    }

    @Test
    func decodesExistingPOP3AccountWithoutAuthentication() throws {
        let json = """
        [{
            "id": "0BE70C9C-48E2-4E7E-81CC-75112D2050F0",
            "displayName": "Test inbox",
            "email": "reader@example.test",
            "mailProtocol": "pop3",
            "host": "pop.example.test",
            "port": 1995
        }]
        """
        let accounts = try JSONDecoder().decode([MailAccount].self, from: Data(json.utf8))
        let account = try #require(accounts.first)

        #expect(account.authentication == .password)
        #expect(account.mailProtocol == .pop3)
        #expect(account.id.uuidString == "0BE70C9C-48E2-4E7E-81CC-75112D2050F0")
        #expect(account.port == 1995)
    }

    @Test
    func roundTripsPOP3Account() throws {
        let account = MailAccount(
            displayName: "Test inbox",
            email: "reader@example.test",
            mailProtocol: .pop3,
            host: "pop.example.test",
            port: 1995
        )
        let encoded = try JSONEncoder().encode([account])
        let decoded = try JSONDecoder().decode([MailAccount].self, from: encoded)

        #expect(decoded == [account])
        #expect(decoded.first?.mailProtocol == .pop3)
    }

    @Test
    func identifiesMessagesByAccountMailboxAndServerID() {
        let accountID = UUID()
        let serverID = "opaque:uid-42"
        let inbox = message(accountID: accountID, mailbox: "INBOX", serverID: serverID)

        #expect(inbox.id == "\(accountID.uuidString):INBOX:\(serverID)")
        #expect(inbox.id != message(accountID: UUID(), mailbox: "INBOX", serverID: serverID).id)
        #expect(inbox.id != message(accountID: accountID, mailbox: "Archive", serverID: serverID).id)
        #expect(inbox.id != message(accountID: accountID, mailbox: "INBOX", serverID: "different").id)
    }

    private func message(accountID: UUID, mailbox: String, serverID: String) -> MailMessage {
        MailMessage(
            accountID: accountID,
            accountEmail: "reader@example.test",
            serverID: serverID,
            mailbox: mailbox,
            subject: "Test mail",
            sender: MailAddress(name: nil, address: "sender@example.test"),
            recipients: [],
            date: .distantPast,
            size: 0,
            isUnread: false,
            isFlagged: false,
            isAnswered: false
        )
    }
}
