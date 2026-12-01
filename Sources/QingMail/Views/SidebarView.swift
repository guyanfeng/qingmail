import SwiftUI

struct SidebarView: View {
    @ObservedObject var state: AppState
    @Environment(\.openSettings) private var openSettings
    @Environment(\.colorScheme) private var colorScheme
    @StateObject private var local = SidebarLocalState()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    Text("信箱")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.muted)
                        .textCase(.uppercase)
                        .tracking(0.6)
                        .padding(.horizontal, 12)
                        .padding(.top, 24)
                        .padding(.bottom, 2)

                    mailboxRow

                    Text("账户")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.muted)
                        .textCase(.uppercase)
                        .tracking(0.6)
                        .padding(.horizontal, 12)
                        .padding(.top, 18)
                        .padding(.bottom, 4)

                    ForEach(state.accounts) { account in
                        accountRow(account)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.top, 4)
            }

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                Button {
                    state.showingAddAccount = true
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "plus")
                            .font(.system(size: 11, weight: .semibold))
                        Text("添加邮箱")
                            .font(.system(size: 12, weight: .medium))
                        Spacer()
                    }
                    .foregroundStyle(local.isHoveringAddAccount ? Theme.ink : Theme.muted)
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(local.isHoveringAddAccount ? Theme.controlHover : Color.clear)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .onHover { local.isHoveringAddAccount = $0 }
                .animation(.easeOut(duration: 0.12), value: local.isHoveringAddAccount)

                HoverIconButton(
                    systemImage: "gearshape",
                    size: 30,
                    iconSize: 12.5,
                    helpText: "设置（⌘,）",
                    accessibilityLabel: "设置"
                ) {
                    openSettings()
                }
            }
            .padding(.horizontal, 10)

            HStack(spacing: 5) {
                Image(systemName: "lock")
                    .font(.system(size: 11, weight: .regular))
                Text("IMAP 已读 · POP3 只读")
                    .font(.system(size: 11))
                    .lineLimit(1)
            }
            .foregroundStyle(Theme.muted)
            .padding(.horizontal, 14)
            .padding(.top, 8)
            .padding(.bottom, 14)
        }
        .background {
            VisualEffectView(material: .sidebar, blendingMode: .behindWindow)
                .ignoresSafeArea()
        }
        .alert(
            "移除邮箱账户？",
            isPresented: Binding(
                get: { local.accountPendingRemoval != nil },
                set: { if !$0 { local.accountPendingRemoval = nil } }
            ),
            presenting: local.accountPendingRemoval
        ) { account in
            Button("移除", role: .destructive) {
                state.removeAccount(account)
                local.accountPendingRemoval = nil
            }
            Button("取消", role: .cancel) {
                local.accountPendingRemoval = nil
            }
        } message: { account in
            Text("将从轻邮中移除 \(account.email)，不会删除服务器上的邮件。")
        }
    }

    private var mailboxRow: some View {
        let isSelected = state.selectedAccountID == nil
        let isHovered = local.hoveredID == "all-inboxes"

        return Button {
            state.selectAccount(nil)
        } label: {
            HStack(spacing: 9) {
                Image(systemName: "tray.full")
                    .font(.system(size: 12, weight: .regular))
                    .frame(width: 20)
                Text("所有收件箱")
                    .font(.system(size: 12, weight: .medium))
                Spacer(minLength: 4)
                if state.totalUnreadCount > 0 {
                    Text("\(state.totalUnreadCount)")
                        .font(.system(size: 11, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(rowSecondaryForeground(selected: isSelected))
                }
            }
            .foregroundStyle(rowForeground(selected: isSelected))
            .padding(.horizontal, 9)
            .frame(height: 32)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(
                        isSelected
                            ? Theme.accentSoft
                            : (isHovered ? Theme.rowHover : Color.clear)
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            if hovering {
                local.hoveredID = "all-inboxes"
            } else if local.hoveredID == "all-inboxes" {
                local.hoveredID = nil
            }
        }
        .animation(.easeOut(duration: 0.12), value: isHovered)
    }

    private func accountRow(_ account: MailAccount) -> some View {
        let isSelected = state.selectedAccountID == account.id
        let hoverKey = account.id.uuidString
        let isHovered = local.hoveredID == hoverKey
        let unread = state.unreadCount(for: account)
        let hasError = state.accountErrors[account.id] != nil

        return Button {
            state.selectAccount(account.id)
        } label: {
            HStack(spacing: 9) {
                Circle()
                    .fill(Theme.accountColor(for: account.id))
                    .frame(width: 8, height: 8)
                    .frame(width: 20)

                Text(account.title)
                    .font(.system(size: 12, weight: isSelected ? .medium : .regular))
                    .lineLimit(1)

                Spacer(minLength: 3)

                if hasError {
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.warning)
                        .help(state.accountErrors[account.id] ?? "")
                } else if unread > 0 {
                    Text("\(unread)")
                        .font(.system(size: 11, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(rowSecondaryForeground(selected: isSelected))
                }
            }
            .foregroundStyle(rowForeground(selected: isSelected))
            .padding(.horizontal, 9)
            .frame(height: 32)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(
                        isSelected
                            ? Theme.accentSoft
                            : (isHovered ? Theme.rowHover : Color.clear)
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            if hovering {
                local.hoveredID = hoverKey
            } else if local.hoveredID == hoverKey {
                local.hoveredID = nil
            }
        }
        .animation(.easeOut(duration: 0.12), value: isHovered)
        .contextMenu {
            Button("账户设置…") {
                state.requestAccountSettings(for: account.id)
                openSettings()
            }
            Divider()
            Button("移除账户…", role: .destructive) {
                local.accountPendingRemoval = account
            }
        }
    }

    private func rowForeground(selected: Bool) -> Color {
        guard selected else { return Theme.ink }
        return colorScheme == .dark ? Theme.ink : Theme.accent
    }

    private func rowSecondaryForeground(selected: Bool) -> Color {
        guard selected else { return Theme.muted }
        return colorScheme == .dark ? Theme.ink.opacity(0.78) : Theme.accent.opacity(0.75)
    }
}

@MainActor
private final class SidebarLocalState: ObservableObject {
    @Published var accountPendingRemoval: MailAccount?
    @Published var hoveredID: String?
    @Published var isHoveringAddAccount = false
}
