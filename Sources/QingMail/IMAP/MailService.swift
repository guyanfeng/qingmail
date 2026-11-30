import Foundation

actor MailService: MailServicing {
    let account: MailAccount
    private let credentialProvider: any MailCredentialProviding
    private let sessionFactory: (@Sendable (MailCredential) -> any MailSession)?
    private var client: (any MailSession)?
    private var connectingClient: Task<any MailSession, Error>?

    init(
        account: MailAccount,
        password: String,
        sessionFactory: (@Sendable () -> any MailSession)? = nil
    ) {
        self.account = account
        self.credentialProvider = FixedMailCredentialProvider(.password(password))
        if let sessionFactory {
            self.sessionFactory = { _ in sessionFactory() }
        } else {
            self.sessionFactory = nil
        }
    }

    init(
        account: MailAccount,
        credentialProvider: any MailCredentialProviding,
        sessionFactory: (@Sendable (MailCredential) -> any MailSession)? = nil
    ) {
        self.account = account
        self.credentialProvider = credentialProvider
        self.sessionFactory = sessionFactory
    }

    func loadInbox(limit: Int = 120) async throws -> [MailMessage] {
        try await withRecovery { forceRefresh in
            try await self.loadInboxOnce(limit: limit, forceRefresh: forceRefresh)
        }
    }

    func loadRawBody(for message: MailMessage) async throws -> Data {
        try await withRecovery { forceRefresh in
            try await self.loadRawBodyOnce(
                for: message,
                forceRefresh: forceRefresh
            )
        }
    }

    func loadBody(for message: MailMessage) async throws -> ParsedMessageBody {
        MIMEParser.parseMessage(try await loadRawBody(for: message))
    }

    func setUnread(_ isUnread: Bool, serverIDs: [String]) async throws {
        guard account.mailProtocol == .imap else {
            throw MailError.unsupportedOperation("POP3 不支持修改已读状态")
        }
        guard !serverIDs.isEmpty else { return }
        try await withRecovery { forceRefresh in
            let client = try await self.activeClient(forceRefresh: forceRefresh)
            try await client.setUnread(isUnread, serverIDs: serverIDs)
        }
    }

    func moveToTrash(serverIDs: [String]) async throws {
        guard account.mailProtocol == .imap else {
            throw MailError.unsupportedOperation(
                "POP3 邮件只能从本机删除，不能移至服务器废纸篓"
            )
        }
        guard !serverIDs.isEmpty else { return }
        let client = try await activeClient()
        try await client.moveToTrash(serverIDs: serverIDs)
    }

    func refreshFlags(serverIDs: [String]) async throws -> [String: MailFlags] {
        guard account.mailProtocol == .imap else {
            throw MailError.unsupportedOperation("POP3 不支持读取邮件状态")
        }
        guard !serverIDs.isEmpty else { return [:] }
        return try await withRecovery { forceRefresh in
            let client = try await self.activeClient(forceRefresh: forceRefresh)
            return try await client.refreshFlags(serverIDs: serverIDs)
        }
    }

    func syncInbox(
        existing: [MailMessage],
        knownGeneration: String? = nil,
        knownServerIDs: Set<String> = [],
        pageSize: Int = 120
    ) async throws -> MailSyncResult {
        try await syncInboxWithRecovery(
            existing: existing,
            knownGeneration: knownGeneration,
            knownServerIDs: knownServerIDs,
            pageSize: pageSize,
            mode: .refresh
        )
    }

    func loadMoreInbox(
        existing: [MailMessage],
        knownGeneration: String? = nil,
        knownServerIDs: Set<String> = [],
        pageSize: Int = 120
    ) async throws -> MailSyncResult {
        try await syncInboxWithRecovery(
            existing: existing,
            knownGeneration: knownGeneration,
            knownServerIDs: knownServerIDs,
            pageSize: pageSize,
            mode: .loadMore
        )
    }

    func verifyConnection() async throws {
        do {
            _ = try await withRecovery { forceRefresh in
                try await self.loadInboxOnce(limit: 1, forceRefresh: forceRefresh)
            }
            await close()
        } catch {
            await close()
            throw error
        }
    }

    func close() async {
        let connecting = connectingClient
        connectingClient = nil
        connecting?.cancel()
        await client?.logout()
        client = nil
    }

    private func syncInboxWithRecovery(
        existing: [MailMessage],
        knownGeneration: String?,
        knownServerIDs: Set<String>,
        pageSize: Int,
        mode: SyncMode
    ) async throws -> MailSyncResult {
        try await withRecovery { forceRefresh in
            try await self.syncInboxOnce(
                existing: existing,
                knownGeneration: knownGeneration,
                knownServerIDs: knownServerIDs,
                pageSize: pageSize,
                mode: mode,
                forceRefresh: forceRefresh
            )
        }
    }

    private func syncInboxOnce(
        existing: [MailMessage],
        knownGeneration: String?,
        knownServerIDs: Set<String>,
        pageSize: Int,
        mode: SyncMode,
        forceRefresh: Bool
    ) async throws -> MailSyncResult {
        let client = try await activeClient(forceRefresh: forceRefresh)
        let inventory = try await client.fetchInventory()
        let generation = MailGeneration.make(
            account: account,
            uidValidity: inventory.uidValidity
        )
        let generationChanged = account.mailProtocol == .imap
            && knownGeneration != nil
            && knownGeneration != generation
        let plan = SyncPlanner.plan(
            serverEntries: inventory.entries,
            localEntries: (generationChanged ? [] : existing).filter {
                $0.accountID == account.id && !$0.isLocalCopy
            }.map {
                MailInventoryEntry(serverID: $0.serverID, ordinal: $0.serverOrdinal)
            },
            knownServerIDs: generationChanged ? [] : knownServerIDs,
            pageSize: pageSize,
            mode: mode
        )
        let fetched = try await client.fetchHeaders(serverIDs: plan.fetchServerIDs)
        let ordinals = Dictionary(
            inventory.entries.map { ($0.serverID, $0.ordinal) },
            uniquingKeysWith: { first, second in max(first, second) }
        )
        let messages = fetched
            .map { makeMessage(from: $0, serverOrdinal: ordinals[$0.serverID] ?? 0) }
            .sorted(by: messageOrder)
        return MailSyncResult(
            fetched: messages,
            removedServerIDs: plan.removedServerIDs,
            hasMore: plan.hasMore,
            inventory: inventory,
            generation: generation
        )
    }

    private func loadInboxOnce(
        limit: Int,
        forceRefresh: Bool
    ) async throws -> [MailMessage] {
        let client = try await activeClient(forceRefresh: forceRefresh)
        let fetchedMessages = try await client.fetchInbox(limit: limit)
        return fetchedMessages
            .map { makeMessage(from: $0, serverOrdinal: 0) }
            .sorted(by: messageOrder)
    }

    private func makeMessage(from fetched: FetchedMail, serverOrdinal: Int) -> MailMessage {
        let fields = HeaderDecoder.fields(from: fetched.headerData)
        let sender = HeaderDecoder.parseSingleAddress(fields["from"] ?? "")
            ?? MailAddress(name: nil, address: "")
        let recipients = HeaderDecoder.parseAddressList(
            [fields["to"], fields["cc"]].compactMap { $0 }.joined(separator: ", ")
        )
        let headerDate = fields["date"].flatMap(HeaderDecoder.parseDate)
        let subject = fields["subject"].map(HeaderDecoder.decode) ?? ""
        return MailMessage(
            accountID: account.id,
            accountEmail: account.email,
            serverID: fetched.serverID,
            mailbox: "INBOX",
            subject: subject.isEmpty ? "（无主题）" : subject,
            sender: sender,
            recipients: recipients,
            date: headerDate ?? fetched.internalDate ?? .distantPast,
            size: fetched.size,
            isUnread: account.mailProtocol == .imap && !fetched.flags.contains(#"\Seen"#),
            isFlagged: account.mailProtocol == .imap && fetched.flags.contains(#"\Flagged"#),
            isAnswered: account.mailProtocol == .imap && fetched.flags.contains(#"\Answered"#),
            serverOrdinal: serverOrdinal
        )
    }

    private func messageOrder(_ lhs: MailMessage, _ rhs: MailMessage) -> Bool {
        if lhs.date == rhs.date {
            return lhs.serverID > rhs.serverID
        }
        return lhs.date > rhs.date
    }

    private func loadRawBodyOnce(
        for message: MailMessage,
        forceRefresh: Bool
    ) async throws -> Data {
        if message.size > 30 * 1024 * 1024 {
            throw MailError.messageUnavailable("这封邮件超过 30 MB，暂不加载")
        }
        let client = try await activeClient(forceRefresh: forceRefresh)
        return try await client.fetchMessage(serverID: message.serverID)
    }

    private func activeClient(forceRefresh: Bool = false) async throws -> any MailSession {
        if let client {
            return client
        }
        if let connectingClient {
            return try await connectingClient.value
        }

        let task = Task {
            let newClient = try await makeClient(forceRefresh: forceRefresh)
            do {
                try await newClient.connectAndLogin()
                try Task.checkCancellation()
                return newClient
            } catch {
                await newClient.logout()
                throw error
            }
        }
        connectingClient = task
        do {
            let newClient = try await task.value
            client = newClient
            connectingClient = nil
            return newClient
        } catch {
            connectingClient = nil
            throw error
        }
    }

    private func makeClient(forceRefresh: Bool) async throws -> any MailSession {
        guard account.hasValidOAuthEndpoint else {
            throw MailError.invalidInput(
                "Microsoft 登录账户只能连接 outlook.office365.com:\(account.mailProtocol.defaultPort)（\(account.mailProtocol.displayName)）。请重新添加账户。"
            )
        }
        let credential = try await credentialProvider.credential(
            for: account,
            forceRefresh: forceRefresh
        )
        if let sessionFactory {
            return sessionFactory(credential)
        }
        switch account.mailProtocol {
        case .imap:
            return IMAPClient(
                host: account.host,
                port: account.port,
                username: account.email,
                credential: credential
            )
        case .pop3:
            return POP3Client(
                host: account.host,
                port: account.port,
                username: account.email,
                credential: credential
            )
        }
    }

    private func withRecovery<T: Sendable>(
        _ operation: @escaping @Sendable (Bool) async throws -> T
    ) async throws -> T {
        var forceRefresh = false
        var didRetryConnection = false
        var didRefreshOAuth = false

        while true {
            do {
                return try await operation(forceRefresh)
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as MicrosoftOAuthError {
                throw normalizedOAuthError(error)
            } catch let error as MailError {
                switch error {
                case .authentication:
                    await discardClient()
                    guard account.authentication == .microsoftOAuth2 else {
                        throw MailError.authentication("邮箱地址、密码或授权码不正确")
                    }
                    guard !didRefreshOAuth else {
                        throw oauthAuthenticationError
                    }
                    didRefreshOAuth = true
                    forceRefresh = true
                case .connection, .timedOut:
                    await discardClient()
                    guard !didRetryConnection, !didRefreshOAuth else {
                        throw error
                    }
                    didRetryConnection = true
                default:
                    throw error
                }
            } catch {
                await discardClient()
                guard !didRetryConnection, !didRefreshOAuth else {
                    throw error
                }
                didRetryConnection = true
            }
        }
    }

    private var oauthAuthenticationError: MailError {
        MailError.authentication("Microsoft 登录已失效，请在设置中重新授权")
    }

    private func normalizedOAuthError(_ error: MicrosoftOAuthError) -> MailError {
        switch error {
        case .missingClientID:
            return .invalidInput(
                error.errorDescription
                    ?? "未配置 Microsoft 客户端 ID。"
            )
        case .cancelled:
            return .authentication("已取消 Microsoft 登录。")
        case .unableToStartAuthorization, .invalidAuthorizationResponse, .tokenExchangeFailed:
            return .authentication("Microsoft 登录失败，请重试。")
        case .authorizationFailed:
            return .authentication(
                error.errorDescription ?? "Microsoft 登录未能完成，请重试。"
            )
        case .reauthorizationRequired:
            return oauthAuthenticationError
        }
    }

    private func discardClient() async {
        await client?.logout()
        client = nil
    }
}
