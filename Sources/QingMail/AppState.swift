import AppKit
import Foundation

enum BodyLoadState {
    case loading
    case loaded(ParsedMessageBody)
    case failed(String)
}

struct MessageDeletionRequest: Identifiable {
    let id = UUID()
    let messageIDs: Set<String>
    let imapCount: Int
    let localCopyCount: Int
    let unsupportedCount: Int

    var actionableCount: Int {
        imapCount + localCopyCount
    }
}

private struct SyncPersistenceOutcome: Sendable {
    let retainedLocalCopyServerIDs: Set<String>
}

@MainActor
final class AppState: ObservableObject {
    @Published private(set) var accounts: [MailAccount]
    @Published private(set) var messages: [MailMessage] = [] {
        didSet {
            DockBadge.update(for: messages)
        }
    }
    @Published var selectedAccountID: UUID?
    @Published var selectedMessageID: String?
    @Published private(set) var selectedMessageIDs: Set<String> = []
    @Published var searchText = ""
    @Published var isSidebarVisible = true
    @Published private(set) var searchFocusRequestToken = 0
    @Published var showingAddAccount = false
    @Published var settingsAccountID: UUID?
    @Published private(set) var settingsRequestToken = 0
    @Published var bodyStates: [String: BodyLoadState] = [:]
    @Published var remoteContentMessageIDs: Set<String> = []
    @Published private(set) var refreshingAccountIDs: Set<UUID> = []
    @Published private(set) var accountErrors: [UUID: String] = [:]
    @Published private(set) var lastRefresh: Date?
    @Published private(set) var autoRefreshInterval: AutoRefreshInterval = .fifteenMinutes
    @Published private(set) var readingTheme: ReadingTheme = .followSystem
    @Published private(set) var generationByAccountID: [UUID: String] = [:]
    @Published private(set) var knownInventoryByAccountID: [UUID: [MailInventoryEntry]] = [:]
    @Published private(set) var hasMoreByAccount: [UUID: Bool] = [:]
    @Published private(set) var lastSyncByAccount: [UUID: Date] = [:]
    @Published private(set) var isLoadingMore = false
    @Published private(set) var loadMoreFailures: [UUID: String] = [:]
    @Published private(set) var cacheBytes = 0
    @Published private(set) var cacheLimitBytes = MailStore.defaultBodyCacheLimitBytes
    @Published private(set) var localCopyCount = 0
    @Published private(set) var isClearingCache = false
    @Published private(set) var isMutatingMessages = false
    @Published var messageDeletionRequest: MessageDeletionRequest?

    var isMicrosoftOAuthConfigured: Bool { oauthService != nil }

    private let accountStore: AccountStore
    private let mailStore: MailStore?
    private let credentialProvider: any MailCredentialProviding
    private let serviceFactory: (MailAccount, any MailCredentialProviding) -> any MailServicing
    private let oauthService: MicrosoftOAuthTokenService?
    private let oauthAuthorizer = MicrosoftOAuthAuthorizer()
    private let storeQueue = DispatchQueue(label: "com.michael.qingmail.store-access")
    private var services: [UUID: any MailServicing] = [:]
    private var refreshTasks: [UUID: Task<Void, Never>] = [:]
    private var refreshTokens: [UUID: UUID] = [:]
    private var loadMoreTask: Task<Void, Never>?
    private var loadMoreToken: UUID?
    private var bodyTasks: [String: Task<Void, Never>] = [:]
    private var bodyTokens: [String: UUID] = [:]
    private var bodyTaskAccountIDs: [String: UUID] = [:]
    private var bodyEpochs: [UUID: UInt64] = [:]
    private var cacheEpoch: UInt64 = 0
    private var bodyOrder: [String] = []
    private var lastUserSelectedMessageID: String?
    private var readMarkRequests: Set<String> = []
    private let bodyCacheLimit = 12
    private var isDemo = false
    private var autoRefreshTask: Task<Void, Never>?
    private static let autoRefreshDefaultsKey = "autoRefreshIntervalSeconds"
    private static let readingThemeDefaultsKey = "readingTheme"

    init(
        accountStore: AccountStore = AccountStore(),
        passwordProvider: @escaping @Sendable (UUID) -> String? = { KeychainStore.password(for: $0) },
        oauthService: MicrosoftOAuthTokenService? = nil,
        serviceFactory: ((MailAccount, any MailCredentialProviding) -> any MailServicing)? = nil,
        mailStore: MailStore? = nil
    ) {
        self.accountStore = accountStore
        let resolvedOAuthService = oauthService ?? (try? MicrosoftOAuthConfiguration.resolve())
            .map { MicrosoftOAuthTokenService(configuration: $0) }
        self.oauthService = resolvedOAuthService
        self.credentialProvider = AppMailCredentialProvider(
            passwordProvider: passwordProvider,
            oauthService: resolvedOAuthService
        )
        self.serviceFactory = serviceFactory ?? { account, credentialProvider in
            MailService(account: account, credentialProvider: credentialProvider)
        }
        if let raw = UserDefaults.standard.object(forKey: Self.autoRefreshDefaultsKey) as? Int,
           let interval = AutoRefreshInterval(rawValue: raw) {
            autoRefreshInterval = interval
        }
        if let raw = UserDefaults.standard.string(forKey: Self.readingThemeDefaultsKey),
           let theme = ReadingTheme(rawValue: raw) {
            readingTheme = theme
        }

        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--demo") {
            self.mailStore = mailStore
            let demo = DemoData.make()
            isDemo = true
            accounts = demo.accounts
            showingAddAccount = ProcessInfo.processInfo.environment["QINGMAIL_SNAPSHOT_NEW_ACCOUNT"] == "1"
            messages = demo.messages
            selectedAccountID = nil
            selectedMessageID = demo.messages.first?.id
            selectedMessageIDs = demo.messages.first.map { [$0.id] } ?? []
            if let first = demo.messages.first {
                bodyStates[first.id] = .loaded(DemoData.body(for: first))
                bodyOrder = [first.id]
            }
            lastRefresh = Date()
            DockBadge.update(for: messages)
            return
        }
        #endif
        let resolvedStore = mailStore ?? (try? MailStore())
        self.mailStore = resolvedStore
        Task {
            await AttachmentOpener.shared.cleanupExpired()
        }
        let loaded = accountStore.load()
        accounts = loaded

        if let resolvedStore {
            cacheLimitBytes = resolvedStore.bodyCacheLimitBytes
            let accountIDs = Set(loaded.map(\.id))
            if let cached = try? resolvedStore.loadAllMessages() {
                messages = cached
                    .filter { accountIDs.contains($0.accountID) }
                    .sorted(by: Self.messageOrder)
            }
            for account in loaded {
                guard let state = try? resolvedStore.mailboxState(accountID: account.id) else {
                    continue
                }
                generationByAccountID[account.id] = state.generation
                knownInventoryByAccountID[account.id] = state.inventory
                hasMoreByAccount[account.id] = state.hasMore
                if let lastSync = state.lastSync {
                    lastSyncByAccount[account.id] = lastSync
                }
            }
            lastRefresh = lastSyncByAccount.values.max()
        }
        selectFirstVisibleMessage()
        DockBadge.update(for: messages)
        installRefreshTriggers()
        if loaded.isEmpty {
            showingAddAccount = true
        } else {
            Task { @MainActor [weak self] in
                await self?.refreshCacheStats()
                await self?.refresh()
                self?.restartAutoRefresh()
            }
        }
    }

    private static func messageOrder(_ lhs: MailMessage, _ rhs: MailMessage) -> Bool {
        if lhs.date == rhs.date {
            return lhs.serverID > rhs.serverID
        }
        return lhs.date > rhs.date
    }

    private func performStore<T: Sendable>(
        _ operation: @escaping @Sendable (MailStore) throws -> T
    ) async throws -> T {
        guard let mailStore else {
            throw MailError.invalidInput("本地邮件库不可用")
        }
        return try await withCheckedThrowingContinuation { continuation in
            storeQueue.async {
                do {
                    continuation.resume(returning: try operation(mailStore))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func refreshCacheStats() async {
        guard let mailStore else {
            cacheBytes = 0
            localCopyCount = 0
            return
        }
        do {
            let counts = try await performStore { store in
                (
                    try store.cachedBodyByteCount(),
                    try store.localCopyCount()
                )
            }
            cacheBytes = counts.0
            localCopyCount = counts.1
            cacheLimitBytes = mailStore.bodyCacheLimitBytes
        } catch {
            return
        }
    }

    func clearLocalCache() async throws {
        guard !isClearingCache else { return }
        isClearingCache = true
        defer { isClearingCache = false }

        cacheEpoch &+= 1
        invalidateAllRefreshes()
        invalidateLoadMore()
        invalidateAllBodyLoads()

        if mailStore != nil {
            try await performStore { store in
                try store.clearAllCache()
            }
        }

        messages.removeAll()
        bodyStates.removeAll()
        bodyOrder.removeAll()
        remoteContentMessageIDs.removeAll()
        selectedMessageID = nil
        selectedMessageIDs = []
        lastUserSelectedMessageID = nil
        generationByAccountID.removeAll()
        knownInventoryByAccountID.removeAll()
        hasMoreByAccount.removeAll()
        lastSyncByAccount.removeAll()
        accountErrors.removeAll()
        refreshingAccountIDs.removeAll()
        lastRefresh = nil
        loadMoreFailures.removeAll()
        isLoadingMore = false
        cacheBytes = 0
        localCopyCount = 0
    }

    var isRefreshing: Bool {
        !refreshingAccountIDs.isEmpty
    }

    var filteredMessages: [MailMessage] {
        let byAccount = selectedAccountID.map { accountID in
            messages.filter { $0.accountID == accountID }
        } ?? messages

        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return byAccount }
        return byAccount.filter {
            $0.subject.localizedCaseInsensitiveContains(query)
                || $0.sender.displayName.localizedCaseInsensitiveContains(query)
                || $0.sender.address.localizedCaseInsensitiveContains(query)
        }
    }

    var selectedMessage: MailMessage? {
        guard selectedMessageIDs.count <= 1, let selectedMessageID else { return nil }
        return messages.first { $0.id == selectedMessageID }
    }

    var selectedMessages: [MailMessage] {
        guard !selectedMessageIDs.isEmpty else { return [] }
        return filteredMessages.filter { selectedMessageIDs.contains($0.id) }
    }

    var hasMultipleSelection: Bool {
        selectedMessages.count > 1
    }

    var canMarkSelectedMessages: Bool {
        selectedMessages.contains {
            !$0.isLocalCopy && account(for: $0)?.mailProtocol == .imap
        }
    }

    var canDeleteSelectedMessages: Bool {
        selectedMessages.contains { $0.isLocalCopy }
            || selectedMessages.contains {
                !$0.isLocalCopy && account(for: $0)?.mailProtocol == .imap
            }
    }

    var selectedAccount: MailAccount? {
        guard let selectedAccountID else { return nil }
        return accounts.first { $0.id == selectedAccountID }
    }

    var unreadCount: Int {
        let scoped = selectedAccountID.map { accountID in
            messages.filter { $0.accountID == accountID }
        } ?? messages
        return scoped.filter { $0.isUnread && !$0.isLocalCopy }.count
    }

    var totalUnreadCount: Int {
        DockBadge.unreadCount(in: messages)
    }

    func unreadCount(for account: MailAccount) -> Int {
        messages.filter {
            $0.accountID == account.id && $0.isUnread && !$0.isLocalCopy
        }.count
    }

    func selectAccount(_ accountID: UUID?) {
        selectedAccountID = accountID
        selectFirstVisibleMessage()
    }

    func updateSelection(_ messageIDs: Set<String>) {
        let visible = Set(filteredMessages.map(\.id))
        let selection = messageIDs.intersection(visible)
        selectedMessageIDs = selection
        if selection.count == 1, let id = selection.first {
            selectedMessageID = id
            lastUserSelectedMessageID = id
        } else {
            selectedMessageID = nil
            lastUserSelectedMessageID = nil
        }
    }

    func selectMessageForContextMenu(_ messageID: String) {
        guard !selectedMessageIDs.contains(messageID) else { return }
        updateSelection([messageID])
    }

    func reconcileSelectionAfterFilterChange() {
        let visibleIDs = Set(filteredMessages.map(\.id))
        let selection = selectedMessageIDs.intersection(visibleIDs)
        selectedMessageIDs = selection
        if selection.isEmpty {
            setAutomaticSelection(filteredMessages.first?.id)
        } else if selection.count == 1, let id = selection.first {
            selectedMessageID = id
            if lastUserSelectedMessageID != id {
                lastUserSelectedMessageID = nil
            }
        } else {
            selectedMessageID = nil
            lastUserSelectedMessageID = nil
        }
    }

    func requestAccountSettings(for accountID: UUID) {
        settingsAccountID = accountID
        settingsRequestToken += 1
    }

    func toggleSidebar() {
        isSidebarVisible.toggle()
    }

    func requestSearchFocus() {
        searchFocusRequestToken += 1
    }

    func refresh() async {
        if isDemo {
            lastRefresh = Date()
            return
        }
        guard !accounts.isEmpty else {
            showingAddAccount = true
            return
        }

        let tasks = accounts.map { beginRefresh(accountID: $0.id) }
        for task in tasks {
            await task.value
        }
    }

    func refresh(accountID: UUID) async {
        if isDemo {
            lastRefresh = Date()
            return
        }
        await beginRefresh(accountID: accountID).value
    }

    func loadMore(accountID: UUID? = nil) async {
        if let existing = loadMoreTask {
            await existing.value
            return
        }
        if isDemo {
            return
        }
        if let requestedAccountID = accountID ?? selectedAccountID {
            guard refreshTasks[requestedAccountID] == nil else { return }
        } else {
            guard refreshTasks.isEmpty else { return }
        }

        let token = UUID()
        loadMoreToken = token
        isLoadingMore = true
        if let requestedAccountID = accountID ?? selectedAccountID {
            loadMoreFailures.removeValue(forKey: requestedAccountID)
        } else {
            loadMoreFailures.removeAll()
        }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.loadMoreToken == token {
                    self.loadMoreTask = nil
                    self.loadMoreToken = nil
                    self.isLoadingMore = false
                }
            }
            await self.performLoadMore(accountID: accountID, token: token)
        }
        loadMoreTask = task
        await task.value
    }

    func setAutoRefreshInterval(_ interval: AutoRefreshInterval) {
        guard interval != autoRefreshInterval else { return }
        autoRefreshInterval = interval
        UserDefaults.standard.set(interval.rawValue, forKey: Self.autoRefreshDefaultsKey)
        restartAutoRefresh()
    }

    func setReadingTheme(_ theme: ReadingTheme) {
        guard theme != readingTheme else { return }
        readingTheme = theme
        UserDefaults.standard.set(theme.rawValue, forKey: Self.readingThemeDefaultsKey)
    }

    func loadBodyIfNeeded(for message: MailMessage) {
        guard bodyStates[message.id] == nil else { return }
        #if DEBUG
        if isDemo {
            bodyStates[message.id] = .loaded(DemoData.body(for: message))
            cacheBodyID(message.id)
            return
        }
        #endif
        guard accounts.contains(where: { $0.id == message.accountID }) else {
            bodyStates[message.id] = .failed("账户连接不可用，请刷新后重试。")
            return
        }

        bodyStates[message.id] = .loading
        let token = UUID()
        let accountID = message.accountID
        let generation = generationByAccountID[accountID]
        let bodyEpoch = bodyEpochs[accountID, default: 0]
        let expectedCacheEpoch = cacheEpoch
        bodyTokens[message.id] = token
        bodyTaskAccountIDs[message.id] = accountID
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performBodyLoad(
                for: message,
                token: token,
                generation: generation,
                bodyEpoch: bodyEpoch,
                cacheEpoch: expectedCacheEpoch
            )
            if self.bodyTokens[message.id] == token {
                self.bodyTasks.removeValue(forKey: message.id)
                self.bodyTokens.removeValue(forKey: message.id)
                self.bodyTaskAccountIDs.removeValue(forKey: message.id)
            }
        }
        bodyTasks[message.id] = task
    }

    func retryBody(for message: MailMessage) {
        bodyTasks[message.id]?.cancel()
        bodyTasks.removeValue(forKey: message.id)
        bodyTokens.removeValue(forKey: message.id)
        bodyTaskAccountIDs.removeValue(forKey: message.id)
        bodyStates.removeValue(forKey: message.id)
        loadBodyIfNeeded(for: message)
    }

    func openMessage(_ message: MailMessage) {
        loadBodyIfNeeded(for: message)
        if case .loaded = bodyStates[message.id] {
            markViewedMessageReadIfNeeded(message.id)
        }
    }

    func markSelectedMessages(unread: Bool) async {
        let eligible = selectedMessages.filter {
            !$0.isLocalCopy && account(for: $0)?.mailProtocol == .imap
        }
        guard !eligible.isEmpty else {
            if let accountID = selectedMessages.first?.accountID {
                accountErrors[accountID] = "POP3 邮件没有可同步的已读状态。"
            }
            return
        }
        await setUnreadState(unread, for: eligible)
    }

    func markMessage(_ message: MailMessage, unread: Bool) async {
        guard !message.isLocalCopy, account(for: message)?.mailProtocol == .imap else {
            accountErrors[message.accountID] = "POP3 邮件没有可同步的已读状态。"
            return
        }
        await setUnreadState(unread, for: [message])
    }

    func requestDeleteSelectedMessages() {
        requestDeletion(for: selectedMessages)
    }

    func requestDelete(_ message: MailMessage) {
        requestDeletion(for: [message])
    }

    func cancelMessageDeletion() {
        messageDeletionRequest = nil
    }

    func confirmDeleteSelectedMessages() async {
        guard let request = messageDeletionRequest else { return }
        messageDeletionRequest = nil
        let selected = messages.filter { request.messageIDs.contains($0.id) }
        await deleteMessages(selected)
    }

    func toggleRemoteContent(for message: MailMessage) {
        if remoteContentMessageIDs.contains(message.id) {
            remoteContentMessageIDs.remove(message.id)
        } else {
            remoteContentMessageIDs.insert(message.id)
        }
    }

    func addAccount(
        _ account: MailAccount,
        password: String? = nil,
        microsoftAuthorization: MicrosoftOAuthAuthorization? = nil
    ) async throws {
        guard !accounts.contains(where: { $0.id == account.id }) else {
            throw MailError.invalidInput("账户已存在")
        }
        switch account.authentication {
        case .password:
            guard let password,
                  !password.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw MailError.invalidInput("请输入密码或邮箱授权码。")
            }
            try await savePassword(password, for: account.id)
        case .microsoftOAuth2:
            guard let microsoftAuthorization else {
                throw MicrosoftOAuthError.reauthorizationRequired
            }
            guard let oauthService else {
                throw MicrosoftOAuthError.missingClientID
            }
            do {
                try await oauthService.saveAuthorization(
                    microsoftAuthorization,
                    for: account.id
                )
            } catch {
                throw MicrosoftOAuthError.tokenExchangeFailed
            }
        }

        guard !accounts.contains(where: { $0.id == account.id }) else {
            await rollbackCredentialWrite(
                accountID: account.id,
                wrotePassword: account.authentication == .password,
                previousPassword: nil,
                wroteOAuthToken: account.authentication == .microsoftOAuth2,
                previousOAuthToken: nil
            )
            throw MailError.invalidInput("账户已存在")
        }
        var updated = accounts
        updated.append(account)
        do {
            try accountStore.save(updated)
        } catch {
            if account.authentication == .password {
                await deletePassword(for: account.id)
            } else {
                await oauthService?.deleteTokens(for: account.id)
            }
            throw MailError.invalidInput("无法保存账户配置：\(error.localizedDescription)")
        }

        accounts = updated
        services[account.id] = serviceFactory(account, credentialProvider)
        showingAddAccount = false
        selectedAccountID = account.id
        Task { await refresh(accountID: account.id) }
        restartAutoRefresh()
    }

    func updateAccount(
        _ account: MailAccount,
        password: String? = nil,
        microsoftAuthorization: MicrosoftOAuthAuthorization? = nil
    ) async throws {
        guard let initialIndex = accounts.firstIndex(where: { $0.id == account.id }) else {
            throw MailError.invalidInput("账户不存在")
        }
        let previous = accounts[initialIndex]
        guard previous.email == account.email,
              previous.mailProtocol == account.mailProtocol,
              previous.authentication == account.authentication else {
            throw MailError.invalidInput("邮箱地址、协议和认证方式创建后不可修改")
        }
        let newPassword = password.flatMap {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0
        }
        guard account.authentication == .password || newPassword == nil else {
            throw MailError.invalidInput("Microsoft 账户不能保存密码。")
        }

        var previousPassword: String?
        if let newPassword {
            previousPassword = await readPassword(for: account.id)
            try await savePassword(newPassword, for: account.id)
        }
        var previousOAuthToken: StoredMicrosoftOAuthToken?
        if let microsoftAuthorization {
            guard let oauthService else {
                throw MicrosoftOAuthError.missingClientID
            }
            previousOAuthToken = try? await oauthService.storedToken(for: account.id)
            do {
                try await oauthService.saveAuthorization(
                    microsoftAuthorization,
                    for: account.id
                )
            } catch {
                throw MicrosoftOAuthError.tokenExchangeFailed
            }
        }

        guard let currentIndex = accounts.firstIndex(where: { $0.id == account.id }) else {
            await rollbackCredentialWrite(
                accountID: account.id,
                wrotePassword: newPassword != nil,
                previousPassword: nil,
                wroteOAuthToken: microsoftAuthorization != nil,
                previousOAuthToken: nil
            )
            throw MailError.invalidInput("账户已被删除，未保存更改。")
        }
        var updated = accounts
        updated[currentIndex] = account
        do {
            try accountStore.save(updated)
        } catch {
            await rollbackCredentialWrite(
                accountID: account.id,
                wrotePassword: newPassword != nil,
                previousPassword: previousPassword,
                wroteOAuthToken: microsoftAuthorization != nil,
                previousOAuthToken: previousOAuthToken
            )
            throw MailError.invalidInput("无法保存账户配置：\(error.localizedDescription)")
        }
        accounts = updated

        let connectionChanged = !previous.hasSameConnection(as: account)
        guard connectionChanged || newPassword != nil || microsoftAuthorization != nil else {
            return
        }

        cacheEpoch &+= 1
        invalidateRefresh(for: account.id)
        invalidateLoadMore()
        invalidateBodyLoads(for: account.id)
        if let service = services.removeValue(forKey: account.id) {
            Task { await service.close() }
        }
        if connectionChanged {
            generationByAccountID.removeValue(forKey: account.id)
            knownInventoryByAccountID.removeValue(forKey: account.id)
            hasMoreByAccount.removeValue(forKey: account.id)
            lastSyncByAccount.removeValue(forKey: account.id)
            lastRefresh = lastSyncByAccount.values.max()
            discardMessages(for: account.id)
            deleteStoreData(for: account.id)
        }

        services[account.id] = serviceFactory(account, credentialProvider)
        Task { await refresh(accountID: account.id) }
    }

    func removeAccount(_ account: MailAccount) {
        cacheEpoch &+= 1
        invalidateRefresh(for: account.id)
        invalidateLoadMore()
        invalidateBodyLoads(for: account.id)
        if let service = services[account.id] {
            Task { await service.close() }
        }
        services.removeValue(forKey: account.id)
        cancelMicrosoftAuthorization()
        Task.detached {
            KeychainStore.deletePassword(for: account.id)
        }
        Task {
            await oauthService?.deleteTokens(for: account.id)
        }
        Task {
            await AttachmentOpener.shared.removeAccount(account.id)
        }
        accounts.removeAll { $0.id == account.id }
        try? accountStore.save(accounts)
        generationByAccountID.removeValue(forKey: account.id)
        knownInventoryByAccountID.removeValue(forKey: account.id)
        hasMoreByAccount.removeValue(forKey: account.id)
        lastSyncByAccount.removeValue(forKey: account.id)
        lastRefresh = lastSyncByAccount.values.max()
        discardMessages(for: account.id)
        deleteStoreData(for: account.id)
        if selectedAccountID == account.id {
            selectedAccountID = nil
        }
        if settingsAccountID == account.id {
            settingsAccountID = nil
        }
        selectFirstVisibleMessage()
        if accounts.isEmpty {
            showingAddAccount = true
        }
        restartAutoRefresh()
    }

    func authorizeMicrosoftAccount(
        _ account: MailAccount
    ) async throws -> MicrosoftOAuthAuthorization {
        guard account.authentication == .microsoftOAuth2 else {
            throw MailError.invalidInput("该账户未启用 Microsoft 登录。")
        }
        guard let oauthService else {
            throw MicrosoftOAuthError.missingClientID
        }
        return try await oauthAuthorizer.authorize(
            account: account,
            service: oauthService
        )
    }

    func cancelMicrosoftAuthorization() {
        oauthAuthorizer.cancel()
    }

    func verifyAccount(
        _ account: MailAccount,
        credential: MailCredential? = nil
    ) async throws {
        let provider: any MailCredentialProviding
        if let credential {
            provider = FixedMailCredentialProvider(credential)
        } else {
            provider = credentialProvider
        }
        let service = serviceFactory(account, provider)
        do {
            _ = try await service.loadInbox(limit: 1)
        } catch {
            await service.close()
            throw error
        }
        await service.close()
    }

    func clearSearch() {
        searchText = ""
        selectFirstVisibleMessage()
    }

    private func selectFirstVisibleMessage() {
        let visible = filteredMessages
        if let selectedMessageID,
           selectedMessageIDs.count == 1,
           visible.contains(where: { $0.id == selectedMessageID }) {
            return
        }
        setAutomaticSelection(visible.first?.id)
    }

    private func setAutomaticSelection(_ messageID: String?) {
        selectedMessageID = messageID
        selectedMessageIDs = messageID.map { [$0] } ?? []
        lastUserSelectedMessageID = nil
    }

    private func cacheBodyID(_ id: String) {
        bodyOrder.removeAll { $0 == id }
        bodyOrder.append(id)
        while bodyOrder.count > bodyCacheLimit {
            let oldest = bodyOrder.removeFirst()
            bodyStates.removeValue(forKey: oldest)
        }
    }

    private func markViewedMessageReadIfNeeded(_ messageID: String) {
        guard selectedMessageIDs == [messageID],
              selectedMessageID == messageID,
              lastUserSelectedMessageID == messageID,
              !readMarkRequests.contains(messageID),
              let message = messages.first(where: { $0.id == messageID }),
              message.isUnread,
              !message.isLocalCopy,
              accounts.first(where: { $0.id == message.accountID })?.mailProtocol == .imap else {
            return
        }
        readMarkRequests.insert(messageID)
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.readMarkRequests.remove(messageID) }
            await self.setUnreadState(false, for: [message])
        }
    }

    private func setUnreadState(
        _ unread: Bool,
        for candidates: [MailMessage]
    ) async {
        guard !isMutatingMessages else { return }
        let eligible = candidates.filter {
            !$0.isLocalCopy && account(for: $0)?.mailProtocol == .imap
        }
        guard !eligible.isEmpty else { return }

        isMutatingMessages = true
        defer { isMutatingMessages = false }

        for accountID in Set(eligible.map(\.accountID)) {
            await waitForRefresh(accountID: accountID)
        }
        var previous: [String: Bool] = [:]
        for message in eligible {
            previous[message.id] = message.isUnread
        }
        applyUnread(unread, to: Set(previous.keys))
        await persistUnread(unread, for: eligible)

        let grouped = Dictionary(grouping: eligible, by: \.accountID)
        for (accountID, messages) in grouped {
            guard accounts.contains(where: {
                $0.id == accountID && $0.mailProtocol == .imap
            }) else {
                await restoreUnread(previous, accountID: accountID)
                continue
            }
            guard let service = await ensureService(for: accountID) else {
                await restoreUnread(previous, accountID: accountID)
                accountErrors[accountID] = "账户连接不可用，已读状态未保存。"
                continue
            }
            do {
                try await service.setUnread(
                    unread,
                    serverIDs: messages.map(\.serverID)
                )
                accountErrors.removeValue(forKey: accountID)
            } catch {
                await restoreUnread(previous, accountID: accountID)
                accountErrors[accountID] = (error as? LocalizedError)?.errorDescription
                    ?? error.localizedDescription
            }
        }
    }

    private func applyUnread(_ unread: Bool, to messageIDs: Set<String>) {
        for index in messages.indices where messageIDs.contains(messages[index].id) {
            guard messages[index].isUnread != unread else { continue }
            messages[index] = messages[index].withUnread(unread)
        }
    }

    private func restoreUnread(
        _ previous: [String: Bool],
        accountID: UUID
    ) async {
        var restoreIDs: Set<String> = []
        for (messageID, unread) in previous {
            guard let index = messages.firstIndex(where: {
                $0.id == messageID && $0.accountID == accountID
            }) else {
                continue
            }
            messages[index] = messages[index].withUnread(unread)
            restoreIDs.insert(messageID)
        }
        let restored = messages.filter {
            $0.accountID == accountID && restoreIDs.contains($0.id)
        }
        guard !restored.isEmpty else { return }
        let grouped = Dictionary(grouping: restored, by: \.isUnread)
        for (unread, messages) in grouped {
            await persistUnread(unread, for: messages)
        }
    }

    private func persistUnread(
        _ unread: Bool,
        for messages: [MailMessage]
    ) async {
        guard mailStore != nil else { return }
        let grouped = Dictionary(grouping: messages, by: \.accountID)
        for (accountID, accountMessages) in grouped {
            guard let generation = generationByAccountID[accountID] else { continue }
            let serverIDs = accountMessages.map(\.serverID)
            _ = try? await performStore { store in
                try store.setUnread(
                    unread,
                    accountID: accountID,
                    generation: generation,
                    serverIDs: serverIDs
                )
            }
        }
    }

    private func waitForRefresh(accountID: UUID) async {
        if let task = refreshTasks[accountID] {
            await task.value
        }
    }

    private func requestDeletion(for candidates: [MailMessage]) {
        guard !candidates.isEmpty else { return }
        let imap = candidates.filter {
            !$0.isLocalCopy && account(for: $0)?.mailProtocol == .imap
        }
        let localCopies = candidates.filter(\.isLocalCopy)
        let unsupported = candidates.filter {
            !$0.isLocalCopy && account(for: $0)?.mailProtocol != .imap
        }
        guard !imap.isEmpty || !localCopies.isEmpty else {
            if let accountID = unsupported.first?.accountID {
                accountErrors[accountID] = "POP3 邮件不支持同步删除，服务器仍会保留。"
            }
            return
        }
        messageDeletionRequest = MessageDeletionRequest(
            messageIDs: Set(candidates.map(\.id)),
            imapCount: imap.count,
            localCopyCount: localCopies.count,
            unsupportedCount: unsupported.count
        )
    }

    private func deleteMessages(_ candidates: [MailMessage]) async {
        guard !isMutatingMessages, !candidates.isEmpty else { return }

        let imapMessages = candidates.filter {
            !$0.isLocalCopy && account(for: $0)?.mailProtocol == .imap
        }
        let localCopies = candidates.filter(\.isLocalCopy)
        guard !imapMessages.isEmpty || !localCopies.isEmpty else { return }

        isMutatingMessages = true
        defer { isMutatingMessages = false }

        var removedIDs = Set(localCopies.map(\.id))
        let grouped = Dictionary(grouping: imapMessages, by: \.accountID)
        for (accountID, messages) in grouped {
            invalidateRefresh(for: accountID)
            guard accounts.first(where: {
                $0.id == accountID && $0.mailProtocol == .imap
            }) != nil,
            let service = await ensureService(for: accountID) else {
                accountErrors[accountID] = "账户连接不可用，邮件未删除。"
                continue
            }
            do {
                try await service.moveToTrash(serverIDs: messages.map(\.serverID))
                removedIDs.formUnion(messages.map(\.id))
                accountErrors.removeValue(forKey: accountID)
            } catch {
                accountErrors[accountID] = (error as? LocalizedError)?.errorDescription
                    ?? error.localizedDescription
            }
        }

        guard !removedIDs.isEmpty else { return }
        let removedMessages = messages.filter { removedIDs.contains($0.id) }
        removeMessagesLocally(removedIDs)
        await persistDeletedMessages(removedMessages)
    }

    private func removeMessagesLocally(_ messageIDs: Set<String>) {
        let removed = messages.filter { messageIDs.contains($0.id) }
        messages.removeAll { messageIDs.contains($0.id) }
        for message in removed {
            removeBodyMemory(for: message.id)
        }
        selectedMessageIDs.subtract(messageIDs)
        if let selectedMessageID, messageIDs.contains(selectedMessageID) {
            self.selectedMessageID = nil
        }
        if selectedMessageIDs.count == 1, let id = selectedMessageIDs.first {
            selectedMessageID = id
            lastUserSelectedMessageID = nil
        } else if selectedMessageIDs.count > 1 {
            selectedMessageID = nil
            lastUserSelectedMessageID = nil
        } else {
            setAutomaticSelection(filteredMessages.first?.id)
        }
    }

    private func persistDeletedMessages(_ deletedMessages: [MailMessage]) async {
        guard mailStore != nil else { return }
        let grouped = Dictionary(grouping: deletedMessages, by: \.accountID)
        for (accountID, messages) in grouped {
            guard let generation = generationByAccountID[accountID] else { continue }
            let serverIDs = messages.map(\.serverID)
            _ = try? await performStore { store in
                try store.deleteMessages(
                    accountID: accountID,
                    generation: generation,
                    serverIDs: serverIDs
                )
            }
        }
    }

    private func account(for message: MailMessage) -> MailAccount? {
        accounts.first { $0.id == message.accountID }
    }

    private func beginRefresh(accountID: UUID) -> Task<Void, Never> {
        if let task = refreshTasks[accountID] {
            return task
        }
        guard accounts.contains(where: { $0.id == accountID }) else {
            return Task {}
        }

        refreshingAccountIDs.insert(accountID)
        let token = UUID()
        refreshTokens[accountID] = token
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.finishRefresh(accountID: accountID, token: token)
            }

            if let loadMoreTask = self.loadMoreTask {
                await loadMoreTask.value
            }
            guard !Task.isCancelled, self.refreshTokens[accountID] == token else { return }
            guard let service = await self.ensureService(for: accountID) else { return }
            guard !Task.isCancelled, self.refreshTokens[accountID] == token else { return }

            let existing = self.messages.filter { $0.accountID == accountID }
            let generation = self.generationByAccountID[accountID]
            let knownServerIDs = Set(
                (self.knownInventoryByAccountID[accountID] ?? []).map(\.serverID)
            )
            let expectedCacheEpoch = self.cacheEpoch
            do {
                let result = try await service.syncInbox(
                    existing: existing,
                    knownGeneration: generation,
                    knownServerIDs: knownServerIDs,
                    pageSize: 120
                )
                guard !Task.isCancelled, self.refreshTokens[accountID] == token else { return }
                guard let currentAccount = self.accounts.first(
                    where: { $0.id == accountID }
                ) else { return }
                _ = await self.applySyncResult(
                    result,
                    account: currentAccount,
                    preserveSelection: false,
                    expectedCacheEpoch: expectedCacheEpoch
                )
                if currentAccount.mailProtocol == .imap {
                    await self.refreshRemoteFlags(
                        for: currentAccount,
                        serverIDs: existing.map(\.serverID)
                    )
                }
            } catch {
                guard !Task.isCancelled, self.refreshTokens[accountID] == token else { return }
                self.accountErrors[accountID] = (error as? LocalizedError)?.errorDescription
                    ?? error.localizedDescription
            }
        }
        refreshTasks[accountID] = task
        return task
    }

    private func finishRefresh(accountID: UUID, token: UUID) {
        guard refreshTokens[accountID] == token else { return }
        refreshTokens.removeValue(forKey: accountID)
        refreshTasks.removeValue(forKey: accountID)
        refreshingAccountIDs.remove(accountID)
    }

    private func refreshRemoteFlags(
        for account: MailAccount,
        serverIDs: [String]
    ) async {
        guard !serverIDs.isEmpty,
              let service = await ensureService(for: account.id) else {
            return
        }
        do {
            let flags = try await service.refreshFlags(serverIDs: serverIDs)
            guard accounts.contains(where: { $0.id == account.id }) else { return }
            var updated: [MailMessage] = []
            for index in messages.indices where messages[index].accountID == account.id {
                guard let flag = flags[messages[index].serverID] else { continue }
                let message = messages[index].withFlags(
                    isUnread: flag.isUnread,
                    isFlagged: flag.isFlagged,
                    isAnswered: flag.isAnswered
                )
                if message != messages[index] {
                    messages[index] = message
                    updated.append(message)
                }
            }
            if !updated.isEmpty,
               let generation = generationByAccountID[account.id],
               mailStore != nil {
                let updatedMessages = updated
                _ = try? await performStore { store in
                    try store.upsertMessages(
                        updatedMessages,
                        accountID: account.id,
                        generation: generation
                    )
                }
            }
        } catch {
            // Flag refresh is best-effort; the main inbox refresh already succeeded.
        }
    }

    private func invalidateRefresh(for accountID: UUID) {
        refreshTasks[accountID]?.cancel()
        refreshTasks.removeValue(forKey: accountID)
        refreshTokens.removeValue(forKey: accountID)
        refreshingAccountIDs.remove(accountID)
    }

    private func invalidateAllRefreshes() {
        for task in refreshTasks.values {
            task.cancel()
        }
        refreshTasks.removeAll()
        refreshTokens.removeAll()
        refreshingAccountIDs.removeAll()
    }

    private func sortMessages() {
        messages.sort(by: Self.messageOrder)
    }

    private func discardMessages(for accountID: UUID) {
        let ids = Set(messages.filter { $0.accountID == accountID }.map(\.id))
        messages.removeAll { $0.accountID == accountID }
        for id in ids {
            removeBodyMemory(for: id)
        }
        accountErrors.removeValue(forKey: accountID)
        selectedMessageIDs.subtract(ids)
        if let selectedMessageID, ids.contains(selectedMessageID) {
            self.selectedMessageID = nil
        }
        selectFirstVisibleMessage()
    }

    private func clearAccountMessages(_ accountID: UUID) {
        let ids = Set(messages.filter { $0.accountID == accountID }.map(\.id))
        messages.removeAll { $0.accountID == accountID }
        invalidateBodyLoads(for: accountID)
        for id in ids {
            removeBodyMemory(for: id)
        }
        selectedMessageIDs.subtract(ids)
        if let selectedMessageID, ids.contains(selectedMessageID) {
            self.selectedMessageID = nil
        }
        accountErrors.removeValue(forKey: accountID)
    }

    private func applySyncResult(
        _ result: MailSyncResult,
        account: MailAccount,
        preserveSelection: Bool,
        expectedCacheEpoch: UInt64
    ) async -> Bool {
        guard cacheEpoch == expectedCacheEpoch,
              accounts.contains(where: { $0.id == account.id }) else {
            return false
        }

        let previousGeneration = generationByAccountID[account.id]
        let generationChanged = previousGeneration != nil
            && previousGeneration != result.generation
        if generationChanged {
            clearAccountMessages(account.id)
        }

        let appliedAt = Date()
        let persisted = await persistSyncResult(
            result,
            account: account,
            appliedAt: appliedAt
        )
        guard cacheEpoch == expectedCacheEpoch,
              accounts.contains(where: { $0.id == account.id }) else {
            return false
        }

        var retained = persisted.retainedLocalCopyServerIDs
        if account.mailProtocol == .pop3 {
            for serverID in result.removedServerIDs
            where hasLoadedBody(accountID: account.id, serverID: serverID) {
                retained.insert(serverID)
            }
        }
        mergeSyncResult(
            result,
            account: account,
            retainedLocalCopyServerIDs: retained,
            generationChanged: generationChanged,
            preserveSelection: preserveSelection,
            appliedAt: appliedAt
        )
        await refreshCacheStats()
        return true
    }

    private func persistSyncResult(
        _ result: MailSyncResult,
        account: MailAccount,
        appliedAt: Date
    ) async -> SyncPersistenceOutcome {
        guard mailStore != nil else {
            return SyncPersistenceOutcome(retainedLocalCopyServerIDs: [])
        }
        do {
            return try await performStore { store in
                try store.upsertMessages(
                    result.fetched,
                    accountID: account.id,
                    generation: result.generation
                )

                var retained = Set<String>()
                for serverID in result.removedServerIDs {
                    if account.mailProtocol == .pop3,
                       try store.hasBody(
                           accountID: account.id,
                           generation: result.generation,
                           serverID: serverID
                       ) {
                        if try store.setLocalCopy(
                            true,
                            accountID: account.id,
                            generation: result.generation,
                            serverID: serverID
                        ) {
                            retained.insert(serverID)
                        } else {
                            try store.deleteMessage(
                                accountID: account.id,
                                generation: result.generation,
                                serverID: serverID
                            )
                        }
                    } else {
                        try store.deleteMessage(
                            accountID: account.id,
                            generation: result.generation,
                            serverID: serverID
                        )
                    }
                }

                try store.updateMailboxState(
                    accountID: account.id,
                    generation: result.generation,
                    hasMore: result.hasMore,
                    lastSync: appliedAt,
                    inventory: result.inventory.entries
                )
                return SyncPersistenceOutcome(
                    retainedLocalCopyServerIDs: retained
                )
            }
        } catch {
            return SyncPersistenceOutcome(retainedLocalCopyServerIDs: [])
        }
    }

    private func mergeSyncResult(
        _ result: MailSyncResult,
        account: MailAccount,
        retainedLocalCopyServerIDs: Set<String>,
        generationChanged: Bool,
        preserveSelection: Bool,
        appliedAt: Date
    ) {
        var deletedIDs = Set<String>()
        for serverID in result.removedServerIDs {
            guard let index = messages.firstIndex(where: {
                $0.accountID == account.id && $0.serverID == serverID
            }) else {
                continue
            }
            if retainedLocalCopyServerIDs.contains(serverID) {
                messages[index] = messages[index].asLocalCopy()
            } else {
                deletedIDs.insert(messages[index].id)
            }
        }
        messages.removeAll { deletedIDs.contains($0.id) }
        for id in deletedIDs {
            removeBodyMemory(for: id)
        }
        selectedMessageIDs.subtract(deletedIDs)
        if let selectedMessageID, deletedIDs.contains(selectedMessageID) {
            self.selectedMessageID = nil
        }

        for message in result.fetched {
            if let index = messages.firstIndex(where: {
                $0.accountID == account.id && $0.serverID == message.serverID
            }) {
                messages[index] = message
            } else {
                messages.append(message)
            }
        }
        sortMessages()

        generationByAccountID[account.id] = result.generation
        knownInventoryByAccountID[account.id] = result.inventory.entries
        hasMoreByAccount[account.id] = result.hasMore
        lastSyncByAccount[account.id] = appliedAt
        lastRefresh = lastSyncByAccount.values.max()
        loadMoreFailures.removeValue(forKey: account.id)
        accountErrors.removeValue(forKey: account.id)

        if !preserveSelection,
           let selectedMessageID,
           !messages.contains(where: { $0.id == selectedMessageID }) {
            self.selectedMessageID = nil
            selectFirstVisibleMessage()
        }
        if generationChanged, !preserveSelection {
            selectFirstVisibleMessage()
        }
    }

    private func hasLoadedBody(accountID: UUID, serverID: String) -> Bool {
        guard let message = messages.first(where: {
            $0.accountID == accountID && $0.serverID == serverID
        }) else {
            return false
        }
        if case .loaded = bodyStates[message.id] {
            return true
        }
        return false
    }

    private func removeBodyMemory(for id: String) {
        bodyTasks[id]?.cancel()
        bodyTasks.removeValue(forKey: id)
        bodyTokens.removeValue(forKey: id)
        bodyTaskAccountIDs.removeValue(forKey: id)
        bodyStates.removeValue(forKey: id)
        bodyOrder.removeAll { $0 == id }
        remoteContentMessageIDs.remove(id)
    }

    private func performLoadMore(accountID: UUID?, token: UUID) async {
        let initialTargets: [UUID]
        if let accountID {
            guard accounts.contains(where: { $0.id == accountID }) else {
                loadMoreFailures[accountID] = "账户不存在"
                return
            }
            initialTargets = [accountID]
        } else if let selectedAccountID {
            initialTargets = [selectedAccountID]
        } else {
            initialTargets = accounts.map(\.id)
        }

        for accountID in initialTargets {
            guard loadMoreToken == token else { return }
            guard accounts.contains(where: { $0.id == accountID }) else {
                continue
            }
            guard (hasMoreByAccount[accountID] ?? true)
                && !refreshingAccountIDs.contains(accountID) else {
                continue
            }
            guard let account = accounts.first(where: { $0.id == accountID }) else {
                continue
            }
            guard let service = await ensureService(for: accountID) else {
                loadMoreFailures[accountID] = accountErrors[accountID]
                    ?? "账户连接不可用，请刷新后重试。"
                continue
            }
            guard loadMoreToken == token else { return }

            let existing = messages.filter { $0.accountID == account.id }
            let generation = generationByAccountID[accountID]
            let knownServerIDs = Set(
                (knownInventoryByAccountID[accountID] ?? []).map(\.serverID)
            )
            let expectedCacheEpoch = cacheEpoch
            do {
                let result = try await service.loadMoreInbox(
                    existing: existing,
                    knownGeneration: generation,
                    knownServerIDs: knownServerIDs,
                    pageSize: 50
                )
                guard loadMoreToken == token,
                      let currentAccount = accounts.first(
                          where: { $0.id == accountID }
                      ) else {
                    return
                }
                let applied = await applySyncResult(
                    result,
                    account: currentAccount,
                    preserveSelection: true,
                    expectedCacheEpoch: expectedCacheEpoch
                )
                if !applied {
                    return
                }
            } catch {
                guard loadMoreToken == token else { return }
                loadMoreFailures[accountID] = (error as? LocalizedError)?.errorDescription
                    ?? error.localizedDescription
            }
        }
    }

    private func ensureService(for accountID: UUID) async -> (any MailServicing)? {
        if let service = services[accountID] {
            return service
        }
        guard let account = accounts.first(where: { $0.id == accountID }) else {
            return nil
        }
        guard !Task.isCancelled,
              let current = accounts.first(where: { $0.id == accountID }),
              current.hasSameConnection(as: account) else {
            return nil
        }
        let created = serviceFactory(account, credentialProvider)
        services[accountID] = created
        return created
    }

    private func readPassword(for accountID: UUID) async -> String? {
        await Task.detached(priority: .userInitiated) {
            KeychainStore.password(for: accountID)
        }.value
    }

    private func savePassword(_ password: String, for accountID: UUID) async throws {
        do {
            try await Task.detached(priority: .userInitiated) {
                try KeychainStore.save(password: password, for: accountID)
            }.value
        } catch {
            throw MailError.invalidInput(
                (error as? LocalizedError)?.errorDescription ?? "无法保存密码到钥匙串"
            )
        }
    }

    private func deletePassword(for accountID: UUID) async {
        await Task.detached(priority: .userInitiated) {
            KeychainStore.deletePassword(for: accountID)
        }.value
    }

    private func rollbackCredentialWrite(
        accountID: UUID,
        wrotePassword: Bool,
        previousPassword: String?,
        wroteOAuthToken: Bool,
        previousOAuthToken: StoredMicrosoftOAuthToken?
    ) async {
        if wrotePassword {
            if let previousPassword {
                try? await savePassword(previousPassword, for: accountID)
            } else {
                await deletePassword(for: accountID)
            }
        }
        if wroteOAuthToken, let oauthService {
            try? await oauthService.restoreStoredToken(
                previousOAuthToken,
                for: accountID
            )
        }
    }

    private func invalidateLoadMore() {
        loadMoreTask?.cancel()
        loadMoreTask = nil
        loadMoreToken = nil
        isLoadingMore = false
        loadMoreFailures.removeAll()
    }

    private func invalidateBodyLoads(for accountID: UUID) {
        bodyEpochs[accountID, default: 0] &+= 1
        let ids = bodyTaskAccountIDs.compactMap { id, owner in
            owner == accountID ? id : nil
        }
        for id in ids {
            bodyTasks[id]?.cancel()
            bodyTasks.removeValue(forKey: id)
            bodyTokens.removeValue(forKey: id)
            bodyTaskAccountIDs.removeValue(forKey: id)
        }
    }

    private func invalidateAllBodyLoads() {
        for task in bodyTasks.values {
            task.cancel()
        }
        bodyTasks.removeAll()
        bodyTokens.removeAll()
        bodyTaskAccountIDs.removeAll()
        for accountID in accounts.map(\.id) {
            bodyEpochs[accountID, default: 0] &+= 1
        }
    }

    private func performBodyLoad(
        for message: MailMessage,
        token: UUID,
        generation: String?,
        bodyEpoch: UInt64,
        cacheEpoch: UInt64
    ) async {
        var raw: Data?
        var loadedFromStore = false

        if mailStore != nil, let generation {
            let hasBody = (try? await performStore { store in
                try store.hasBody(
                    accountID: message.accountID,
                    generation: generation,
                    serverID: message.serverID
                )
            }) ?? false
            if hasBody {
                raw = try? await performStore { store in
                    try store.body(
                        accountID: message.accountID,
                        generation: generation,
                        serverID: message.serverID
                    )
                }
                loadedFromStore = raw != nil
            }
        }

        if raw == nil {
            guard let service = await ensureService(for: message.accountID) else {
                if isBodyLoadCurrent(
                    message,
                    token: token,
                    generation: generation,
                    bodyEpoch: bodyEpoch,
                    cacheEpoch: cacheEpoch
                ) {
                    bodyStates[message.id] = .failed(
                        accountErrors[message.accountID]
                            ?? "账户连接不可用，请刷新后重试。"
                    )
                }
                return
            }
            do {
                raw = try await service.loadRawBody(for: message)
            } catch {
                if isBodyLoadCurrent(
                    message,
                    token: token,
                    generation: generation,
                    bodyEpoch: bodyEpoch,
                    cacheEpoch: cacheEpoch
                ) {
                    bodyStates[message.id] = .failed(
                        (error as? LocalizedError)?.errorDescription
                            ?? error.localizedDescription
                    )
                }
                return
            }
        }

        guard let raw,
              isBodyLoadCurrent(
                  message,
                  token: token,
                  generation: generation,
                  bodyEpoch: bodyEpoch,
                  cacheEpoch: cacheEpoch
              ) else {
            return
        }

        var saved = false
        if !loadedFromStore, let generation {
            do {
                let saveResult = try await performStore { store in
                    try store.saveBody(
                        raw,
                        accountID: message.accountID,
                        generation: generation,
                        serverID: message.serverID
                    )
                }
                guard isBodyLoadCurrent(
                    message,
                    token: token,
                    generation: generation,
                    bodyEpoch: bodyEpoch,
                    cacheEpoch: cacheEpoch
                ) else {
                    return
                }
                applyBodySaveResult(saveResult)
                saved = true
            } catch {
                // 落库失败不阻断本次阅读。
            }
        }

        let body = await Task.detached(priority: .userInitiated) {
            MIMEParser.parseMessage(raw)
        }.value
        guard isBodyLoadCurrent(
            message,
            token: token,
            generation: generation,
            bodyEpoch: bodyEpoch,
            cacheEpoch: cacheEpoch
        ) else {
            return
        }
        bodyStates[message.id] = .loaded(body)
        cacheBodyID(message.id)
        markViewedMessageReadIfNeeded(message.id)
        if saved {
            await refreshCacheStats()
        }
    }

    private func isBodyLoadCurrent(
        _ message: MailMessage,
        token: UUID,
        generation: String?,
        bodyEpoch: UInt64,
        cacheEpoch: UInt64
    ) -> Bool {
        !Task.isCancelled
            && bodyTokens[message.id] == token
            && bodyEpochs[message.accountID, default: 0] == bodyEpoch
            && self.cacheEpoch == cacheEpoch
            && generationByAccountID[message.accountID] == generation
            && accounts.contains(where: { $0.id == message.accountID })
            && messages.contains(where: { $0.id == message.id })
            && bodyStates[message.id] != nil
    }

    private func applyBodySaveResult(_ result: BodySaveResult) {
        var selectionRemoved = false
        for eviction in result.evictions {
            guard let index = messages.firstIndex(where: {
                $0.accountID == eviction.accountID
                    && $0.serverID == eviction.serverID
            }) else {
                continue
            }
            let id = messages[index].id
            if eviction.deletedLocalCopyMessage {
                messages.remove(at: index)
                removeBodyMemory(for: id)
                selectedMessageIDs.remove(id)
                if selectedMessageID == id {
                    selectionRemoved = true
                }
            } else {
                bodyStates.removeValue(forKey: id)
                bodyOrder.removeAll { $0 == id }
            }
        }
        if selectionRemoved {
            selectedMessageID = nil
            selectFirstVisibleMessage()
        }
    }

    private func deleteStoreData(for accountID: UUID) {
        guard mailStore != nil else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            try? await self.performStore { store in
                try store.deleteAccountData(accountID: accountID)
            }
            await self.refreshCacheStats()
        }
    }

    private func restartAutoRefresh() {
        autoRefreshTask?.cancel()
        autoRefreshTask = nil
        guard autoRefreshInterval.rawValue > 0, !accounts.isEmpty else { return }

        autoRefreshTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let seconds = self.autoRefreshInterval.rawValue
                guard seconds > 0 else { return }
                try? await Task.sleep(nanoseconds: UInt64(seconds) * 1_000_000_000)
                guard !Task.isCancelled else { return }
                await self.refreshIfOverdue()
            }
        }
    }

    private func refreshIfOverdue() async {
        let seconds = autoRefreshInterval.rawValue
        guard seconds > 0 else { return }
        if let lastRefresh,
           Date().timeIntervalSince(lastRefresh) < TimeInterval(seconds) {
            return
        }
        await refresh()
    }

    private func installRefreshTriggers() {
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                await self?.refreshIfOverdue()
            }
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                await self?.refreshIfOverdue()
            }
        }
    }
}

private extension MailMessage {
    func withUnread(_ isUnread: Bool) -> MailMessage {
        MailMessage(
            accountID: accountID,
            accountEmail: accountEmail,
            serverID: serverID,
            mailbox: mailbox,
            subject: subject,
            sender: sender,
            recipients: recipients,
            date: date,
            size: size,
            isUnread: isUnread,
            isFlagged: isFlagged,
            isAnswered: isAnswered,
            serverOrdinal: serverOrdinal,
            isLocalCopy: isLocalCopy
        )
    }

    func asLocalCopy() -> MailMessage {
        MailMessage(
            accountID: accountID,
            accountEmail: accountEmail,
            serverID: serverID,
            mailbox: mailbox,
            subject: subject,
            sender: sender,
            recipients: recipients,
            date: date,
            size: size,
            isUnread: false,
            isFlagged: isFlagged,
            isAnswered: isAnswered,
            serverOrdinal: serverOrdinal,
            isLocalCopy: true
        )
    }

    func withFlags(
        isUnread: Bool,
        isFlagged: Bool,
        isAnswered: Bool
    ) -> MailMessage {
        MailMessage(
            accountID: accountID,
            accountEmail: accountEmail,
            serverID: serverID,
            mailbox: mailbox,
            subject: subject,
            sender: sender,
            recipients: recipients,
            date: date,
            size: size,
            isUnread: isUnread,
            isFlagged: isFlagged,
            isAnswered: isAnswered,
            serverOrdinal: serverOrdinal,
            isLocalCopy: isLocalCopy
        )
    }
}

#if DEBUG
private enum DemoData {
    struct Demo {
        let accounts: [MailAccount]
        let messages: [MailMessage]
    }

    static let personalID = UUID(uuidString: "C0F2E7D4-3C1E-4C68-8E3C-1A7C59D10921")!
    static let workID = UUID(uuidString: "5B0E3ED8-C68D-4EE8-B56A-19C906E3C22A")!

    static func make() -> Demo {
        let personal = MailAccount(
            id: personalID,
            displayName: "个人邮箱",
            email: "michael@example.com",
            host: "imap.example.com"
        )
        let work = MailAccount(
            id: workID,
            displayName: "工作室",
            email: "hello@studio.example",
            host: "imap.example.com"
        )
        let now = Date()
        let messages: [MailMessage] = [
            MailMessage(
                accountID: workID,
                accountEmail: work.email,
                serverID: "9031",
                mailbox: "INBOX",
                subject: "周四的版面终稿，麻烦看一眼",
                sender: MailAddress(name: "沈一", address: "yi.shen@studio.example"),
                recipients: [MailAddress(name: "Michael", address: work.email)],
                date: now.addingTimeInterval(-18 * 60),
                size: 128_400,
                isUnread: true,
                isFlagged: true,
                isAnswered: false
            ),
            MailMessage(
                accountID: personalID,
                accountEmail: personal.email,
                serverID: "8822",
                mailbox: "INBOX",
                subject: "关于下周的访谈提纲",
                sender: MailAddress(name: "陈默", address: "mo.chen@example.com"),
                recipients: [MailAddress(name: "Michael", address: personal.email)],
                date: now.addingTimeInterval(-2.5 * 3600),
                size: 43_200,
                isUnread: true,
                isFlagged: false,
                isAnswered: false
            ),
            MailMessage(
                accountID: workID,
                accountEmail: work.email,
                serverID: "9026",
                mailbox: "INBOX",
                subject: "Re: 秋季小册子的纸张样张",
                sender: MailAddress(name: "林惠", address: "hui.lin@example.com"),
                recipients: [MailAddress(name: "Michael", address: work.email)],
                date: now.addingTimeInterval(-5.1 * 3600),
                size: 392_100,
                isUnread: false,
                isFlagged: false,
                isAnswered: true
            ),
            MailMessage(
                accountID: personalID,
                accountEmail: personal.email,
                serverID: "8814",
                mailbox: "INBOX",
                subject: "你的阅读清单 · 十一月第 4 周",
                sender: MailAddress(name: "Readwise", address: "hello@readwise.io"),
                recipients: [MailAddress(name: "Michael", address: personal.email)],
                date: now.addingTimeInterval(-23.5 * 3600),
                size: 96_800,
                isUnread: false,
                isFlagged: false,
                isAnswered: false
            ),
            MailMessage(
                accountID: workID,
                accountEmail: work.email,
                serverID: "9018",
                mailbox: "INBOX",
                subject: "周五的会议室改到 3F · 松间",
                sender: MailAddress(name: "方竹", address: "zhu.fang@studio.example"),
                recipients: [MailAddress(name: "Michael", address: work.email)],
                date: now.addingTimeInterval(-29 * 3600),
                size: 18_900,
                isUnread: false,
                isFlagged: false,
                isAnswered: false
            ),
            MailMessage(
                accountID: personalID,
                accountEmail: personal.email,
                serverID: "8799",
                mailbox: "INBOX",
                subject: "照片到了，挑了几张",
                sender: MailAddress(name: "周野", address: "ye.zhou@example.com"),
                recipients: [MailAddress(name: "Michael", address: personal.email)],
                date: now.addingTimeInterval(-2.2 * 86_400),
                size: 6_820_000,
                isUnread: false,
                isFlagged: false,
                isAnswered: false
            ),
            MailMessage(
                accountID: workID,
                accountEmail: work.email,
                serverID: "9007",
                mailbox: "INBOX",
                subject: "Invoice #1048 · November",
                sender: MailAddress(name: "North Press", address: "billing@northpress.example"),
                recipients: [MailAddress(name: "Michael", address: work.email)],
                date: now.addingTimeInterval(-3.3 * 86_400),
                size: 87_600,
                isUnread: false,
                isFlagged: false,
                isAnswered: false
            ),
            MailMessage(
                accountID: personalID,
                accountEmail: personal.email,
                serverID: "8788",
                mailbox: "INBOX",
                subject: "Gaslight, Gatekeep, Girlboss: my latest obsession",
                sender: MailAddress(name: "Substack", address: "no-reply@substack.com"),
                recipients: [MailAddress(name: "Michael", address: personal.email)],
                date: now.addingTimeInterval(-4.1 * 86_400),
                size: 41_300,
                isUnread: false,
                isFlagged: false,
                isAnswered: false
            ),
            MailMessage(
                accountID: workID,
                accountEmail: work.email,
                serverID: "8998",
                mailbox: "INBOX",
                subject: "设计部的年度归档说明",
                sender: MailAddress(name: "顾言", address: "yan.gu@studio.example"),
                recipients: [MailAddress(name: "Michael", address: work.email)],
                date: now.addingTimeInterval(-5.8 * 86_400),
                size: 44_600,
                isUnread: false,
                isFlagged: false,
                isAnswered: false
            )
        ]
        return Demo(accounts: [personal, work], messages: messages)
    }

    static func body(for message: MailMessage) -> ParsedMessageBody {
        if message.serverID == "9031" {
            let html = """
            <div style="font-family:-apple-system,BlinkMacSystemFont,'PingFang SC',sans-serif;color:#2d2b26;font-size:15px;line-height:1.85;">
              <p>哥，</p>
              <p>周四的版面终稿放在这里。整体比上一版轻了一些，留白也够，标题区我保留了那处小小的手写标记。</p>
              <div style="margin:28px 0;padding:22px 24px;background:#eef0e8;border-radius:4px;">
                <p style="margin:0;font-family:Georgia,'Songti SC',serif;font-size:19px;line-height:1.7;color:#31584d;">
                  “我们不是要填满页面，<br>而是让每一封信都有呼吸。”
                </p>
              </div>
              <p>你重点看下第二屏的段落节奏。如果没有问题，我下午就交给印厂。</p>
              <p>另外，封面那组灰绿色我压暗了半个色阶，在纸上应该会更稳。</p>
              <p style="margin-top:32px;margin-bottom:0;">沈一</p>
              <p style="margin:2px 0 0;color:#7d796f;font-size:12px;letter-spacing:.08em;">STUDIO / EDITORIAL</p>
            </div>
            """
            var attachments = [
                MailAttachment(
                    id: "demo-attachment-1",
                    filename: "版面终稿.pdf",
                    contentType: "application/pdf",
                    data: Data("%PDF-1.4\nDemo attachment\n".utf8)
                )
            ]
            if ProcessInfo.processInfo.environment["QINGMAIL_SNAPSHOT_MANY_ATTACHMENTS"] == "1" {
                attachments.append(contentsOf: [
                    MailAttachment(
                        id: "demo-attachment-2",
                        filename: "封面色彩校正表.xlsx",
                        contentType: "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
                        data: Data(repeating: 0x41, count: 18_420)
                    ),
                    MailAttachment(
                        id: "demo-attachment-3",
                        filename: "印刷样张_正反面.png",
                        contentType: "image/png",
                        data: Data(repeating: 0x42, count: 245_760)
                    ),
                    MailAttachment(
                        id: "demo-attachment-4",
                        filename: "装帧工艺说明.txt",
                        contentType: "text/plain",
                        data: Data(repeating: 0x43, count: 3_120)
                    )
                ])
            }
            return ParsedMessageBody(
                html: html,
                plain: nil,
                attachments: attachments,
                hasRemoteImages: false
            )
        }

        let html = """
        <div style="font-family:-apple-system,BlinkMacSystemFont,'PingFang SC',sans-serif;color:#2d2b26;font-size:15px;line-height:1.8;">
          <p>你好，</p>
          <p>这是一封用于界面检查的示例邮件。轻邮只负责读取收件箱，不会发送、删除或修改服务器上的邮件。</p>
          <p>正文支持 HTML、纯文本、内嵌图片和中文编码。远程图片默认被阻止，密码保存在系统钥匙串中。</p>
          <p>此致<br>轻邮</p>
        </div>
        """
        return ParsedMessageBody(html: html, plain: nil, attachments: [], hasRemoteImages: false)
    }
}
#endif
