import Foundation
import Testing
@testable import QingMail

struct POP3IntegrationTests {
    private let username = "reader@example.test"
    private let password = UUID().uuidString
    private let targetID = "target:uid-42"

    @Test(arguments: [true, false])
    func authenticatesWithXOAUTH2(_ acceptsToken: Bool) async throws {
        let oauth = OAuthFixtureCredentials(username: username, acceptsToken: acceptsToken)
        let commands = try await withTLSServer(
            oauthFixtureToken: oauth.serverToken,
            credential: .oauthAccessToken(oauth.clientToken)
        ) { client in
            if acceptsToken {
                let inbox = try await client.fetchInbox(limit: 10)
                #expect(Set(inbox.map(\.serverID)) == ["other-uid", targetID])
                let body = try await client.fetchMessage(serverID: targetID)
                #expect(MIMEParser.parseMessage(body).plain == "中文正文\n.\n.起始点\n..两个点")
            } else {
                await oauth.expectRejected { try await client.connectAndLogin() }
            }
        }

        try oauth.requireRedacted(commands)
        #expect(Array(commands.prefix(3)) == ["1 CAPA", "1 AUTH XOAUTH2", "1 <redacted>"])
        #expect(!commands.contains("1 USER"))
        #expect(!commands.contains("1 PASS"))
        #expect(commands.contains("1 STAT") == acceptsToken)
    }

    @Test
    func retrievesMIMEByStableUIDLWhenMessageNumbersChange() async throws {
        let commands = try await withTLSServer { client in
            let inbox = try await client.fetchInbox(limit: 120)
            #expect(Set(inbox.map(\.serverID)) == ["other-uid", targetID])
            let target = try #require(inbox.first { $0.serverID == targetID })
            let headers = HeaderDecoder.fields(from: target.headerData)
            #expect(headers["subject"].map(HeaderDecoder.decode) == "中文主题")

            let first = try await client.fetchMessage(serverID: target.serverID)
            #expect(first.count == target.size)
            let body = MIMEParser.parseMessage(first)
            #expect(body.plain == "中文正文\n.\n.起始点\n..两个点")
            #expect(body.attachments.count == 1)
            let attachment = try #require(body.attachments.first)
            #expect(attachment.filename == "sample.bin")
            #expect(attachment.contentType == "application/octet-stream")
            #expect(attachment.data == Data([0x00, 0x7f, 0x80, 0xff]))

            await client.logout()
            let reopened = try await client.fetchMessage(serverID: target.serverID)
            #expect(reopened == first)
        }

        #expect(Array(commands.prefix(2)) == ["1 USER", "1 PASS"])
        #expect(commands.contains("1 STAT"))
        #expect(commands.contains("1 UIDL"))
        #expect(commands.contains("1 LIST"))
        #expect(commands.contains("1 TOP 1 0"))
        #expect(commands.contains("1 TOP 2 0"))
        #expect(commands.contains("2 UIDL"))
        #expect(commands.filter { $0.contains(" RETR ") } == ["1 RETR 2", "2 RETR 1"])
        #expect(commands.contains("1 QUIT"))
        #expect(commands.contains("2 QUIT"))
    }

    @Test
    func limitsInboxToLatest120WithoutDownloadingBodies() async throws {
        let commands = try await withTLSServer(mode: "bulk") { client in
            let inbox = try await client.fetchInbox(limit: 120)
            #expect(inbox.count == 120)
            #expect(Set(inbox.map(\.serverID)) == Set((3...122).map { "bulk-\($0)" }))
        }

        let headerReads = commands.filter { $0.hasPrefix("1 TOP ") }
        #expect(headerReads.count == 120)
        #expect(Set(headerReads) == Set((3...122).map { "1 TOP \($0) 0" }))
        #expect(!commands.contains { $0.contains(" RETR ") })
    }

    @Test
    func deduplicatesIdenticalCopiesWithTheSameUIDL() async throws {
        _ = try await withTLSServer(mode: "duplicate-uidl") { client in
            let inbox = try await client.fetchInbox(limit: 120)
            #expect(inbox.map(\.serverID).sorted() == ["other-uid", targetID])
        }
    }

    @Test(arguments: ["UIDL", "TOP"])
    func reportsMissingRequiredExtensions(_ command: String) async throws {
        let commands = try await withTLSServer(mode: "no-\(command.lowercased())") { client in
            do {
                _ = try await client.fetchInbox(limit: 120)
                Issue.record("Expected an error naming unsupported \(command)")
            } catch let error as MailError {
                guard case .protocolFailure(let details) = error else {
                    Issue.record("Expected a protocol failure identifying \(command)")
                    return
                }
                #expect(details.contains("不支持 \(command)"))
            }
        }
        #expect(commands.contains { $0 == "1 \(command)" || $0.hasPrefix("1 \(command) ") })
        #expect(!commands.contains { $0.contains(" RETR ") })
    }

    @Test
    func keepsPasswordOutOfAuthenticationError() async throws {
        let commands = try await withTLSServer(mode: "reject-auth") { client in
            do {
                try await client.connectAndLogin()
                Issue.record("Expected authentication to fail")
            } catch {
                let description = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                let exposesPassword = description.contains(password) || String(reflecting: error).contains(password)
                #expect(!exposesPassword, "Authentication error retained the synthetic password")
            }
        }
        #expect(Array(commands.prefix(2)) == ["1 USER", "1 PASS"])
        #expect(!commands.contains("1 STAT"))
    }

    @Test
    func readsAllBulkInventoryHeadersWithoutDuplicates() async throws {
        let commands = try await withTLSServer(mode: "bulk-250") { client in
            let inventory = try await client.fetchInventory()
            #expect(inventory.uidValidity == nil)
            #expect(inventory.entries == (1...250).map { MailInventoryEntry(serverID: "bulk-\($0)", ordinal: $0) })

            for range in [131...250, 11...130, 1...10] {
                let ids = range.map { "bulk-\($0)" }
                let headers = try await client.fetchHeaders(serverIDs: ids)
                #expect(headers.map(\.serverID) == ids)
                let subjects = headers.map { HeaderDecoder.fields(from: $0.headerData)["subject"] ?? "" }
                #expect(subjects == range.map { "Mail \($0)" })
            }
        }

        #expect(commands.contains("1 UIDL"))
        let reads = commands.filter { $0.hasPrefix("1 TOP ") }
        #expect(reads.count == 250)
        #expect(Set(reads) == Set((1...250).map { "1 TOP \($0) 0" }))
        #expect(!commands.contains { $0.contains(" RETR ") })
    }

    @Test
    func readsSameUIDLAfterDeletionAndRenumbering() async throws {
        let commands = try await withTLSServer(mode: "delete-reorder") { client in
            let initial = try await client.fetchInventory()
            #expect(initial.entries.count == 250)
            #expect(initial.entries.first { $0.serverID == "bulk-120" }?.ordinal == 120)
            let firstBody = try await client.fetchMessage(serverID: "bulk-120")
            #expect(MIMEParser.parseMessage(firstBody).plain == "Body 120")

            await client.logout()
            let updated = try await client.fetchInventory()
            #expect(updated.entries.count == 247)
            let retainedIDs = Set(initial.entries.map(\.serverID)).subtracting(["bulk-2", "bulk-121", "bulk-250"])
            #expect(Set(updated.entries.map(\.serverID)) == retainedIDs)
            #expect(updated.entries.first { $0.serverID == "bulk-120" }?.ordinal == 129)

            let reopened = try await client.fetchMessage(serverID: "bulk-120")
            #expect(reopened == firstBody)
        }

        #expect(commands.filter { $0.contains(" RETR ") } == ["1 RETR 120", "2 RETR 129"])
        #expect(commands.contains("2 UIDL"))
    }

    @Test
    func rejectsServerFlagAndTrashOperationsWithoutDeletingPOP3Mail() async throws {
        _ = try await withTLSServer { client in
            let account = MailAccount(
                displayName: "POP3 fixture", email: username, mailProtocol: .pop3, host: "127.0.0.1"
            )
            let service: any MailServicing = MailService(account: account, password: password) { client }
            let serverIDs = [targetID, "other-uid"]
            let expected = Set(serverIDs)
            let original = try await service.loadInbox(limit: 10)
            #expect(Set(original.map(\.serverID)) == expected)

            let operations: [(String, () async throws -> Void)] = [
                ("已读状态", { try await service.setUnread(false, serverIDs: serverIDs) }),
                ("废纸篓", { try await service.moveToTrash(serverIDs: serverIDs) }),
                ("邮件状态", { _ = try await service.refreshFlags(serverIDs: serverIDs) })
            ]
            for (operation, perform) in operations {
                do {
                    try await perform()
                    Issue.record("Expected POP3 to reject \(operation)")
                } catch MailError.unsupportedOperation(let reason) {
                    #expect(reason.contains("POP3"))
                    #expect(reason.contains(operation))
                } catch {
                    Issue.record("Expected an unsupported-operation error for \(operation), received \(error)")
                }
            }
            let remaining = try await service.loadInbox(limit: 10)
            #expect(Set(remaining.map(\.serverID)) == expected)
            await service.close()
        }
    }

    private func withTLSServer(
        mode: String = "normal",
        oauthFixtureToken: String? = nil,
        credential: MailCredential? = nil,
        _ test: (POP3Client) async throws -> Void
    ) async throws -> [String] {
        let fixture = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/fake_pop3_server.py")
        let temporary = FileManager.default.temporaryDirectory
            .appendingPathComponent("QingMailPOP3Tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }

        let server = Process()
        let output = Pipe()
        var environment = ProcessInfo.processInfo.environment
        environment["QINGMAIL_POP3_FIXTURE_PASSWORD"] = password
        environment["QINGMAIL_POP3_OAUTH_TOKEN"] = oauthFixtureToken
        server.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        server.arguments = ["python3", fixture.path, temporary.path, mode]
        server.environment = environment
        server.standardOutput = output
        try server.run()
        defer {
            if server.isRunning { server.terminate() }
            server.waitUntilExit()
        }

        var readiness = Data()
        while readiness.last != 10,
              let byte = try output.fileHandleForReading.read(upToCount: 1),
              !byte.isEmpty {
            readiness.append(byte)
        }
        let line = String(decoding: readiness, as: UTF8.self).trimmingCharacters(in: .newlines)
        try #require(line.hasPrefix("PORT "), "POP3 TLS fixture did not announce a port")
        let port = try #require(Int(line.dropFirst(5)))
        let client = POP3Client(
            host: "127.0.0.1", port: port, username: username,
            credential: credential ?? .password(password), verifyTLS: false
        )
        do {
            try await test(client)
        } catch {
            await client.logout()
            throw error
        }
        await client.logout()

        let log = try String(contentsOf: temporary.appendingPathComponent("commands.log"), encoding: .utf8)
        let commands = log.split(whereSeparator: \.isNewline).map(String.init)
        let logContainsPassword = log.contains(password)
        let attemptedDeletion = commands.contains {
            $0.split(separator: " ").dropFirst().first?.uppercased() == "DELE"
        }
        #expect(!logContainsPassword, "POP3 wire transcript retained the synthetic password")
        #expect(!attemptedDeletion, "Read-only POP3 client attempted DELE")
        return commands
    }
}
