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
                .foregroundStyle(Theme.muted)
                .padding(.horizontal, 10)
                .frame(height: 30)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 10)

            HStack(spacing: 5) {
                Image(systemName: "lock")
                    .font(.system(size: 11, weight: .regular))
                Text("IMAP 已读 · POP3 只读")
                    .font(.system(size: 11))
            }
            .foregroundStyle(Theme.muted)
            .padding(.horizontal, 20)
            .padding(.top, 10)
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
        Button {
            state.selectAccount(nil)
        } label: {
            HStack(spacing: 9) {
                Image(systemName: "tray.full")
                    .font(.system(size: 12, weight: .regular))
                    .frame(width: 20)
                Text("所有收件箱")
                    .font(.system(size: 12, weight: .medium))
                Spacer(minLength: 4)
                if state.unreadCount > 0 {
                    Text("\(state.unreadCount)")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(rowSecondaryForeground(
                            selected: state.selectedAccountID == nil
                        ))
                }
            }
            .foregroundStyle(rowForeground(selected: state.selectedAccountID == nil))
            .padding(.horizontal, 9)
            .frame(height: 32)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(state.selectedAccountID == nil ? Theme.accentSoft : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func accountRow(_ account: MailAccount) -> some View {
        let isSelected = state.selectedAccountID == account.id
        let unread = state.unreadCount(for: account)
        let hasError = state.accountErrors[account.id] != nil

        return Button {
            state.selectAccount(account.id)
        } label: {
            HStack(spacing: 9) {
                Image(systemName: "envelope")
                    .font(.system(size: 12, weight: .regular))
                    .frame(width: 20)

                Text(account.title)
                    .font(.system(size: 12, weight: isSelected ? .medium : .regular))
                    .lineLimit(1)

                Spacer(minLength: 3)

                if hasError {
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.orange.opacity(0.9))
                        .help(state.accountErrors[account.id] ?? "")
                } else if unread > 0 {
                    Text("\(unread)")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(rowSecondaryForeground(selected: isSelected))
                }
            }
            .foregroundStyle(rowForeground(selected: isSelected))
            .padding(.horizontal, 9)
            .frame(height: 32)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isSelected ? Theme.accentSoft : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
}
