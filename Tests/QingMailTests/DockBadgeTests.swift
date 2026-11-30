import AppKit
import Foundation
import Testing
@testable import QingMail

struct DockBadgeTests {
    @Test(arguments: [
        (0, nil as String?),
        (1, "1"),
        (171, "171"),
    ])
    func formatsTotalUnreadCount(unreadCount: Int, expected: String?) {
        #expect(DockBadge.label(unreadCount: unreadCount) == expected)
    }

    @Test
    func countsUnreadMessagesAcrossAccountsAndIgnoresLocalCopies() {
        let messages = [
            message(accountID: UUID(), serverID: "1", isUnread: true),
            message(accountID: UUID(), serverID: "2", isUnread: true),
            message(accountID: UUID(), serverID: "3", isUnread: false),
            message(accountID: UUID(), serverID: "4", isUnread: true, isLocalCopy: true),
        ]

        #expect(DockBadge.unreadCount(in: messages) == 2)
    }

    @MainActor
    @Test
    func appliesMessageCountAndClearsTheDockTileBadge() {
        let messages = [
            message(accountID: UUID(), serverID: "1", isUnread: true),
            message(accountID: UUID(), serverID: "2", isUnread: true),
        ]

        DockBadge.update(for: messages)
        #expect(NSApplication.shared.dockTile.badgeLabel == "2")

        DockBadge.update(for: [])
        #expect(NSApplication.shared.dockTile.badgeLabel == nil)
    }

    private func message(
        accountID: UUID,
        serverID: String,
        isUnread: Bool,
        isLocalCopy: Bool = false
    ) -> MailMessage {
        MailMessage(
            accountID: accountID,
            accountEmail: "reader@example.test",
            serverID: serverID,
            mailbox: "INBOX",
            subject: "Fixture message",
            sender: MailAddress(name: nil, address: "sender@example.test"),
            recipients: [],
            date: .distantPast,
            size: 0,
            isUnread: isUnread,
            isFlagged: false,
            isAnswered: false,
            isLocalCopy: isLocalCopy
        )
    }
}
