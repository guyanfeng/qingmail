import Foundation
import Testing
@testable import QingMail

struct IMAPIntegrationTests {
    private let username = "user@example.com"

    private enum AllowedMutation: String {
        case flags = "STORE"
        case move = "MOVE"
    }

    @Test
    func readsInboxAndBodyAgainstTLSServer() async throws {
        try await withTLSServer { client in
            let messages = try await client.latestMessages(limit: 10)
            try #require(messages.count == 2)
            #expect(messages.map(\.uid) == [10, 20])
            #expect(messages[0].flags.contains(#"\Seen"#))
            #expect(!messages[1].flags.contains(#"\Seen"#))

            let raw = try await client.fetchMessage(uid: 20)
            let parsed = MIMEParser.parseMessage(raw)
            #expect(parsed.html?.contains("Hello from 轻邮") == true)
        }
    }

    @Test(arguments: [true, false], [true, false])
    func authenticatesWithXOAUTH2(_ acceptsToken: Bool, _ supportsInitialResponse: Bool) async throws {
        let oauth = OAuthFixtureCredentials(username: username, acceptsToken: acceptsToken)
        var arguments = ["--oauth-token", oauth.serverToken]
        if !supportsInitialResponse {
            arguments.append("--no-sasl-ir")
        }
        let commands = try await withTLSServer(
            fixtureArguments: arguments,
            credential: .oauthAccessToken(oauth.clientToken),
            connectBeforeTest: acceptsToken
        ) { client in
            if acceptsToken {
                let messages = try await client.latestMessages(limit: 10)
                #expect(messages.map(\.uid) == [10, 20])
                let body = try await client.fetchMessage(uid: 20)
                #expect(MIMEParser.parseMessage(body).html?.contains("Hello from 轻邮") == true)
            } else {
                await oauth.expectRejected { try await client.connectAndLogin() }
            }
        }

        try oauth.requireRedacted(commands)
        #expect(commands.filter { $0.contains(" AUTHENTICATE") } == ["1 AUTHENTICATE"])
        #expect(!commands.contains("1 LOGIN"))
        #expect(commands.contains(#"1 EXAMINE "INBOX""#) == acceptsToken)
    }

    @Test
    func readsTwoBodiesConcurrentlyAgainstTLSServer() async throws {
        try await withTLSServer(splitBodyResponses: true) { client in
            async let first = client.fetchMessage(uid: 10)
            try await Task.sleep(for: .milliseconds(50))
            async let second = client.fetchMessage(uid: 20)

            let (firstBody, secondBody) = try await (first, second)
            #expect(MIMEParser.parseMessage(firstBody).html?.trimmingCharacters(in: .whitespacesAndNewlines)
                == "<p>First message body</p>")
            #expect(MIMEParser.parseMessage(secondBody).html?.trimmingCharacters(in: .whitespacesAndNewlines)
                == "<p>Hello from 轻邮</p>")
        }
    }

    @Test
    func readsAllInventoryHeadersInThreePages() async throws {
        let commands = try await withTLSServer(fixtureArguments: ["--message-count", "250"]) { client in
            let inventory = try await client.fetchInventory()
            #expect(inventory.uidValidity == 777)
            #expect(inventory.entries == (1...250).map { MailInventoryEntry(serverID: String($0), ordinal: $0) })

            for range in [131...250, 11...130, 1...10] {
                let ids = range.map(String.init)
                let headers = try await client.fetchHeaders(serverIDs: ids)
                #expect(headers.map(\.serverID) == ids)
                let subjects = headers.map { HeaderDecoder.fields(from: $0.headerData)["subject"] ?? "" }
                #expect(subjects == ids.map { "Message \($0)" })
            }
        }

        #expect(commands.contains("1 UID SEARCH ALL"))
        #expect(commands.filter { $0.contains("BODY.PEEK[HEADER.FIELDS") }.count == 3)
        #expect(!commands.contains { $0.contains("BODY.PEEK[]") })
    }

    @Test(arguments: [false, true])
    func updatesInventoryAfterReconnect(_ changesUIDValidity: Bool) async throws {
        var arguments = ["--message-count", "250", "--remove-uids", "2,121,250", "--add-uids", "251,252"]
        if changesUIDValidity {
            arguments += ["--next-uidvalidity", "888"]
        }
        let commands = try await withTLSServer(fixtureArguments: arguments) { client in
            let initial = try await client.fetchInventory()
            #expect(initial.uidValidity == 777)
            #expect(initial.entries.count == 250)

            await client.logout()
            let updated = try await client.fetchInventory()
            #expect(updated.uidValidity == (changesUIDValidity ? 888 : 777))
            #expect(updated.entries.count == 249)
            let oldIDs = Set(initial.entries.map(\.serverID))
            let updatedIDs = Set(updated.entries.map(\.serverID))
            #expect(oldIDs.subtracting(updatedIDs) == ["2", "121", "250"])
            #expect(updatedIDs.subtracting(oldIDs) == ["251", "252"])

            let added = try await client.fetchHeaders(serverIDs: ["251", "252"])
            #expect(added.map(\.serverID) == ["251", "252"])
            let removed = try await client.fetchHeaders(serverIDs: ["2", "121", "250"])
            #expect(removed.isEmpty)

            let body = try await client.fetchMessage(serverID: "252")
            #expect(MIMEParser.parseMessage(body).html?.contains("<p>Message 252 body</p>") == true)
        }

        #expect(commands.filter { $0.contains(" EXAMINE ") } == [#"1 EXAMINE "INBOX""#, #"2 EXAMINE "INBOX""#])
        #expect(commands.contains("2 UID SEARCH ALL"))
    }

    @Test
    func readsFlagsAndBodyDuringSyncWithoutMutatingTheInbox() async throws {
        let serverIDs = ["10", "20"]
        let commands = try await withTLSServer { client in
            let service = makeService(for: client)
            let flagsBeforeSync = try await service.refreshFlags(serverIDs: serverIDs)
            #expect(Set(flagsBeforeSync.keys) == Set(serverIDs))
            #expect(flagsBeforeSync["10"]?.isUnread == false)
            #expect(flagsBeforeSync["20"]?.isUnread == true)

            let synced = try await service.syncInbox(existing: [], pageSize: 10)
            #expect(Set(synced.fetched.map(\.serverID)) == Set(serverIDs))
            let unread = try #require(synced.fetched.first { $0.serverID == "20" })
            #expect(unread.isUnread)
            let body = try await service.loadBody(for: unread)
            #expect(body.html?.contains("Hello from 轻邮") == true)

            let flagsAfterReading = try await service.refreshFlags(serverIDs: serverIDs)
            #expect(flagsAfterReading == flagsBeforeSync)
        }

        #expect(commands.contains(#"1 EXAMINE "INBOX""#))
        #expect(!commands.contains { commandVerb($0) == "SELECT" })
        #expect(commands.contains("1 UID SEARCH ALL"))
        #expect(commands.contains("1 UID FETCH 20 (UID BODY.PEEK[])"))
        #expect(commands.contains("1 UID FETCH 10,20 (UID FLAGS)"))
    }

    @Test
    func batchesSeenFlagChangesAfterSelectingTheInbox() async throws {
        let serverIDs = ["20", "10"]
        let commands = try await withTLSServer(allowedMutation: .flags) { client in
            let service = makeService(for: client)
            let original = try await service.refreshFlags(serverIDs: serverIDs)
            #expect(original == [
                "10": MailFlags(isUnread: false, isFlagged: true, isAnswered: false),
                "20": MailFlags(isUnread: true, isFlagged: false, isAnswered: true),
            ])

            for unread in [false, true] {
                try await service.setUnread(unread, serverIDs: serverIDs)
                let flags = try await service.refreshFlags(serverIDs: serverIDs)
                let expected = original.mapValues {
                    MailFlags(isUnread: unread, isFlagged: $0.isFlagged, isAnswered: $0.isAnswered)
                }
                #expect(flags == expected)
            }
        }

        let storeIndices = commands.indices.filter { commandVerb(commands[$0]) == "STORE" }
        try #require(storeIndices.count == 2)
        let writableSelection = try #require(commands.firstIndex { commandVerb($0) == "SELECT" })
        #expect(writableSelection < storeIndices[0])
        for (index, sign) in zip(storeIndices, ["+", "-"]) {
            let arguments = try expectUIDCommand(commands[index], verb: "STORE", serverIDs: serverIDs).uppercased()
            #expect([sign + #"FLAGS (\SEEN)"#, sign + #"FLAGS.SILENT (\SEEN)"#].contains(arguments))
        }
    }

    @Test(arguments: [false, true])
    func movesOnlySelectedUIDsToTheAdvertisedTrashMailbox(_ usesLiteralName: Bool) async throws {
        let serverIDs = ["3", "1"]
        var arguments = ["--message-count", "3", "--supports-move"]
        if usesLiteralName {
            arguments.append("--trash-literal")
        }
        let commands = try await withTLSServer(
            fixtureArguments: arguments,
            allowedMutation: .move
        ) { client in
            let service = makeService(for: client)
            let initial = try await client.fetchInventory()
            #expect(initial.entries.map(\.serverID) == ["1", "2", "3"])

            try await service.moveToTrash(serverIDs: serverIDs)

            let remaining = try await client.fetchInventory()
            #expect(remaining.entries.map(\.serverID) == ["2"])
        }

        let moveIndices = commands.indices.filter { commandVerb(commands[$0]) == "MOVE" }
        try #require(moveIndices.count == 1)
        let move = moveIndices[0]
        let beforeMove = commands[..<move].compactMap(commandVerb)
        #expect(beforeMove.contains("CAPABILITY"))
        #expect(beforeMove.contains("LIST"))
        #expect(beforeMove.contains("SELECT"))
        let mailbox = try expectUIDCommand(commands[move], verb: "MOVE", serverIDs: serverIDs)
        #expect(mailbox == #""Trash""#)
    }

    @Test(arguments: [false, true])
    func rejectsTrashMoveWithoutMoveOrSpecialUseTrash(_ supportsMove: Bool) async throws {
        let arguments = supportsMove ? ["--supports-move", "--no-trash"] : []
        let missing = supportsMove ? #"\Trash"# : "MOVE"
        let commands = try await withTLSServer(fixtureArguments: arguments) { client in
            let service = makeService(for: client)
            do {
                try await service.moveToTrash(serverIDs: ["10", "20"])
                Issue.record("Expected the fixture without \(missing) to reject the move")
            } catch MailError.unsupportedOperation(let detail) {
                #expect(detail.contains(missing))
            }

            let remaining = try await client.fetchInventory()
            #expect(remaining.entries.map(\.serverID) == ["10", "20"])
        }

        #expect(commands.contains("1 CAPABILITY"))
        if supportsMove {
            #expect(commands.contains { commandVerb($0) == "LIST" })
        }
    }

    @Test
    func rejectsSeenChangeWhenSelectedMailboxIsReadOnly() async throws {
        let commands = try await withTLSServer(fixtureArguments: ["--select-read-only"]) { client in
            let service = makeService(for: client)
            do {
                try await service.setUnread(false, serverIDs: ["20"])
                Issue.record("Expected SELECT [READ-ONLY] to prevent updating flags")
            } catch MailError.unsupportedOperation(let detail) {
                #expect(detail.contains("只读"))
            }
        }

        #expect(commands.contains(#"1 EXAMINE "INBOX""#))
        #expect(commands.contains(#"1 SELECT "INBOX""#))
    }

    @Test
    func rejectsSeenChangeWhenSelectingMailboxChangesUIDValidity() async throws {
        let commands = try await withTLSServer(fixtureArguments: ["--select-uidvalidity", "888"]) { client in
            let original = try await client.fetchInventory()
            #expect(original.uidValidity == 777)

            let service = makeService(for: client)
            do {
                try await service.setUnread(false, serverIDs: ["20"])
                Issue.record("Expected the UIDVALIDITY change to prevent updating flags")
            } catch MailError.protocolFailure(let detail) {
                #expect(detail.contains("UIDVALIDITY"))
                #expect(detail.contains("刷新收件箱"))
            }
        }

        #expect(commands.contains(#"1 EXAMINE "INBOX""#))
        #expect(commands.contains(#"1 SELECT "INBOX""#))
    }

    private func makeService(for client: IMAPClient) -> any MailServicing {
        let account = MailAccount(displayName: "IMAP fixture", email: username, host: "127.0.0.1")
        return MailService(account: account, password: "test-password") { client }
    }

    private func expectUIDCommand(_ command: String, verb: String, serverIDs: [String]) throws -> Substring {
        let fields = command.split(separator: " ", maxSplits: 4)
        try #require(fields.count == 5)
        #expect(fields[1].uppercased() == "UID")
        #expect(fields[2].uppercased() == verb)
        let ids = fields[3].split(separator: ",").map(String.init)
        #expect(ids.count == serverIDs.count)
        #expect(Set(ids) == Set(serverIDs))
        return fields[4]
    }

    @discardableResult
    private func withTLSServer(
        splitBodyResponses: Bool = false,
        fixtureArguments: [String] = [],
        credential: MailCredential = .password("test-password"),
        connectBeforeTest: Bool = true,
        allowedMutation: AllowedMutation? = nil,
        _ test: (IMAPClient) async throws -> Void
    ) async throws -> [String] {
        let fixtureDirectory = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures")
        let serverScript = fixtureDirectory.appendingPathComponent("fake_imap_server.py")
        #expect(FileManager.default.fileExists(atPath: serverScript.path))

        let temporary = FileManager.default.temporaryDirectory
            .appendingPathComponent("QingMailTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let certificate = temporary.appendingPathComponent("cert.pem")
        let key = temporary.appendingPathComponent("key.pem")
        let log = temporary.appendingPathComponent("commands.log")

        try run(
            "/opt/homebrew/bin/openssl",
            [
                "req", "-x509", "-newkey", "rsa:2048", "-nodes",
                "-keyout", key.path,
                "-out", certificate.path,
                "-days", "1",
                "-subj", "/CN=localhost",
                "-addext", "subjectAltName=DNS:localhost,IP:127.0.0.1"
            ]
        )

        let server = Process()
        server.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/python3")
        server.arguments = [
            serverScript.path,
            "0",
            certificate.path,
            key.path,
            "--command-log", log.path
        ] + fixtureArguments
        if splitBodyResponses {
            server.arguments?.append("--split-body-responses")
        }
        let output = Pipe()
        server.standardOutput = output
        server.standardError = output
        let (serverExit, signalExit) = AsyncStream<Void>.makeStream()
        server.terminationHandler = { _ in signalExit.finish() }
        try server.run()
        defer {
            if server.isRunning {
                server.terminate()
            }
        }

        var readiness = Data()
        while !readiness.contains(10) {
            guard let byte = try output.fileHandleForReading.read(upToCount: 1), !byte.isEmpty else {
                break
            }
            readiness.append(byte)
        }
        let readinessText = String(decoding: readiness, as: UTF8.self)
        try #require(readinessText.hasPrefix("PORT "), "Fixture output: \(readinessText)")
        let port = try #require(Int(readinessText.dropFirst(5).trimmingCharacters(in: .whitespacesAndNewlines)))

        let client = IMAPClient(
            host: "127.0.0.1",
            port: port,
            username: username,
            credential: credential,
            verifyTLS: false
        )
        let testResult: Result<Void, Error>
        do {
            if connectBeforeTest {
                try await client.connectAndLogin()
            }
            try await test(client)
            testResult = .success(())
        } catch {
            testResult = .failure(error)
        }
        await client.logout()
        if server.isRunning {
            server.terminate()
        }
        var serverExitIterator = serverExit.makeAsyncIterator()
        _ = await serverExitIterator.next()

        let transcript = try String(contentsOf: log, encoding: .utf8)
        let commands = transcript.split(whereSeparator: \.isNewline).map(String.init)
        let unexpectedMutations = commands.compactMap(commandVerb).filter { verb in
            ["STORE", "MOVE", "COPY", "EXPUNGE", "CLOSE"].contains(verb) && verb != allowedMutation?.rawValue
        }
        let logContainsPassword = transcript.contains("test-password")
        #expect(unexpectedMutations.isEmpty, "IMAP attempted an operation outside the requested mutation")
        #expect(!logContainsPassword, "IMAP transcript retained the synthetic password")
        try testResult.get()
        return commands
    }

    private func commandVerb(_ command: String) -> String? {
        let words = command.uppercased().split(separator: " ").dropFirst()
        return (words.first == "UID" ? words.dropFirst().first : words.first).map(String.init)
    }

    private func run(_ executable: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
    }
}
