import Foundation
import Testing
import os

@testable import QingMail

@Suite(.timeLimit(.minutes(1)))
struct MicrosoftOAuthTokenServiceTests {
    private let account = MailAccount(
        displayName: "Test inbox",
        email: "test-reader@outlook.com",
        authentication: .microsoftOAuth2,
        host: "outlook.office365.com"
    )
    private let configuration = MicrosoftOAuthConfiguration(clientID: "test-client-id")
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let storage = MemoryOAuthTokenStorage()
    private let nonce = "fixture-nonce"

    @Test
    func sharesOneRefreshBetweenOverlappingRequests() async throws {
        let scope = configuration.scope(for: account.mailProtocol)
        storage.save(
            StoredMicrosoftOAuthToken(refreshToken: "initial-refresh", scope: scope), for: account.id)
        let gate = PendingTokenResponse()
        defer { gate.release() }
        let response = try tokenResponse(accessToken: "shared-access")
        let http = OAuthTokenEndpoint(responses: [response, response], gate: gate)
        let (clockReads, recordClockRead) = AsyncStream<Void>.makeStream()
        let now = self.now
        let service = makeService(http) {
            recordClockRead.yield(())
            return now
        }

        let first = Task { try await service.accessToken(for: account, forceRefresh: false) }
        var requests = gate.requestStarted.makeAsyncIterator()
        try #require(await requests.next() != nil)

        var reads = clockReads.makeAsyncIterator()
        try #require(await reads.next() != nil)
        let second = Task { try await service.accessToken(for: account, forceRefresh: true) }
        try #require(await reads.next() != nil)
        // The actor can process this only after the second caller has reached suspension.
        _ = try await service.storedToken(for: account.id)
        gate.release()

        let results = try await [first.value, second.value]
        let bothReceivedRefreshedAccess = results == ["shared-access", "shared-access"]
        #expect(bothReceivedRefreshedAccess)
        #expect(await http.requestCount == 1)
    }

    @Test
    func refreshesAtFiveMinutesAndPersistsTheRotatedToken() async throws {
        let scope = configuration.scope(for: account.mailProtocol)
        let clock = OSAllocatedUnfairLock(initialState: now)
        let http = OAuthTokenEndpoint(responses: [
            try tokenResponse(accessToken: "refreshed-access", refreshToken: "rotated-refresh"),
            try tokenResponse(accessToken: "reopened-access"),
        ])
        let service = makeService(http) { clock.withLock { $0 } }
        try await service.saveAuthorization(
            cachedAuthorization(scope: scope, remaining: 301),
            for: account.id
        )

        let cached = try await service.accessToken(for: account, forceRefresh: false)
        let reusedCachedAccess = cached == "cached-access"
        #expect(reusedCachedAccess, "Expected reuse with 301 seconds remaining")
        #expect(await http.requestCount == 0)

        clock.withLock { $0 += 1 }
        let refreshed = try await service.accessToken(for: account, forceRefresh: false)
        let fetchedNewAccess = refreshed == "refreshed-access"
        #expect(fetchedNewAccess, "Expected refresh with 300 seconds remaining")
        #expect(await http.requestCount == 1)
        let storedRotation = storage.load(for: account.id)?.refreshToken == "rotated-refresh"
        #expect(storedRotation)

        let reopened = makeService(http) { clock.withLock { $0 } }
        let reopenedAccess = try await reopened.accessToken(for: account, forceRefresh: false)
        let reopenedRefreshedAccess = reopenedAccess == "reopened-access"
        #expect(reopenedRefreshedAccess)
        let submittedRotatedToken = await http.usedFormFields([
            ["grant_type": "refresh_token", "refresh_token": "initial-refresh"],
            ["grant_type": "refresh_token", "refresh_token": "rotated-refresh"],
        ])
        #expect(submittedRotatedToken)
        let keptRotation = storage.load(for: account.id)?.refreshToken == "rotated-refresh"
        #expect(keptRotation, "Expected the existing refresh token to survive a response with no rotation")
    }

    @Test
    func formEncodesTheAuthorizationCodeAndRefreshToken() async throws {
        let code = "code+value & more=characters"
        let refreshToken = "refresh+value & more=characters"
        let scope = configuration.scope(for: account.mailProtocol)
        let http = OAuthTokenEndpoint(responses: [
            try authorizationResponse(accessToken: "first-access", refreshToken: refreshToken),
            try tokenResponse(accessToken: "new-access"),
        ])
        let service = makeService(http)
        let authorization = try await service.exchangeAuthorizationCode(
            code: code, codeVerifier: "fixture-verifier", nonce: nonce, scope: scope
        )
        try await service.saveAuthorization(authorization, for: account.id)
        _ = try await service.accessToken(for: account, forceRefresh: true)

        let receivedOriginalValues = await http.usedFormFields([
            ["grant_type": "authorization_code", "code": code],
            ["grant_type": "refresh_token", "refresh_token": refreshToken],
        ])
        #expect(
            receivedOriginalValues,
            "Form decoding should preserve a literal plus, ampersand, equals sign and space")
    }

    @Test
    func reusesAccessWhenReturnedScopeOmitsOfflineAccess() async throws {
        let requestedScope = configuration.scope(for: account.mailProtocol)
        let grantedScope = requestedScope.replacingOccurrences(of: "offline_access ", with: "")
        let initial = try authorizationResponse(
            accessToken: "cached-access",
            refreshToken: "initial-refresh",
            scope: grantedScope
        )
        let response = try tokenResponse(accessToken: "refreshed-access", scope: grantedScope)
        let http = OAuthTokenEndpoint(responses: [initial, response, response, response])
        let service = makeService(http)
        let authorization = try await service.exchangeAuthorizationCode(
            code: "fixture-code", codeVerifier: "fixture-verifier", nonce: nonce, scope: requestedScope
        )
        try await service.saveAuthorization(authorization, for: account.id)

        let cached = try await service.accessToken(for: account, forceRefresh: false)
        let reusedInitialAccess = cached == "cached-access"
        #expect(reusedInitialAccess, "The initial access token should be reusable for the granted mail scope")
        let requestsAfterCachedAccess = await http.requestCount
        #expect(requestsAfterCachedAccess == 1)

        let refreshed = try await service.accessToken(for: account, forceRefresh: true)
        let cachedAfterRefresh = try await service.accessToken(for: account, forceRefresh: false)
        let reusedRefreshedAccess = refreshed == "refreshed-access" && cachedAfterRefresh == refreshed
        #expect(reusedRefreshedAccess)
        let requestsAfterRefresh = await http.requestCount
        #expect(requestsAfterRefresh == 2)
    }

    @Test
    func deletesTokensWithoutAllowingAnInFlightRefreshToRestoreThem() async throws {
        let scope = configuration.scope(for: account.mailProtocol)
        let gate = PendingTokenResponse()
        defer { gate.release() }
        let response = try tokenResponse(accessToken: "late-access", refreshToken: "late-refresh")
        let http = OAuthTokenEndpoint(responses: [response], gate: gate)
        let service = makeService(http)
        try await service.saveAuthorization(
            cachedAuthorization(scope: scope, remaining: 3_600),
            for: account.id
        )

        let refresh = Task { try await service.accessToken(for: account, forceRefresh: true) }
        var requests = gate.requestStarted.makeAsyncIterator()
        try #require(await requests.next() != nil)
        await service.deleteTokens(for: account.id)
        let clearedStorage = storage.load(for: account.id) == nil
        #expect(clearedStorage)
        gate.release()

        do {
            _ = try await refresh.value
            Issue.record("The cancelled refresh returned an access token after deletion")
        } catch is CancellationError {
        } catch {
            Issue.record("Expected deletion to cancel the refresh")
        }
        let storageRemainedEmpty = storage.load(for: account.id) == nil
        #expect(storageRemainedEmpty, "A late response restored the deleted refresh token")
        await #expect(throws: MicrosoftOAuthError.reauthorizationRequired) {
            _ = try await service.accessToken(for: account, forceRefresh: false)
        }
        #expect(await http.requestCount == 1)
    }

    private func makeService(
        _ http: OAuthTokenEndpoint,
        clock: (@Sendable () -> Date)? = nil
    ) -> MicrosoftOAuthTokenService {
        let fixedDate = now
        return MicrosoftOAuthTokenService(
            configuration: configuration,
            storage: storage,
            httpClient: http,
            now: clock ?? { fixedDate }
        )
    }

    private func cachedAuthorization(scope: String, remaining: TimeInterval) -> MicrosoftOAuthAuthorization {
        MicrosoftOAuthAuthorization(
            accessToken: "cached-access",
            refreshToken: "initial-refresh",
            expiresAt: now.addingTimeInterval(remaining),
            scope: scope
        )
    }

    private func authorizationResponse(
        accessToken: String,
        refreshToken: String,
        scope: String? = nil
    ) throws -> Data {
        let nonceJSON = try JSONSerialization.data(withJSONObject: ["nonce": nonce])
        let body = nonceJSON.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return try tokenResponse(
            accessToken: accessToken, refreshToken: refreshToken, scope: scope, idToken: "e30.\(body).c2ln"
        )
    }

    private func tokenResponse(
        accessToken: String,
        refreshToken: String? = nil,
        scope: String? = nil,
        idToken: String? = nil
    ) throws -> Data {
        var fields: [String: Any] = ["access_token": accessToken, "expires_in": 3_600]
        fields["refresh_token"] = refreshToken
        fields["scope"] = scope
        fields["id_token"] = idToken
        return try JSONSerialization.data(withJSONObject: fields)
    }
}

private struct MemoryOAuthTokenStorage: MicrosoftOAuthTokenStorage {
    private let tokens = OSAllocatedUnfairLock(initialState: [UUID: StoredMicrosoftOAuthToken]())

    func load(for accountID: UUID) -> StoredMicrosoftOAuthToken? {
        tokens.withLock { $0[accountID] }
    }

    func save(_ token: StoredMicrosoftOAuthToken, for accountID: UUID) {
        tokens.withLock { $0[accountID] = token }
    }

    func delete(for accountID: UUID) {
        tokens.withLock { $0[accountID] = nil }
    }
}

private struct PendingTokenResponse: Sendable {
    let requestStarted: AsyncStream<Void>
    private let signalRequestStarted: AsyncStream<Void>.Continuation
    private let allowResponse: AsyncStream<Void>.Continuation
    private let responseGate: Task<Void, Never>

    init() {
        (requestStarted, signalRequestStarted) = AsyncStream<Void>.makeStream()
        let (release, allowResponse) = AsyncStream<Void>.makeStream()
        self.allowResponse = allowResponse
        // The injected HTTP response can still arrive after its caller is cancelled.
        responseGate = Task {
            var signals = release.makeAsyncIterator()
            _ = await signals.next()
        }
    }

    func waitForRelease() async {
        signalRequestStarted.yield(())
        await responseGate.value
    }

    func release() {
        allowResponse.finish()
    }
}

private actor OAuthTokenEndpoint: MicrosoftOAuthHTTPClient {
    private let responses: [Data]
    private let gate: PendingTokenResponse?
    private var requests: [URLRequest] = []
    var requestCount: Int { requests.count }

    init(responses: [Data], gate: PendingTokenResponse? = nil) {
        self.responses = responses
        self.gate = gate
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let index = requests.count
        requests.append(request)
        if index == 0 {
            await gate?.waitForRelease()
        }
        guard responses.indices.contains(index),
            let url = request.url,
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
        else {
            throw URLError(.badServerResponse)
        }
        return (responses[index], response)
    }

    func usedFormFields(_ expected: [[String: String]]) -> Bool {
        requests.count == expected.count
            && zip(requests, expected).allSatisfy { request, fields in
                guard request.httpMethod == "POST",
                    request.value(forHTTPHeaderField: "Content-Type")?.hasPrefix(
                        "application/x-www-form-urlencoded") == true,
                    let body = request.httpBody,
                    let decoded = decodeForm(String(decoding: body, as: UTF8.self))
                else {
                    return false
                }
                return fields.allSatisfy { decoded[$0.key] == $0.value }
            }
    }

    private func decodeForm(_ body: String) -> [String: String]? {
        var decoded: [String: String] = [:]
        for pair in body.split(separator: "&") {
            let field = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard field.count == 2,
                let key = field[0].replacingOccurrences(of: "+", with: " ").removingPercentEncoding,
                let value = field[1].replacingOccurrences(of: "+", with: " ").removingPercentEncoding
            else {
                return nil
            }
            decoded[key] = value
        }
        return decoded
    }
}
