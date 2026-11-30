import Foundation
import Network
import Security

actor POP3Client: MailSession {
    private let host: String
    private let port: UInt16
    private let username: String
    private let credential: MailCredential
    private let verifyTLS: Bool

    private let queue = DispatchQueue(label: "com.michael.qingmail.pop3")
    private var connection: NWConnection?
    private var chunks: AsyncStream<Data>?
    private var chunkIterator: AsyncStream<Data>.Iterator?
    private var buffer = Data()
    private var authenticated = false
    private var uidToSize: [String: Int] = [:]
    private var headerCache: [String: FetchedMail] = [:]
    private var operationOccupied = false
    private var operationWaiters: [CheckedContinuation<Void, Never>] = []

    init(host: String, port: Int, username: String, password: String, verifyTLS: Bool = true) {
        self.init(
            host: host,
            port: port,
            username: username,
            credential: .password(password),
            verifyTLS: verifyTLS
        )
    }

    init(
        host: String,
        port: Int,
        username: String,
        credential: MailCredential,
        verifyTLS: Bool = true
    ) {
        self.host = host
        self.port = UInt16(clamping: port)
        self.username = username
        self.credential = credential
        self.verifyTLS = verifyTLS
    }

    func connectAndLogin() async throws {
        try await withOperation {
            try await self.connectLocked()
        }
    }

    private func connectLocked() async throws {
        guard connection == nil else { return }
        guard !host.isEmpty, port > 0 else {
            throw MailError.invalidInput("POP3 服务器地址或端口无效")
        }
        guard !username.contains("\r"), !username.contains("\n"),
              !credentialValue.contains("\r"), !credentialValue.contains("\n") else {
            throw MailError.invalidInput("POP3 用户名或密码包含无效字符")
        }

        let tlsOptions = NWProtocolTLS.Options()
        sec_protocol_options_set_min_tls_protocol_version(tlsOptions.securityProtocolOptions, .TLSv12)
        sec_protocol_options_set_tls_server_name(tlsOptions.securityProtocolOptions, host)
        if !verifyTLS {
            sec_protocol_options_set_verify_block(
                tlsOptions.securityProtocolOptions,
                { _, _, completion in completion(true) },
                DispatchQueue(label: "com.michael.qingmail.pop3-test-tls")
            )
        }
        let parameters = NWParameters(tls: tlsOptions, tcp: NWProtocolTCP.Options())
        parameters.includePeerToPeer = false

        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw MailError.invalidInput("POP3 端口无效")
        }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: parameters)
        let streamPair = AsyncStream<Data>.makeStream()
        self.connection = connection
        self.chunks = streamPair.stream
        self.chunkIterator = streamPair.stream.makeAsyncIterator()
        self.buffer.removeAll(keepingCapacity: true)

        let (stateStream, stateContinuation) = AsyncStream<NWConnection.State>.makeStream()
        connection.stateUpdateHandler = { state in
            stateContinuation.yield(state)
            if case .failed = state {
                stateContinuation.finish()
            } else if case .cancelled = state {
                stateContinuation.finish()
            }
        }
        connection.start(queue: queue)

        do {
            try await waitUntilReady(stateStream)
            startReceiving(on: connection, continuation: streamPair.continuation)
            let greeting = try await withTimeout {
                try await self.readLine()
            }
            guard greeting.hasPrefix("+OK") else {
                throw MailError.connection(cleanStatus(greeting))
            }

            switch credential {
            case .password(let password):
                _ = try await authenticationCommand("USER \(username)", timeout: 20)
                _ = try await authenticationCommand("PASS \(password)", timeout: 25)
            case .oauthAccessToken(let accessToken):
                guard try await supportsOAuthLocked() else {
                    throw MailError.protocolFailure("POP3 服务器不支持 SASL XOAUTH2")
                }
                try await authenticateOAuthLocked(accessToken)
            }
            authenticated = true
        } catch {
            closeConnection()
            if error is MailError { throw error }
            throw MailError.connection(error.localizedDescription)
        }
    }

    func fetchInbox(limit: Int) async throws -> [FetchedMail] {
        return try await withOperation {
            try await self.ensureReadyLocked()
            do {
                let mapping = try await self.currentUIDLMappingLocked()
                guard !mapping.isEmpty else { return [] }

                let sizes = try await self.currentSizesLocked()
                self.uidToSize = Dictionary(
                    uniqueKeysWithValues: mapping.compactMap { serverID, number in
                        sizes[number].map { (serverID, $0) }
                    }
                )
                let selected = mapping
                    .sorted { $0.value < $1.value }
                    .suffix(max(1, limit))
                return try await self.fetchHeadersLocked(
                    serverIDs: selected.map(\.key),
                    mapping: mapping,
                    sizes: sizes
                )
            } catch {
                self.closeConnection()
                if error is MailError { throw error }
                throw MailError.connection(self.errorText(error))
            }
        }
    }

    func fetchInventory() async throws -> MailInventory {
        return try await withOperation {
            try await self.ensureReadyLocked()
            do {
                let mapping = try await self.currentUIDLMappingLocked()
                let entries = mapping
                    .sorted { $0.value < $1.value }
                    .map { MailInventoryEntry(serverID: $0.key, ordinal: $0.value) }
                return MailInventory(uidValidity: nil, entries: entries)
            } catch {
                self.closeConnection()
                if error is MailError { throw error }
                throw MailError.connection(self.errorText(error))
            }
        }
    }

    func fetchHeaders(serverIDs: [String]) async throws -> [FetchedMail] {
        guard !serverIDs.isEmpty else { return [] }
        return try await withOperation {
            try await self.ensureReadyLocked()
            do {
                let mapping = try await self.currentUIDLMappingLocked()
                let sizes = try await self.currentSizesLocked()
                self.uidToSize = Dictionary(
                    uniqueKeysWithValues: mapping.compactMap { serverID, number in
                        sizes[number].map { (serverID, $0) }
                    }
                )
                return try await self.fetchHeadersLocked(
                    serverIDs: serverIDs,
                    mapping: mapping,
                    sizes: sizes
                )
            } catch {
                self.closeConnection()
                if error is MailError { throw error }
                throw MailError.connection(self.errorText(error))
            }
        }
    }

    func fetchMessage(serverID: String) async throws -> Data {
        return try await withOperation {
            try await self.ensureReadyLocked()
            do {
                let statResponse = try await self.sendLocked("STAT", multiline: false, timeout: 15)
                let expectedCount = self.parseSTAT(statResponse.statusLine)
                let uidlResponse: POP3Response
                do {
                    uidlResponse = try await self.sendLocked("UIDL", multiline: true, timeout: 30)
                } catch {
                    throw MailError.protocolFailure(
                        "POP3 服务器不支持 UIDL（需要 UIDL 与 TOP）：\(self.errorText(error))"
                    )
                }
                let mapping = try self.uidlMapping(
                    from: uidlResponse.lines,
                    expectedCount: expectedCount
                )
                guard let number = mapping[serverID] else {
                    throw MailError.messageUnavailable("服务器上已找不到这封邮件")
                }
                let size = try await self.messageSize(serverID: serverID, number: number)
                guard size <= 30 * 1024 * 1024 else {
                    throw MailError.messageUnavailable("这封邮件超过 30 MB，暂不加载")
                }
                let response = try await self.sendLocked("RETR \(number)", multiline: true, timeout: 60)
                let data = self.messageData(from: response.lines)
                guard data.count <= 30 * 1024 * 1024 else {
                    throw MailError.messageUnavailable("这封邮件超过 30 MB，暂不加载")
                }
                return data
            } catch {
                self.closeConnection()
                if error is MailError { throw error }
                throw MailError.connection(self.errorText(error))
            }
        }
    }

    func logout() async {
        guard connection != nil else { return }
        _ = try? await withOperation {
            try await self.sendLocked("QUIT", multiline: false, timeout: 3)
        }
        closeConnection()
    }

    private struct POP3Response {
        let statusLine: String
        let lines: [Data]
    }

    private struct UIDLEntry {
        let number: Int
        let serverID: String
    }

    private func currentUIDLMappingLocked() async throws -> [String: Int] {
        let statResponse = try await sendLocked("STAT", multiline: false, timeout: 15)
        let expectedCount = parseSTAT(statResponse.statusLine)
        let uidlResponse: POP3Response
        do {
            uidlResponse = try await sendLocked("UIDL", multiline: true, timeout: 30)
        } catch {
            throw MailError.protocolFailure(
                "POP3 服务器不支持 UIDL（需要 UIDL 与 TOP）：\(errorText(error))"
            )
        }
        return try uidlMapping(from: uidlResponse.lines, expectedCount: expectedCount)
    }

    private func currentSizesLocked() async throws -> [Int: Int] {
        let listResponse: POP3Response
        do {
            listResponse = try await sendLocked("LIST", multiline: true, timeout: 30)
        } catch {
            throw MailError.protocolFailure("POP3 服务器不支持 LIST：\(errorText(error))")
        }
        return parseLIST(listResponse.lines)
    }

    private func fetchHeadersLocked(
        serverIDs: [String],
        mapping: [String: Int],
        sizes: [Int: Int]
    ) async throws -> [FetchedMail] {
        var result: [FetchedMail] = []
        for serverID in serverIDs {
            guard let number = mapping[serverID] else {
                throw MailError.messageUnavailable("服务器上已找不到这封邮件")
            }
            let size = sizes[number] ?? 0
            if let cached = headerCache[serverID] {
                result.append(
                    FetchedMail(
                        serverID: serverID,
                        flags: [],
                        internalDate: cached.internalDate,
                        size: size,
                        headerData: cached.headerData
                    )
                )
                continue
            }

            let topResponse: POP3Response
            do {
                topResponse = try await sendLocked("TOP \(number) 0", multiline: true, timeout: 30)
            } catch {
                throw MailError.protocolFailure(
                    "POP3 服务器不支持 TOP（需要 UIDL 与 TOP）：\(errorText(error))"
                )
            }
            let fetched = FetchedMail(
                serverID: serverID,
                flags: [],
                internalDate: nil,
                size: size,
                headerData: headerData(from: topResponse.lines)
            )
            headerCache[serverID] = fetched
            result.append(fetched)
        }
        return result
    }

    private func parseSTAT(_ statusLine: String) -> Int {
        cleanStatus(statusLine)
            .split(whereSeparator: \.isWhitespace)
            .first
            .flatMap { Int($0) } ?? 0
    }

    private func messageSize(serverID: String, number: Int) async throws -> Int {
        if let size = uidToSize[serverID] {
            return size
        }
        let response = try await sendLocked("LIST \(number)", multiline: false, timeout: 15)
        let values = cleanStatus(response.statusLine)
            .split(whereSeparator: \.isWhitespace)
            .compactMap { Int($0) }
        let size = values.last ?? 0
        uidToSize[serverID] = size
        return size
    }

    private func command(_ command: String, timeout: TimeInterval) async throws -> POP3Response {
        try await withTimeout(seconds: timeout) {
            try await self.sendLocked(command, multiline: false, timeout: timeout)
        }
    }

    private func authenticationCommand(
        _ command: String,
        timeout: TimeInterval
    ) async throws -> POP3Response {
        do {
            return try await self.command(command, timeout: timeout)
        } catch MailError.protocolFailure {
            throw MailError.authentication("邮箱地址、密码或授权码不正确")
        }
    }

    private func sendLocked(
        _ command: String,
        multiline: Bool,
        timeout: TimeInterval
    ) async throws -> POP3Response {
        try await sendLineLocked(command)
        return try await readResponseLocked(multiline: multiline, timeout: timeout)
    }

    private func sendLineLocked(_ line: String) async throws {
        guard let connection else {
            throw MailError.connection("尚未建立连接")
        }
        let wire = Data("\(line)\r\n".utf8)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: wire, completion: .contentProcessed { error in
                if let error {
                    continuation.resume(throwing: MailError.connection(error.localizedDescription))
                } else {
                    continuation.resume()
                }
            })
        }
    }

    private func readResponseLocked(
        multiline: Bool,
        timeout: TimeInterval
    ) async throws -> POP3Response {
        let statusLine = try await withTimeout(seconds: timeout) {
            try await self.readLine()
        }
        guard statusLine.hasPrefix("+OK") else {
            throw MailError.protocolFailure(cleanStatus(statusLine))
        }
        guard multiline else {
            return POP3Response(statusLine: statusLine, lines: [])
        }

        var lines: [Data] = []
        while true {
            let line = try await withTimeout(seconds: timeout) {
                try await self.readLineData()
            }
            if line == Data([46]) {
                break
            }
            lines.append(unstuff(line))
        }
        return POP3Response(statusLine: statusLine, lines: lines)
    }

    private func supportsOAuthLocked() async throws -> Bool {
        let response = try await sendLocked("CAPA", multiline: true, timeout: 20)
        for line in response.lines {
            let tokens = String(decoding: line, as: UTF8.self)
                .uppercased()
                .split(whereSeparator: \.isWhitespace)
            guard tokens.first == "SASL" else { continue }
            if tokens.dropFirst().contains("XOAUTH2") {
                return true
            }
        }
        return false
    }

    private func authenticateOAuthLocked(_ accessToken: String) async throws {
        try await sendLineLocked("AUTH XOAUTH2")
        let challenge = try await withTimeout(seconds: 25) {
            try await self.readLine()
        }
        guard challenge.hasPrefix("+") else {
            throw MailError.authentication(
                "Microsoft 登录已失效，请在设置中重新授权"
            )
        }

        let payload = Data(
            "user=\(username)\u{01}auth=Bearer \(accessToken)\u{01}\u{01}".utf8
        ).base64EncodedString()
        try await sendLineLocked(payload)
        var status = try await withTimeout(seconds: 25) {
            try await self.readLine()
        }
        if !status.hasPrefix("+OK"), status.hasPrefix("+") {
            try await sendLineLocked("")
            status = try await withTimeout(seconds: 25) {
                try await self.readLine()
            }
        }
        guard status.hasPrefix("+OK") else {
            throw MailError.authentication(
                "Microsoft 登录已失效，请在设置中重新授权"
            )
        }
    }

    private var credentialValue: String {
        switch credential {
        case .password(let password):
            return password
        case .oauthAccessToken(let accessToken):
            return accessToken
        }
    }

    private func uidlMapping(
        from lines: [Data],
        expectedCount: Int
    ) throws -> [String: Int] {
        let entries = parseUIDLEntries(lines)
        let expectedNumbers = expectedCount > 0 ? Set(1...expectedCount) : []
        let messageNumbers = Set(entries.map(\.number))
        guard messageNumbers == expectedNumbers else {
            throw MailError.protocolFailure("POP3 服务器返回的 UIDL 不完整")
        }

        var mapping: [String: Int] = [:]
        for entry in entries {
            mapping[entry.serverID] = max(mapping[entry.serverID] ?? 0, entry.number)
        }
        return mapping
    }

    private func parseUIDLEntries(_ lines: [Data]) -> [UIDLEntry] {
        var entries: [UIDLEntry] = []
        for line in lines {
            let parts = String(decoding: line, as: UTF8.self)
                .split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
            guard parts.count == 2, let number = Int(parts[0]), number > 0 else { continue }
            entries.append(UIDLEntry(number: number, serverID: String(parts[1])))
        }
        return entries
    }

    private func parseLIST(_ lines: [Data]) -> [Int: Int] {
        var sizes: [Int: Int] = [:]
        for line in lines {
            let parts = String(decoding: line, as: UTF8.self)
                .split(
                    omittingEmptySubsequences: true,
                    whereSeparator: { $0 == " " || $0 == "\t" }
                )
            guard parts.count >= 2, let number = Int(parts[0]), let size = Int(parts[1]) else { continue }
            sizes[number] = size
        }
        return sizes
    }

    private func headerData(from lines: [Data]) -> Data {
        var data = Data()
        for line in lines {
            data.append(line)
            data.append(contentsOf: [13, 10])
        }
        data.append(contentsOf: [13, 10])
        return data
    }

    private func messageData(from lines: [Data]) -> Data {
        var data = Data()
        for line in lines {
            data.append(line)
            data.append(contentsOf: [13, 10])
        }
        return data
    }

    private func unstuff(_ line: Data) -> Data {
        guard line.count >= 2, line[line.startIndex] == 46, line[line.startIndex + 1] == 46 else {
            return line
        }
        return line.dropFirst()
    }

    private func ensureReadyLocked() async throws {
        if connection == nil || !authenticated {
            closeConnection()
            try await connectLocked()
        }
    }

    private func waitUntilReady(_ states: AsyncStream<NWConnection.State>) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                for await state in states {
                    switch state {
                    case .ready:
                        return
                    case .failed(let error):
                        throw MailError.connection(error.localizedDescription)
                    case .cancelled:
                        throw MailError.connection("连接已取消")
                    default:
                        continue
                    }
                }
                throw MailError.connection("连接已关闭")
            }
            group.addTask {
                try await Task.sleep(nanoseconds: 15_000_000_000)
                throw MailError.timedOut
            }
            do {
                _ = try await group.next()
                group.cancelAll()
            } catch {
                group.cancelAll()
                throw error
            }
        }
    }

    private func startReceiving(on connection: NWConnection, continuation: AsyncStream<Data>.Continuation) {
        func receiveNext() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { data, _, isComplete, error in
                if let data, !data.isEmpty {
                    continuation.yield(data)
                }
                if error != nil || isComplete {
                    continuation.finish()
                    return
                }
                receiveNext()
            }
        }
        receiveNext()
    }

    private func readLine() async throws -> String {
        let data = try await readLineData()
        return String(decoding: data, as: UTF8.self)
    }

    private func readLineData() async throws -> Data {
        let crlf = Data([13, 10])
        while true {
            if let range = buffer.range(of: crlf) {
                let line = Data(buffer[..<range.lowerBound])
                buffer.removeSubrange(..<range.upperBound)
                return line
            }
            if buffer.count > 32 * 1024 * 1024 {
                throw MailError.protocolFailure("服务器响应行过长")
            }
            try await fillBuffer()
        }
    }

    private func fillBuffer() async throws {
        guard var iterator = chunkIterator else {
            throw MailError.connection("尚未建立连接")
        }
        if let chunk = await iterator.next() {
            chunkIterator = iterator
            buffer.append(chunk)
            return
        }
        chunkIterator = iterator
        throw MailError.connection("邮件服务器已断开连接")
    }

    private func closeConnection() {
        connection?.stateUpdateHandler = nil
        connection?.cancel()
        connection = nil
        chunks = nil
        chunkIterator = nil
        buffer.removeAll(keepingCapacity: false)
        authenticated = false
        uidToSize = [:]
        headerCache = [:]
    }

    private func cleanStatus(_ line: String) -> String {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("+OK ") {
            return String(trimmed.dropFirst(4))
        }
        if trimmed.hasPrefix("-ERR ") {
            return String(trimmed.dropFirst(5))
        }
        return trimmed
    }

    private func errorText(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    private func withOperation<T>(_ operation: () async throws -> T) async throws -> T {
        await acquireOperation()
        defer { releaseOperation() }
        try Task.checkCancellation()
        return try await operation()
    }

    private func acquireOperation() async {
        guard operationOccupied else {
            operationOccupied = true
            return
        }
        await withCheckedContinuation { continuation in
            operationWaiters.append(continuation)
        }
    }

    private func releaseOperation() {
        guard !operationWaiters.isEmpty else {
            operationOccupied = false
            return
        }
        operationWaiters.removeFirst().resume()
    }

    private func withTimeout<T: Sendable>(
        seconds: TimeInterval = 15,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask {
                try await operation()
            }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                await self.closeConnection()
                throw MailError.timedOut
            }
            guard let result = try await group.next() else {
                throw MailError.timedOut
            }
            group.cancelAll()
            return result
        }
    }
}
