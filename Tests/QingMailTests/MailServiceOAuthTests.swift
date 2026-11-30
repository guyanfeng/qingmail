import Foundation
import Testing

@testable import QingMail

struct MailServiceOAuthTests {
    private let rejectedLogin = MailError.authentication("Fixture rejected login")

    @Test
    func refreshesOAuthAndRetriesWhenLoginRejectsTheToken() async throws {
        let (service, probe) = makeService(failures: [rejectedLogin])

        try await service.verifyConnection()

        #expect(await probe.refreshRequests == [false, true])
        let retriedWithNewToken = await probe.usedCredentials([
            .oauthAccessToken("initial-access"),
            .oauthAccessToken("refreshed-access"),
        ])
        #expect(retriedWithNewToken)
    }

    @Test
    func stopsAfterOneFailedOAuthRefreshAttempt() async {
        let (service, probe) = makeService(failures: [rejectedLogin, rejectedLogin])

        await expectAuthenticationFailure(service, containing: "重新授权")

        #expect(await probe.refreshRequests == [false, true])
        #expect(await probe.loginCount == 2)
    }

    @Test
    func doesNotRetryPasswordAuthenticationFailure() async {
        let (service, probe) = makeService(
            authentication: .password,
            host: "mail.example.test",
            port: 1993,
            failures: [rejectedLogin]
        )

        await expectAuthenticationFailure(service, containing: "密码或授权码不正确")

        #expect(await probe.refreshRequests == [false])
        #expect(await probe.loginCount == 1)
    }

    @Test(arguments: [false, true], MailAuthentication.allCases)
    func retriesTransportFailureThenRefreshesOnlyOAuth(_ timesOut: Bool, _ authentication: MailAuthentication)
        async throws
    {
        let transportFailure = timesOut ? MailError.timedOut : .connection("Fixture connection failed")
        let (service, probe) = makeService(
            authentication: authentication,
            failures: [transportFailure, rejectedLogin]
        )

        if authentication == .password {
            await expectAuthenticationFailure(service, containing: "密码或授权码不正确")
            #expect(await probe.refreshRequests == [false, false])
            #expect(await probe.loginCount == 2)
        } else {
            try await service.verifyConnection()
            #expect(await probe.refreshRequests == [false, false, true])
            let retriedWithNewToken = await probe.usedCredentials([
                .oauthAccessToken("initial-access"),
                .oauthAccessToken("initial-access"),
                .oauthAccessToken("refreshed-access"),
            ])
            #expect(retriedWithNewToken)
        }
    }

    @Test(arguments: MailProtocol.allCases, [false, true])
    func rejectsInvalidOAuthEndpointBeforeConnecting(_ mailProtocol: MailProtocol, _ wrongHost: Bool) async {
        let host = wrongHost ? "outlook.office365.com.example.test" : "outlook.office365.com"
        let wrongPort = mailProtocol == .imap ? 995 : 993
        let (service, probe) = makeService(
            mailProtocol: mailProtocol,
            host: host,
            port: wrongHost ? mailProtocol.defaultPort : wrongPort
        )

        do {
            try await service.verifyConnection()
            Issue.record("Expected an invalid OAuth mail endpoint to be rejected")
        } catch MailError.invalidInput {
        } catch {
            Issue.record("Expected a configuration error for the invalid OAuth mail endpoint")
        }

        #expect(
            await probe.refreshRequests.isEmpty,
            "Invalid endpoints should be rejected before requesting credentials")
        #expect(await probe.loginCount == 0, "Invalid endpoints should be rejected before connecting")
    }

    private func makeService(
        authentication: MailAuthentication = .microsoftOAuth2,
        mailProtocol: MailProtocol = .imap,
        host: String = "outlook.office365.com",
        port: Int? = nil,
        failures: [MailError] = []
    ) -> (MailService, MailLoginProbe) {
        let account = MailAccount(
            displayName: "Test inbox",
            email: "fixture-reader@outlook.com",
            mailProtocol: mailProtocol,
            authentication: authentication,
            host: host,
            port: port
        )
        let probe = MailLoginProbe(failures: failures)
        let service = MailService(account: account, credentialProvider: probe) { credential in
            ScriptedMailSession(credential: credential, probe: probe)
        }
        return (service, probe)
    }

    private func expectAuthenticationFailure(_ service: MailService, containing message: String) async {
        do {
            try await service.verifyConnection()
            Issue.record("Expected the mail login to fail")
        } catch MailError.authentication(let detail) {
            let hasExpectedMessage = detail.contains(message)
            #expect(hasExpectedMessage)
        } catch {
            Issue.record("Expected a mail authentication error")
        }
    }
}

private actor MailLoginProbe: MailCredentialProviding {
    private let failures: [MailError]
    private var attempts: [MailCredential] = []
    private(set) var refreshRequests: [Bool] = []
    var loginCount: Int { attempts.count }

    init(failures: [MailError]) {
        self.failures = failures
    }

    func credential(for account: MailAccount, forceRefresh: Bool) async throws -> MailCredential {
        refreshRequests.append(forceRefresh)
        if account.authentication == .password {
            return .password("fixture-password")
        }
        return .oauthAccessToken(forceRefresh ? "refreshed-access" : "initial-access")
    }

    func login(using credential: MailCredential) throws {
        let attempt = attempts.count
        attempts.append(credential)
        if failures.indices.contains(attempt) {
            throw failures[attempt]
        }
    }

    func usedCredentials(_ expected: [MailCredential]) -> Bool {
        attempts == expected
    }
}

private actor ScriptedMailSession: MailSession {
    let credential: MailCredential
    let probe: MailLoginProbe

    init(credential: MailCredential, probe: MailLoginProbe) {
        self.credential = credential
        self.probe = probe
    }

    func connectAndLogin() async throws {
        try await probe.login(using: credential)
    }

    func fetchInventory() async throws -> MailInventory {
        MailInventory(uidValidity: nil, entries: [])
    }

    func fetchHeaders(serverIDs: [String]) async throws -> [FetchedMail] { [] }

    func fetchMessage(serverID: String) async throws -> Data {
        throw MailError.messageUnavailable("No fixture message")
    }

    func logout() async {}
}
