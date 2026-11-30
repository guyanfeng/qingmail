import Foundation
import Network
import Security

actor IMAPClient: MailSession {
    private let host: String
    private let port: UInt16
    private let username: String
    private let credential: MailCredential
    private let verifyTLS: Bool

    private let queue = DispatchQueue(label: "com.michael.qingmail.imap")
    private var connection: NWConnection?
    private var chunks: AsyncStream<Data>?
    private var chunkIterator: AsyncStream<Data>.Iterator?
    private var buffer = Data()
    private var tagNumber = 0
    private var authenticated = false
    private var mailboxSelected = false
    private var mailboxWritable = false
    private var uidValidity: UInt32?
    private var commandGateOccupied = false
    private var commandWaiters: [CheckedContinuation<Void, Never>] = []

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
        guard connection == nil else { return }
        guard !host.isEmpty, port > 0 else {
            throw MailError.invalidInput("IMAP 服务器地址或端口无效")
        }

        let tlsOptions = NWProtocolTLS.Options()
        sec_protocol_options_set_min_tls_protocol_version(tlsOptions.securityProtocolOptions, .TLSv12)
        sec_protocol_options_set_tls_server_name(tlsOptions.securityProtocolOptions, host)
        if !verifyTLS {
            sec_protocol_options_set_verify_block(
                tlsOptions.securityProtocolOptions,
                { _, _, completion in completion(true) },
                DispatchQueue(label: "com.michael.qingmail.test-tls")
            )
        }
        let parameters = NWParameters(tls: tlsOptions, tcp: NWProtocolTCP.Options())
        parameters.includePeerToPeer = false

        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw MailError.invalidInput("IMAP 端口无效")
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
            let greeting = try await withTimeout(seconds: 15) {
                try await self.readLine()
            }
            let upperGreeting = greeting.uppercased()
            guard upperGreeting.contains(" OK") || upperGreeting.contains(" PREAUTH") else {
                throw MailError.connection(greeting)
            }

            if !upperGreeting.contains(" PREAUTH") {
                switch credential {
                case .password(let password):
                    let response = try await sendCommand(
                        "LOGIN \(quote(username)) \(quote(password))",
                        timeout: 25
                    )
                    guard response.status == "OK" else {
                        throw MailError.authentication(
                            cleanServerMessage(response.displayMessage)
                        )
                    }
                case .oauthAccessToken(let accessToken):
                    let capabilities = try await oauthCapabilities()
                    guard capabilities.xoauth2 else {
                        throw MailError.protocolFailure("IMAP 服务器不支持 XOAUTH2")
                    }
                    let payload = Data(
                        "user=\(username)\u{01}auth=Bearer \(accessToken)\u{01}\u{01}".utf8
                    ).base64EncodedString()
                    let response = try await sendOAuthAuthentication(
                        payload,
                        supportsSASLIR: capabilities.saslIR,
                        timeout: 25
                    )
                    guard response.status == "OK" else {
                        throw MailError.authentication(
                            "Microsoft 登录已失效，请在设置中重新授权"
                        )
                    }
                }
            }
            authenticated = true
            if try await supportsIDCommand() {
                _ = try? await sendCommand(
                    "ID (\"name\" \"QingMail\" \"version\" \"1.0\" \"vendor\" \"QingMail\")",
                    timeout: 10
                )
            }
            let examine = try await sendCommand("EXAMINE \"INBOX\"", timeout: 20)
            guard examine.status == "OK" else {
                throw MailError.protocolFailure(cleanServerMessage(examine.displayMessage))
            }
            uidValidity = IMAPResponseParser.uidValidity(in: examine)
            mailboxSelected = true
            mailboxWritable = false
        } catch {
            await close()
            if error is MailError { throw error }
            throw MailError.connection(error.localizedDescription)
        }
    }

    func latestMessages(limit: Int) async throws -> [IMAPFetchedHeader] {
        try await ensureReady()
        let search = try await sendCommand("UID SEARCH ALL", timeout: 30)
        guard search.status == "OK" else {
            throw MailError.protocolFailure(cleanServerMessage(search.displayMessage))
        }
        let uids = IMAPResponseParser.searchUIDs(in: search)
        guard !uids.isEmpty else { return [] }
        let selected = uids.suffix(max(1, limit))
        let sequence = selected.map(String.init).joined(separator: ",")
        let fields = "UID FLAGS INTERNALDATE RFC822.SIZE BODY.PEEK[HEADER.FIELDS (FROM TO CC SUBJECT DATE MESSAGE-ID)]"
        let response = try await sendCommand("UID FETCH \(sequence) (\(fields))", timeout: 45)
        guard response.status == "OK" else {
            throw MailError.protocolFailure(cleanServerMessage(response.displayMessage))
        }
        return IMAPResponseParser.fetchedHeaders(in: response)
    }

    func fetchMessage(uid: UInt32) async throws -> Data {
        try await ensureReady()
        let response = try await sendCommand("UID FETCH \(uid) (UID BODY.PEEK[])", timeout: 60)
        guard response.status == "OK" else {
            throw MailError.protocolFailure(cleanServerMessage(response.displayMessage))
        }
        guard let raw = IMAPResponseParser.fetchedRawMessage(in: response) else {
            throw MailError.messageUnavailable("服务器未返回这封邮件的正文")
        }
        return raw
    }

    func fetchInventory() async throws -> MailInventory {
        try await ensureReady()
        let response = try await sendCommand("UID SEARCH ALL", timeout: 30)
        guard response.status == "OK" else {
            throw MailError.protocolFailure(cleanServerMessage(response.displayMessage))
        }
        let entries = IMAPResponseParser.searchUIDs(in: response)
            .sorted()
            .map { MailInventoryEntry(serverID: String($0), ordinal: Int($0)) }
        return MailInventory(uidValidity: uidValidity, entries: entries)
    }

    func fetchHeaders(serverIDs: [String]) async throws -> [FetchedMail] {
        guard !serverIDs.isEmpty else { return [] }
        try await ensureReady()

        var orderedUIDs: [UInt32] = []
        var seen: Set<UInt32> = []
        for serverID in serverIDs {
            guard let uid = UInt32(serverID) else {
                throw MailError.messageUnavailable("IMAP 邮件 UID 无效")
            }
            if seen.insert(uid).inserted {
                orderedUIDs.append(uid)
            }
        }
        guard !orderedUIDs.isEmpty else { return [] }

        let sequence = orderedUIDs.map(String.init).joined(separator: ",")
        let fields = "UID FLAGS INTERNALDATE RFC822.SIZE BODY.PEEK[HEADER.FIELDS (FROM TO CC SUBJECT DATE MESSAGE-ID)]"
        let response = try await sendCommand("UID FETCH \(sequence) (\(fields))", timeout: 45)
        guard response.status == "OK" else {
            throw MailError.protocolFailure(cleanServerMessage(response.displayMessage))
        }
        let fetched = IMAPResponseParser.fetchedHeaders(in: response)
        let byID = Dictionary(
            fetched.map { ($0.serverID, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        return orderedUIDs.compactMap { uid in
            guard let header = byID[String(uid)] else { return nil }
            return FetchedMail(
                serverID: header.serverID,
                flags: header.flags,
                internalDate: header.internalDate,
                size: header.size,
                headerData: header.headerData
            )
        }
    }

    func fetchInbox(limit: Int) async throws -> [FetchedMail] {
        let headers = try await latestMessages(limit: limit)
        return headers.map { header in
            FetchedMail(
                serverID: header.serverID,
                flags: header.flags,
                internalDate: header.internalDate,
                size: header.size,
                headerData: header.headerData
            )
        }
    }

    func fetchMessage(serverID: String) async throws -> Data {
        guard let uid = UInt32(serverID) else {
            throw MailError.messageUnavailable("IMAP 邮件 UID 无效")
        }
        return try await fetchMessage(uid: uid)
    }

    func setUnread(_ isUnread: Bool, serverIDs: [String]) async throws {
        let uids = try validatedUIDs(serverIDs)
        guard !uids.isEmpty else { return }
        try await ensureWritableMailbox()

        let flagsCommand = isUnread
            ? "-FLAGS.SILENT (\\Seen)"
            : "+FLAGS.SILENT (\\Seen)"
        for chunk in chunks(uids, size: 100) {
            let response = try await sendCommand(
                "UID STORE \(uidSet(chunk)) \(flagsCommand)",
                timeout: 30
            )
            guard response.status == "OK" else {
                throw MailError.protocolFailure(
                    cleanServerMessage(response.displayMessage)
                )
            }
        }
    }

    func moveToTrash(serverIDs: [String]) async throws {
        let uids = try validatedUIDs(serverIDs)
        guard !uids.isEmpty else { return }
        try await ensureReady()

        let capabilities = try await serverCapabilities()
        guard capabilities.contains("MOVE") else {
            throw MailError.unsupportedOperation(
                "当前 IMAP 服务器不支持安全移至废纸篓（MOVE）"
            )
        }

        let listResponse = try await sendCommand(#"LIST "" "*""#, timeout: 20)
        guard listResponse.status == "OK" else {
            throw MailError.protocolFailure(
                cleanServerMessage(listResponse.displayMessage)
            )
        }
        guard let trashMailbox = IMAPResponseParser.trashMailbox(in: listResponse) else {
            throw MailError.unsupportedOperation(
                "当前 IMAP 服务器没有标记为废纸篓（\\Trash）的邮箱"
            )
        }

        try await ensureWritableMailbox()
        for chunk in chunks(uids, size: 100) {
            let response = try await sendCommand(
                "UID MOVE \(uidSet(chunk)) \(quote(trashMailbox))",
                timeout: 45
            )
            guard response.status == "OK" else {
                throw MailError.protocolFailure(
                    cleanServerMessage(response.displayMessage)
                )
            }
        }
    }

    func refreshFlags(serverIDs: [String]) async throws -> [String: MailFlags] {
        let uids = try validatedUIDs(serverIDs)
        guard !uids.isEmpty else { return [:] }
        try await ensureReady()

        var result: [String: MailFlags] = [:]
        for chunk in chunks(uids, size: 100) {
            let response = try await sendCommand(
                "UID FETCH \(uidSet(chunk)) (UID FLAGS)",
                timeout: 30
            )
            guard response.status == "OK" else {
                throw MailError.protocolFailure(
                    cleanServerMessage(response.displayMessage)
                )
            }
            result.merge(
                IMAPResponseParser.fetchedFlags(in: response),
                uniquingKeysWith: { _, new in new }
            )
        }
        return result
    }

    func logout() async {
        guard connection != nil else { return }
        _ = try? await sendCommand("LOGOUT", timeout: 3)
        await close()
    }

    private func ensureReady() async throws {
        if connection == nil || !authenticated || !mailboxSelected {
            await close()
            try await connectAndLogin()
        }
    }

    private func ensureWritableMailbox() async throws {
        try await ensureReady()
        guard !mailboxWritable else { return }

        let previousUIDValidity = uidValidity
        let response = try await sendCommand("SELECT \"INBOX\"", timeout: 20)
        guard response.status == "OK" else {
            throw MailError.protocolFailure(
                cleanServerMessage(response.displayMessage)
            )
        }
        let responseText = (response.allText + "\n" + response.taggedLine).uppercased()
        if responseText.contains("[READ-ONLY]") {
            await close()
            throw MailError.unsupportedOperation("当前 IMAP 邮箱为只读，无法修改邮件")
        }
        guard response.taggedLine.uppercased().contains("[READ-WRITE]") else {
            await close()
            throw MailError.protocolFailure("IMAP 服务器未确认 INBOX 可写")
        }

        let selectedUIDValidity = IMAPResponseParser.uidValidity(in: response)
        if let previousUIDValidity, let selectedUIDValidity,
           previousUIDValidity != selectedUIDValidity {
            await close()
            throw MailError.protocolFailure("邮箱 UIDVALIDITY 已变化，请刷新收件箱后重试")
        }

        uidValidity = selectedUIDValidity ?? previousUIDValidity
        mailboxSelected = true
        mailboxWritable = true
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

    private func sendCommand(_ command: String, timeout: TimeInterval) async throws -> IMAPResponse {
        await acquireCommandGate()
        defer { releaseCommandGate() }

        tagNumber += 1
        let tag = String(format: "A%04d", tagNumber)
        let wire = Data("\(tag) \(command)\r\n".utf8)
        try await send(wire)
        do {
            return try await withTimeout(seconds: timeout) {
                try await self.readResponse(tag: tag)
            }
        } catch MailError.timedOut {
            await close()
            throw MailError.timedOut
        } catch {
            await close()
            if error is MailError { throw error }
            throw MailError.connection(error.localizedDescription)
        }
    }

    private func sendOAuthAuthentication(
        _ payload: String,
        supportsSASLIR: Bool,
        timeout: TimeInterval
    ) async throws -> IMAPResponse {
        await acquireCommandGate()
        defer { releaseCommandGate() }

        tagNumber += 1
        let tag = String(format: "A%04d", tagNumber)
        let command = supportsSASLIR
            ? "\(tag) AUTHENTICATE XOAUTH2 \(payload)\r\n"
            : "\(tag) AUTHENTICATE XOAUTH2\r\n"
        let wire = Data(command.utf8)
        try await send(wire)
        do {
            return try await withTimeout(seconds: timeout) {
                try await self.readOAuthResponse(
                    tag: tag,
                    initialPayload: supportsSASLIR ? nil : payload
                )
            }
        } catch MailError.timedOut {
            await close()
            throw MailError.timedOut
        } catch {
            await close()
            if error is MailError { throw error }
            throw MailError.connection(error.localizedDescription)
        }
    }

    private func acquireCommandGate() async {
        guard commandGateOccupied else {
            commandGateOccupied = true
            return
        }
        await withCheckedContinuation { continuation in
            commandWaiters.append(continuation)
        }
    }

    private func releaseCommandGate() {
        guard !commandWaiters.isEmpty else {
            commandGateOccupied = false
            return
        }
        commandWaiters.removeFirst().resume()
    }

    private func send(_ data: Data) async throws {
        guard let connection else {
            throw MailError.connection("尚未建立连接")
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error {
                    continuation.resume(throwing: MailError.connection(error.localizedDescription))
                } else {
                    continuation.resume()
                }
            })
        }
    }

    private func readResponse(tag: String) async throws -> IMAPResponse {
        var events: [IMAPEvent] = []
        while true {
            let line = try await readLine()
            if line.hasPrefix(tag + " ") {
                return IMAPResponse(events: events, taggedLine: line)
            }
            if let length = literalLength(in: line) {
                if length > 30 * 1024 * 1024 {
                    throw MailError.messageUnavailable("这封邮件超过 30 MB，暂不加载")
                }
                let literal = try await readExactly(length)
                events.append(IMAPEvent(line: line, literal: literal))
            } else {
                events.append(IMAPEvent(line: line, literal: nil))
            }
        }
    }

    private func readOAuthResponse(
        tag: String,
        initialPayload: String?
    ) async throws -> IMAPResponse {
        var events: [IMAPEvent] = []
        var pendingPayload = initialPayload
        var canAnswerChallenge = true
        while true {
            let line = try await readLine()
            if line.hasPrefix(tag + " ") {
                return IMAPResponse(events: events, taggedLine: line)
            }
            if line.hasPrefix("+") {
                if let payload = pendingPayload {
                    pendingPayload = nil
                    try await send(Data("\(payload)\r\n".utf8))
                    continue
                }
                guard canAnswerChallenge else {
                    throw MailError.authentication(
                        "Microsoft 登录已失效，请在设置中重新授权"
                    )
                }
                canAnswerChallenge = false
                try await send(Data("\r\n".utf8))
                continue
            }
            if let length = literalLength(in: line) {
                if length > 30 * 1024 * 1024 {
                    throw MailError.messageUnavailable("这封邮件超过 30 MB，暂不加载")
                }
                let literal = try await readExactly(length)
                events.append(IMAPEvent(line: line, literal: literal))
            } else {
                events.append(IMAPEvent(line: line, literal: nil))
            }
        }
    }

    private func readLine() async throws -> String {
        let crlf = Data([13, 10])
        while true {
            if let range = buffer.range(of: crlf) {
                let lineData = buffer[..<range.lowerBound]
                buffer.removeSubrange(..<range.upperBound)
                return String(decoding: lineData, as: UTF8.self)
            }
            if buffer.count > 2 * 1024 * 1024 {
                throw MailError.protocolFailure("服务器响应行过长")
            }
            try await fillBuffer()
        }
    }

    private func readExactly(_ length: Int) async throws -> Data {
        while buffer.count < length {
            try await fillBuffer()
        }
        let data = Data(buffer.prefix(length))
        buffer.removeSubrange(0..<length)
        return data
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

    private func literalLength(in line: String) -> Int? {
        guard line.hasSuffix("}"), let open = line.lastIndex(of: "{") else { return nil }
        var numberText = line[line.index(after: open)..<line.index(before: line.endIndex)]
        if numberText.hasSuffix("+") {
            numberText.removeLast()
        }
        return Int(numberText)
    }

    private func close() async {
        connection?.stateUpdateHandler = nil
        connection?.cancel()
        connection = nil
        chunks = nil
        chunkIterator = nil
        buffer.removeAll(keepingCapacity: false)
        authenticated = false
        mailboxSelected = false
        mailboxWritable = false
        uidValidity = nil
        tagNumber = 0
    }

    private func validatedUIDs(_ serverIDs: [String]) throws -> [UInt32] {
        var result: [UInt32] = []
        var seen = Set<UInt32>()
        for serverID in serverIDs {
            guard let uid = UInt32(serverID), uid > 0 else {
                throw MailError.messageUnavailable("IMAP 邮件 UID 无效")
            }
            if seen.insert(uid).inserted {
                result.append(uid)
            }
        }
        return result
    }

    private func chunks<T>(_ values: [T], size: Int) -> [[T]] {
        guard size > 0 else { return values.isEmpty ? [] : [values] }
        return stride(from: 0, to: values.count, by: size).map {
            Array(values[$0..<min($0 + size, values.count)])
        }
    }

    private func uidSet(_ uids: [UInt32]) -> String {
        uids.map(String.init).joined(separator: ",")
    }

    private func serverCapabilities() async throws -> Set<String> {
        let response = try await sendCommand("CAPABILITY", timeout: 10)
        guard response.status == "OK" else {
            throw MailError.protocolFailure(
                cleanServerMessage(response.displayMessage)
            )
        }
        return IMAPResponseParser.capabilities(in: response)
    }

    private func quote(_ value: String) -> String {
        "\"\(value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\""))\""
    }

    private func supportsIDCommand() async throws -> Bool {
        let capability = try await sendCommand("CAPABILITY", timeout: 10)
        guard capability.status == "OK" else { return false }
        let tokens = capability.allText
            .uppercased()
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
        return tokens.contains("ID")
    }

    private func oauthCapabilities() async throws -> (xoauth2: Bool, saslIR: Bool) {
        let capability = try await sendCommand("CAPABILITY", timeout: 10)
        guard capability.status == "OK" else { return (false, false) }
        let tokens = capability.allText
            .uppercased()
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
        return (
            tokens.contains("AUTH=XOAUTH2"),
            tokens.contains("SASL-IR")
        )
    }

    private func cleanServerMessage(_ value: String) -> String {
        value
            .replacingOccurrences(of: #"\[[^\]]*\]\s*"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func withTimeout<T: Sendable>(
        seconds: TimeInterval,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask {
                try await operation()
            }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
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
