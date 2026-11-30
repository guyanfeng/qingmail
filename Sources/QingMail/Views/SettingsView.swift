import AppKit
import SwiftUI

struct SettingsView: View {
    @ObservedObject var state: AppState
    @StateObject private var local = SettingsViewLocalState()

    var body: some View {
        TabView(selection: $local.selectedTab) {
            GeneralSettingsView(state: state)
                .tabItem {
                    Label("通用", systemImage: "gearshape")
                }
                .tag(SettingsTab.general)

            AccountsSettingsView(state: state)
                .tabItem {
                    Label("账户", systemImage: "person.crop.circle")
                }
                .tag(SettingsTab.accounts)
        }
        .frame(width: windowSize.width, height: windowSize.height)
        .background {
            SettingsWindowSizer(size: windowSize)
                .frame(width: 0, height: 0)
        }
        .onAppear {
            if state.settingsAccountID != nil {
                local.selectedTab = .accounts
            }
        }
        .onChange(of: state.settingsAccountID) { _, accountID in
            if accountID != nil {
                local.selectedTab = .accounts
            }
        }
        .onChange(of: state.settingsRequestToken) { _, _ in
            local.selectedTab = .accounts
        }
    }

    private var windowSize: CGSize {
        switch local.selectedTab {
        case .general:
            return CGSize(width: 540, height: 330)
        case .accounts:
            return CGSize(width: 760, height: 560)
        }
    }
}

private enum SettingsTab: Hashable {
    case general
    case accounts
}

@MainActor
private final class SettingsViewLocalState: ObservableObject {
    @Published var selectedTab: SettingsTab = .general
}

private struct GeneralSettingsView: View {
    @ObservedObject var state: AppState
    @StateObject private var local = GeneralSettingsLocalState()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("自动刷新")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.ink)

            HStack(spacing: 16) {
                Text("刷新间隔")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.ink)

                Spacer()

                Picker(
                    "",
                    selection: Binding(
                        get: { state.autoRefreshInterval },
                        set: { state.setAutoRefreshInterval($0) }
                    )
                ) {
                    ForEach(AutoRefreshInterval.allCases) { interval in
                        Text(interval.title).tag(interval)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(width: 150)
            }

            Text("自动刷新仅在应用运行时生效；睡眠或退出后不会在后台收取邮件。")
                .font(.system(size: 11))
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)

            Divider()
                .overlay(Theme.hairline)
                .padding(.vertical, 6)

            Text("本地缓存")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.ink)

            HStack(spacing: 12) {
                Text("正文缓存")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.ink)

                Spacer()

                Text(cacheUsageText)
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(Theme.muted)

                Button(local.isCalculatingCache ? "计算中…" : "清除…") {
                    local.cacheAlert = CacheAlert(
                        kind: .confirmation,
                        title: "清除本地缓存？",
                        message: clearCacheMessage
                    )
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(
                    local.isCalculatingCache
                        || state.isClearingCache
                        || (state.cacheBytes == 0 && state.messages.isEmpty)
                )
                .accessibilityLabel("清除本地缓存")
            }

            Text("本机邮件列表：\(state.messages.count) 封")
                .font(.system(size: 11))
                .foregroundStyle(Theme.muted)

            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text("已缓存的正文可离线查看；超过 512 MB 时自动清理最久未打开的正文。")
                Button("在访达中显示") {
                    revealCacheFolder()
                }
                .buttonStyle(.link)
                .foregroundStyle(Theme.accent)
                .accessibilityLabel("在访达中显示本地缓存")
            }
            .font(.system(size: 11))
            .foregroundStyle(Theme.muted)
            .fixedSize(horizontal: false, vertical: true)

            Spacer()
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.pane)
        .task {
            await refreshCacheStats()
        }
        .alert(
            local.cacheAlert?.title ?? "",
            isPresented: Binding(
                get: { local.cacheAlert != nil },
                set: { if !$0 { local.cacheAlert = nil } }
            ),
            presenting: local.cacheAlert
        ) { alert in
            switch alert.kind {
            case .confirmation:
                Button("清除", role: .destructive) {
                    Task {
                        await clearLocalCache()
                    }
                }
                Button("取消", role: .cancel) {
                    local.cacheAlert = nil
                }
                .keyboardShortcut(.defaultAction)
            case .failure:
                Button("好", role: .cancel) {
                    local.cacheAlert = nil
                }
            }
        } message: { alert in
            Text(alert.message)
        }
    }

    private var cacheUsageText: String {
        let limit = max(1, state.cacheLimitBytes / (1024 * 1024))
        guard state.cacheBytes > 0 else {
            return "0 MB / \(limit) MB"
        }
        let used = Double(state.cacheBytes) / Double(1024 * 1024)
        return String(format: "%.1f MB / %d MB", used, limit)
    }

    private var clearCacheMessage: String {
        let used = Double(state.cacheBytes) / Double(1024 * 1024)
        var message: String
        if state.cacheBytes > 0 {
            message = "将删除本机保存的邮件列表与正文（约 \(String(format: "%.1f MB", used))）。服务器上的邮件不受影响，下次刷新会重新下载。"
        } else {
            message = "将删除本机保存的邮件列表。服务器上的邮件不受影响，下次刷新会重新下载。"
        }
        if state.localCopyCount > 0 {
            message += "\n\n其中 \(state.localCopyCount) 封仅本地副本将永久删除。"
        }
        return message
    }

    private func refreshCacheStats() async {
        local.isCalculatingCache = true
        await state.refreshCacheStats()
        local.isCalculatingCache = false
    }

    private func clearLocalCache() async {
        do {
            try await state.clearLocalCache()
        } catch {
            local.cacheAlert = CacheAlert(
                kind: .failure,
                title: "无法清除本地缓存",
                message: "清除失败：\(error.localizedDescription)"
            )
        }
    }

    private func revealCacheFolder() {
        let folder = MailStore.defaultDatabaseURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(
            at: folder,
            withIntermediateDirectories: true
        )
        NSWorkspace.shared.open(folder)
    }
}

@MainActor
private final class GeneralSettingsLocalState: ObservableObject {
    @Published var isCalculatingCache = false
    @Published var cacheAlert: CacheAlert?
}

private struct CacheAlert: Identifiable {
    enum Kind {
        case confirmation
        case failure
    }

    let id = UUID()
    let kind: Kind
    let title: String
    let message: String
}

private struct AccountsSettingsView: View {
    @ObservedObject var state: AppState
    @StateObject private var editor = AccountEditorState()
    @StateObject private var local = AccountsSettingsLocalState()

    var body: some View {
        HStack(spacing: 0) {
            accountList
                .frame(width: 196)
                .disabled(editor.isBusy)

            Divider()
                .overlay(Theme.hairline)

            editorPane
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Theme.pane)
        .onAppear {
            selectInitialAccount()
        }
        .onChange(of: state.accounts) { _, accounts in
            keepSelectionValid(in: accounts)
        }
        .onChange(of: state.settingsAccountID) { _, accountID in
            guard let accountID,
                  state.accounts.contains(where: { $0.id == accountID }) else {
                return
            }
            local.selectedAccountID = accountID
        }
        .onChange(of: local.selectedAccountID) { _, accountID in
            guard let accountID,
                  let account = state.accounts.first(where: { $0.id == accountID }) else {
                return
            }
            state.cancelMicrosoftAuthorization()
            editor.load(account)
        }
        .onDisappear {
            state.cancelMicrosoftAuthorization()
            editor.cancelVerification()
        }
        .sheet(isPresented: $local.showingAddAccount) {
            AddAccountView(state: state)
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

    private var accountList: some View {
        VStack(spacing: 0) {
            List(selection: $local.selectedAccountID) {
                ForEach(state.accounts) { account in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(account.title)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Theme.ink)
                            .lineLimit(1)
                        Text("\(account.mailProtocol.displayName) · \(account.email)")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.muted)
                            .lineLimit(1)
                    }
                    .padding(.vertical, 3)
                    .tag(account.id)
                }
            }
            .listStyle(.sidebar)

            Divider()
                .overlay(Theme.hairline)

            HStack {
                Button {
                    local.showingAddAccount = true
                } label: {
                    Label("添加账户…", systemImage: "plus")
                        .font(.system(size: 12))
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.muted)

                Spacer()
            }
            .padding(.horizontal, 14)
            .frame(height: 42)
        }
        .background(Color(nsColor: .controlBackgroundColor))
    }

    @ViewBuilder
    private var editorPane: some View {
        if let account = selectedAccount {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(account.title)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                    Text("\(account.mailProtocol.displayName) · \(account.email)")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.muted)
                }
                .padding(.horizontal, 24)
                .padding(.top, 22)
                .padding(.bottom, 18)

                Divider()
                    .overlay(Theme.hairline)

                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        AccountForm(
                            draft: $editor.draft,
                            mode: .edit,
                            isBusy: editor.isBusy,
                            onReauthorize: account.authentication == .microsoftOAuth2
                                ? { reauthorize(account) }
                                : nil,
                            isAwaitingMicrosoftLogin: editor.isAwaitingMicrosoftLogin,
                            microsoftOAuthConfigured: state.isMicrosoftOAuthConfigured
                        )

                        if let errorMessage = editor.errorMessage {
                            errorBanner(errorMessage)
                        }
                    }
                    .padding(24)
                }

                Divider()
                    .overlay(Theme.hairline)

                HStack(spacing: 10) {
                    Button("移除账户…", role: .destructive) {
                        local.accountPendingRemoval = account
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.red)
                    .disabled(editor.isBusy)

                    Spacer()

                    if editor.isBusy {
                        Button("取消验证") {
                            state.cancelMicrosoftAuthorization()
                            editor.cancelVerification()
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(Theme.muted)
                    } else {
                        Button("还原") {
                            editor.load(account)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(Theme.muted)
                        .disabled(!editor.isDirty)
                    }

                    Button {
                        save(account)
                    } label: {
                        HStack(spacing: 6) {
                            if editor.isBusy {
                                ProgressView()
                                    .controlSize(.mini)
                                    .scaleEffect(0.72)
                            }
                            Text(
                                editor.isBusy
                                    ? (editor.isAwaitingMicrosoftLogin
                                        ? "正在等待登录…"
                                        : "正在验证…")
                                    : "保存"
                            )
                                .font(.system(size: 12, weight: .medium))
                        }
                        .frame(minWidth: 72)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accent)
                    .disabled(editor.isBusy || !editor.isDirty)
                    .keyboardShortcut(.defaultAction)
                }
                .padding(.horizontal, 24)
                .frame(height: 54)
            }
        } else {
            VStack(spacing: 10) {
                Image(systemName: "person.crop.circle.badge.plus")
                    .font(.system(size: 28, weight: .light))
                    .foregroundStyle(Theme.tertiary)
                Text("选择或添加一个邮箱账户")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.muted)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var selectedAccount: MailAccount? {
        guard let selectedAccountID = local.selectedAccountID else { return nil }
        return state.accounts.first { $0.id == selectedAccountID }
    }

    private func selectInitialAccount() {
        let preferred = state.settingsAccountID.flatMap { accountID in
            state.accounts.first { $0.id == accountID }
        }
        guard let account = preferred ?? state.accounts.first else {
            local.selectedAccountID = nil
            return
        }
        local.selectedAccountID = account.id
        editor.load(account)
    }

    private func keepSelectionValid(in accounts: [MailAccount]) {
        if let selectedAccountID = local.selectedAccountID,
           accounts.contains(where: { $0.id == selectedAccountID }) {
            return
        }
        let preferred = state.settingsAccountID.flatMap { accountID in
            accounts.first { $0.id == accountID }
        }
        if let account = preferred ?? accounts.first {
            local.selectedAccountID = account.id
            editor.load(account)
        } else {
            local.selectedAccountID = nil
            editor.clear()
        }
    }

    private func save(_ account: MailAccount) {
        guard let proposed = editor.draft.makeAccount(id: account.id) else {
            editor.showError("请检查服务器和端口。")
            return
        }
        guard proposed.email == account.email,
              proposed.mailProtocol == account.mailProtocol,
              proposed.authentication == account.authentication else {
            editor.showError("邮箱地址、协议和认证方式创建后不可修改。")
            return
        }

        let newPassword = editor.draft.password
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let passwordToStore = newPassword.isEmpty ? nil : newPassword
        let needsVerification = !account.hasSameConnection(as: proposed) || passwordToStore != nil

        state.cancelMicrosoftAuthorization()
        let token = editor.beginVerification()
        editor.verificationTask = Task { @MainActor in
            do {
                if needsVerification {
                    let temporaryCredential = passwordToStore.map(MailCredential.password)
                    try await state.verifyAccount(proposed, credential: temporaryCredential)
                }

                guard !Task.isCancelled, editor.isCurrent(token) else { return }
                try await state.updateAccount(proposed, password: passwordToStore)
                guard editor.isCurrent(token) else { return }
                editor.finishVerification(token)
                editor.markSaved(proposed)
            } catch {
                guard !Task.isCancelled, editor.isCurrent(token) else { return }
                editor.failVerification(token, error: error)
            }
        }
    }

    private func reauthorize(_ account: MailAccount) {
        guard account.authentication == .microsoftOAuth2 else { return }
        guard state.isMicrosoftOAuthConfigured else {
            editor.showError("此版本未配置 Microsoft 登录")
            return
        }

        state.cancelMicrosoftAuthorization()
        let token = editor.beginVerification()
        editor.isAwaitingMicrosoftLogin = true
        editor.verificationTask = Task { @MainActor in
            do {
                let authorization = try await state.authorizeMicrosoftAccount(account)
                editor.isAwaitingMicrosoftLogin = false
                guard !Task.isCancelled, editor.isCurrent(token) else { return }
                try await state.verifyAccount(
                    account,
                    credential: .oauthAccessToken(authorization.accessToken)
                )
                guard !Task.isCancelled, editor.isCurrent(token) else { return }
                try await state.updateAccount(
                    account,
                    microsoftAuthorization: authorization
                )
                guard editor.isCurrent(token) else { return }
                editor.finishVerification(token)
            } catch {
                editor.isAwaitingMicrosoftLogin = false
                guard !Task.isCancelled, editor.isCurrent(token) else { return }
                editor.failVerification(token, error: error)
            }
        }
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 7) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11))
                .foregroundStyle(Color.orange)
                .padding(.top, 1)
            Text(message)
                .font(.system(size: 11))
                .foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Theme.control)
                .overlay {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .stroke(Theme.hairline, lineWidth: 1)
                }
        )
    }
}

private struct SettingsWindowSizer: NSViewRepresentable {
    let size: CGSize

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        resize(windowOf: view)
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        resize(windowOf: view)
    }

    private func resize(windowOf view: NSView) {
        DispatchQueue.main.async {
            guard let window = view.window else { return }
            window.backgroundColor = .windowBackgroundColor
            let target = NSSize(width: size.width, height: size.height)
            window.contentMinSize = target
            window.contentMaxSize = target
            if window.contentView?.frame.size != target {
                window.setContentSize(target)
            }
            clamp(window)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                clamp(window)
            }
        }
    }

    private func clamp(_ window: NSWindow) {
        guard let screen = window.screen ?? NSScreen.main else { return }
        var frame = window.frame
        let visible = screen.visibleFrame
        if frame.maxY > visible.maxY {
            frame.origin.y = visible.maxY - frame.height
        }
        if frame.minY < visible.minY {
            frame.origin.y = visible.minY
        }
        if frame.maxX > visible.maxX {
            frame.origin.x = visible.maxX - frame.width
        }
        if frame.minX < visible.minX {
            frame.origin.x = visible.minX
        }
        if frame != window.frame {
            window.setFrame(frame, display: true)
        }
    }
}

@MainActor
private final class AccountsSettingsLocalState: ObservableObject {
    @Published var selectedAccountID: UUID?
    @Published var showingAddAccount = false
    @Published var accountPendingRemoval: MailAccount?
}

@MainActor
private final class AccountEditorState: ObservableObject {
    @Published var draft = AccountDraft()
    @Published private(set) var baseline = AccountDraft()
    @Published var isBusy = false
    @Published var isAwaitingMicrosoftLogin = false
    @Published var errorMessage: String?

    var verificationTask: Task<Void, Never>?

    var isDirty: Bool {
        draft != baseline
    }

    private var verificationToken: UUID?

    func load(_ account: MailAccount) {
        cancelVerification()
        draft = AccountDraft(account: account)
        baseline = draft
        errorMessage = nil
    }

    func clear() {
        cancelVerification()
        draft = AccountDraft()
        baseline = draft
        errorMessage = nil
    }

    func markSaved(_ account: MailAccount) {
        draft = AccountDraft(account: account)
        baseline = draft
    }

    func beginVerification() -> UUID {
        verificationTask?.cancel()
        let token = UUID()
        verificationToken = token
        isBusy = true
        errorMessage = nil
        return token
    }

    func isCurrent(_ token: UUID) -> Bool {
        verificationToken == token
    }

    func finishVerification(_ token: UUID) {
        guard verificationToken == token else { return }
        verificationToken = nil
        verificationTask = nil
        isBusy = false
        isAwaitingMicrosoftLogin = false
    }

    func failVerification(_ token: UUID, error: Error) {
        guard verificationToken == token else { return }
        verificationToken = nil
        verificationTask = nil
        isBusy = false
        isAwaitingMicrosoftLogin = false
        errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    func showError(_ message: String) {
        errorMessage = message
    }

    func cancelVerification() {
        verificationTask?.cancel()
        verificationTask = nil
        verificationToken = nil
        isBusy = false
        isAwaitingMicrosoftLogin = false
    }
}
