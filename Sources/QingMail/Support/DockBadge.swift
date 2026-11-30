import AppKit

enum DockBadge {
    static func label(unreadCount: Int) -> String? {
        unreadCount > 0 ? String(unreadCount) : nil
    }

    @MainActor
    static func update(for messages: [MailMessage]) {
        update(unreadCount: unreadCount(in: messages))
    }

    static func unreadCount(in messages: [MailMessage]) -> Int {
        messages.filter { $0.isUnread && !$0.isLocalCopy }.count
    }

    @MainActor
    static func update(unreadCount: Int) {
        NSApplication.shared.dockTile.badgeLabel = label(unreadCount: unreadCount)
    }
}
