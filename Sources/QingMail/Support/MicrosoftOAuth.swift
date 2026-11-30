import AppKit
import AuthenticationServices
import CryptoKit
import Foundation

enum MicrosoftOAuthError: LocalizedError, Sendable, Equatable {
    case missingClientID
    case cancelled
    case unableToStartAuthorization
    case invalidAuthorizationResponse
    case authorizationFailed(String)
    case tokenExchangeFailed
    case reauthorizationRequired

    var errorDescription: String? {
        switch self {
        case .missingClientID:
            return "此版本未配置 Microsoft 登录，暂时无法使用 Microsoft 账户。"
        case .cancelled:
            return "已取消 Microsoft 登录。"
        case .unableToStartAuthorization:
            return "无法启动 Microsoft 登录。"
        case .invalidAuthorizationResponse:
            return "Microsoft 登录返回了无效响应。"
        case .authorizationFailed(let code):
            if code.isEmpty {
                return "Microsoft 登录未能完成，请重试。"
            }
            return "Microsoft 登录未能完成（\(code)），请重试。"
        case .tokenExchangeFailed:
            return "Microsoft 登录失败，无法完成授权。"
        case .reauthorizationRequired:
            return "Microsoft 登录已失效，请在设置中重新授权。"
        }
    }
}

enum MicrosoftOAuthFormEncoder {
    static func encode(_ fields: [(String, String)]) -> Data {
        let encoded = fields
            .map { "\(percentEncode($0.0))=\(percentEncode($0.1))" }
            .joined(separator: "&")
        return Data(encoded.utf8)
    }

    static func percentEncode(_ value: String) -> String {
        var result = ""
        for byte in value.utf8 {
            switch byte {
            case 0x41...0x5A, 0x61...0x7A, 0x30...0x39, 0x2D, 0x2E, 0x5F, 0x7E:
                result.append(Character(UnicodeScalar(byte)))
            default:
                result += String(format: "%%%02X", byte)
            }
        }
        return result
    }
}

struct MicrosoftOAuthConfiguration: Sendable, Equatable {
    static let authority = "https://login.microsoftonline.com/consumers/oauth2/v2.0"
    static let redirectURI = "msauth.com.michael.qingmail://auth"
    static let callbackScheme = "msauth.com.michael.qingmail"
    static let clientIDEnvironmentKey = "QINGMAIL_MICROSOFT_CLIENT_ID"
    static let clientIDInfoKey = "QingMailMicrosoftClientID"

    let clientID: String

    var authorizationEndpoint: String { "\(Self.authority)/authorize" }
    var tokenEndpoint: String { "\(Self.authority)/token" }

    init(clientID: String) {
        self.clientID = clientID
    }

    static func resolve(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        bundle: Bundle = .main
    ) throws -> MicrosoftOAuthConfiguration {
        let environmentValue = environment[clientIDEnvironmentKey]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let plistValue = (bundle.object(forInfoDictionaryKey: clientIDInfoKey) as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let clientID = [environmentValue, plistValue]
            .compactMap({ $0 })
            .first(where: { !$0.isEmpty }) else {
            throw MicrosoftOAuthError.missingClientID
        }
        return MicrosoftOAuthConfiguration(clientID: clientID)
    }

    func scope(for mailProtocol: MailProtocol) -> String {
        let mailScope = switch mailProtocol {
        case .imap:
            "https://outlook.office.com/IMAP.AccessAsUser.All"
        case .pop3:
            "https://outlook.office.com/POP.AccessAsUser.All"
        }
        return "openid profile email offline_access \(mailScope)"
    }
}

struct MicrosoftOAuthAuthorization: Sendable, Equatable {
    let accessToken: String
    let refreshToken: String
    let expiresAt: Date
    let scope: String
}

struct StoredMicrosoftOAuthToken: Codable, Sendable, Equatable {
    let refreshToken: String
    let scope: String
}

protocol MicrosoftOAuthTokenStorage: Sendable {
    func load(for accountID: UUID) throws -> StoredMicrosoftOAuthToken?
    func save(_ token: StoredMicrosoftOAuthToken, for accountID: UUID) throws
    func delete(for accountID: UUID)
}

struct KeychainMicrosoftOAuthTokenStorage: MicrosoftOAuthTokenStorage {
    func load(for accountID: UUID) throws -> StoredMicrosoftOAuthToken? {
        guard let data = KeychainStore.oauthToken(for: accountID) else {
            return nil
        }
        return try JSONDecoder().decode(StoredMicrosoftOAuthToken.self, from: data)
    }

    func save(_ token: StoredMicrosoftOAuthToken, for accountID: UUID) throws {
        let data = try JSONEncoder().encode(token)
        try KeychainStore.saveOAuthToken(data, for: accountID)
    }

    func delete(for accountID: UUID) {
        KeychainStore.deleteOAuthToken(for: accountID)
    }
}

protocol MicrosoftOAuthHTTPClient: Sendable {
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

struct URLSessionMicrosoftOAuthHTTPClient: MicrosoftOAuthHTTPClient {
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let response = response as? HTTPURLResponse else {
            throw MicrosoftOAuthError.tokenExchangeFailed
        }
        return (data, response)
    }
}

actor MicrosoftOAuthTokenService {
    nonisolated let configuration: MicrosoftOAuthConfiguration

    private let storage: any MicrosoftOAuthTokenStorage
    private let httpClient: any MicrosoftOAuthHTTPClient
    private let now: @Sendable () -> Date
    private var accessTokens: [UUID: CachedAccessToken] = [:]
    private var refreshJobs: [UUID: RefreshJob] = [:]
    private var epochs: [UUID: UInt64] = [:]

    private struct CachedAccessToken {
        let value: String
        let expiresAt: Date
        let scope: String
    }

    private struct RefreshJob {
        let id: UUID
        let task: Task<MicrosoftOAuthAuthorization, Error>
    }

    private struct TokenResponse: Decodable {
        let accessToken: String?
        let refreshToken: String?
        let expiresIn: Int?
        let scope: String?
        let idToken: String?
        let error: String?

        enum CodingKeys: String, CodingKey {
            case accessToken = "access_token"
            case refreshToken = "refresh_token"
            case expiresIn = "expires_in"
            case scope
            case idToken = "id_token"
            case error
        }
    }

    init(
        configuration: MicrosoftOAuthConfiguration,
        storage: any MicrosoftOAuthTokenStorage = KeychainMicrosoftOAuthTokenStorage(),
        httpClient: any MicrosoftOAuthHTTPClient = URLSessionMicrosoftOAuthHTTPClient(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.configuration = configuration
        self.storage = storage
        self.httpClient = httpClient
        self.now = now
    }

    func accessToken(for account: MailAccount, forceRefresh: Bool) async throws -> String {
        let scope = configuration.scope(for: account.mailProtocol)
        let currentDate = now()
        if !forceRefresh,
           let cached = accessTokens[account.id],
           cached.scope == scope,
           cached.expiresAt.timeIntervalSince(currentDate) > 300 {
            return cached.value
        }

        if let job = refreshJobs[account.id] {
            return try await job.task.value.accessToken
        }
        guard let stored = try loadStoredToken(for: account.id) else {
            throw MicrosoftOAuthError.reauthorizationRequired
        }

        let epoch = epochs[account.id, default: 0]
        let jobID = UUID()
        let task = Task {
            try await self.refresh(
                account: account,
                stored: stored,
                scope: scope,
                epoch: epoch
            )
        }
        refreshJobs[account.id] = RefreshJob(id: jobID, task: task)
        do {
            let authorization = try await task.value
            if refreshJobs[account.id]?.id == jobID {
                refreshJobs[account.id] = nil
            }
            return authorization.accessToken
        } catch {
            if refreshJobs[account.id]?.id == jobID {
                refreshJobs[account.id] = nil
            }
            throw error
        }
    }

    func exchangeAuthorizationCode(
        code: String,
        codeVerifier: String,
        nonce: String,
        scope: String
    ) async throws -> MicrosoftOAuthAuthorization {
        let response = try await performTokenRequest([
            ("client_id", configuration.clientID),
            ("grant_type", "authorization_code"),
            ("code", code),
            ("redirect_uri", MicrosoftOAuthConfiguration.redirectURI),
            ("code_verifier", codeVerifier),
            ("scope", scope)
        ])
        guard response.error == nil,
              let accessToken = response.accessToken,
              let refreshToken = response.refreshToken,
              !accessToken.isEmpty,
              !refreshToken.isEmpty,
              let idToken = response.idToken,
              nonceFromIDToken(idToken) == nonce else {
            throw MicrosoftOAuthError.tokenExchangeFailed
        }
        return MicrosoftOAuthAuthorization(
            accessToken: accessToken,
            refreshToken: refreshToken,
            expiresAt: now().addingTimeInterval(TimeInterval(response.expiresIn ?? 3_600)),
            scope: scope
        )
    }

    func saveAuthorization(
        _ authorization: MicrosoftOAuthAuthorization,
        for accountID: UUID
    ) throws {
        invalidateRefresh(for: accountID)
        do {
            try storage.save(
                StoredMicrosoftOAuthToken(
                    refreshToken: authorization.refreshToken,
                    scope: authorization.scope
                ),
                for: accountID
            )
        } catch {
            throw MicrosoftOAuthError.tokenExchangeFailed
        }
        accessTokens[accountID] = CachedAccessToken(
            value: authorization.accessToken,
            expiresAt: authorization.expiresAt,
            scope: authorization.scope
        )
    }

    func storedToken(for accountID: UUID) throws -> StoredMicrosoftOAuthToken? {
        try loadStoredToken(for: accountID)
    }

    func restoreStoredToken(
        _ token: StoredMicrosoftOAuthToken?,
        for accountID: UUID
    ) throws {
        invalidateRefresh(for: accountID)
        if let token {
            do {
                try storage.save(token, for: accountID)
            } catch {
                throw MicrosoftOAuthError.tokenExchangeFailed
            }
        } else {
            storage.delete(for: accountID)
        }
    }

    func deleteTokens(for accountID: UUID) {
        invalidateRefresh(for: accountID)
        storage.delete(for: accountID)
    }

    private func refresh(
        account: MailAccount,
        stored: StoredMicrosoftOAuthToken,
        scope: String,
        epoch: UInt64
    ) async throws -> MicrosoftOAuthAuthorization {
        let response = try await performTokenRequest([
            ("client_id", configuration.clientID),
            ("grant_type", "refresh_token"),
            ("refresh_token", stored.refreshToken),
            ("scope", scope)
        ])
        try Task.checkCancellation()
        guard epochs[account.id, default: 0] == epoch else {
            throw CancellationError()
        }
        guard response.error == nil,
              let accessToken = response.accessToken,
              !accessToken.isEmpty else {
            throw MicrosoftOAuthError.reauthorizationRequired
        }
        let refreshToken: String
        if let rotatedRefreshToken = response.refreshToken, !rotatedRefreshToken.isEmpty {
            refreshToken = rotatedRefreshToken
        } else {
            refreshToken = stored.refreshToken
        }
        let authorization = MicrosoftOAuthAuthorization(
            accessToken: accessToken,
            refreshToken: refreshToken,
            expiresAt: now().addingTimeInterval(TimeInterval(response.expiresIn ?? 3_600)),
            scope: scope
        )
        do {
            try storage.save(
                StoredMicrosoftOAuthToken(
                    refreshToken: authorization.refreshToken,
                    scope: authorization.scope
                ),
                for: account.id
            )
        } catch {
            throw MicrosoftOAuthError.tokenExchangeFailed
        }
        guard epochs[account.id, default: 0] == epoch else {
            throw CancellationError()
        }
        accessTokens[account.id] = CachedAccessToken(
            value: authorization.accessToken,
            expiresAt: authorization.expiresAt,
            scope: authorization.scope
        )
        return authorization
    }

    private func performTokenRequest(
        _ fields: [(String, String)]
    ) async throws -> TokenResponse {
        guard let url = URL(string: configuration.tokenEndpoint) else {
            throw MicrosoftOAuthError.tokenExchangeFailed
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue(
            "application/x-www-form-urlencoded",
            forHTTPHeaderField: "Content-Type"
        )
        request.httpBody = MicrosoftOAuthFormEncoder.encode(fields)

        do {
            let (data, response) = try await httpClient.data(for: request)
            if !(200..<300).contains(response.statusCode) {
                if [400, 401].contains(response.statusCode),
                   let tokenError = try? JSONDecoder().decode(TokenResponse.self, from: data) {
                    return tokenError
                }
                throw MicrosoftOAuthError.tokenExchangeFailed
            }
            return try JSONDecoder().decode(TokenResponse.self, from: data)
        } catch let error as MicrosoftOAuthError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if Task.isCancelled {
                throw CancellationError()
            }
            throw MicrosoftOAuthError.tokenExchangeFailed
        }
    }

    private func loadStoredToken(for accountID: UUID) throws -> StoredMicrosoftOAuthToken? {
        do {
            return try storage.load(for: accountID)
        } catch {
            throw MicrosoftOAuthError.reauthorizationRequired
        }
    }

    private func invalidateRefresh(for accountID: UUID) {
        epochs[accountID, default: 0] &+= 1
        refreshJobs.removeValue(forKey: accountID)?.task.cancel()
        accessTokens.removeValue(forKey: accountID)
    }

    private func nonceFromIDToken(_ token: String) -> String? {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 2,
              let data = Self.base64URLDecode(String(parts[1])),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return object["nonce"] as? String
    }

    private static func base64URLDecode(_ value: String) -> Data? {
        var base64 = value
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let padding = (4 - base64.count % 4) % 4
        base64.append(String(repeating: "=", count: padding))
        return Data(base64Encoded: base64)
    }
}

@MainActor
final class MicrosoftOAuthAuthorizer: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?
    private var continuation: CheckedContinuation<URL, Error>?
    private var generation = UUID()

    func authorize(
        account: MailAccount,
        service: MicrosoftOAuthTokenService
    ) async throws -> MicrosoftOAuthAuthorization {
        cancel()
        let configuration = service.configuration
        let codeVerifier = MicrosoftOAuthPKCE.verifier()
        let challenge = MicrosoftOAuthPKCE.challenge(for: codeVerifier)
        let state = MicrosoftOAuthPKCE.randomValue()
        let nonce = MicrosoftOAuthPKCE.randomValue()
        let scope = configuration.scope(for: account.mailProtocol)

        guard var components = URLComponents(string: configuration.authorizationEndpoint) else {
            throw MicrosoftOAuthError.invalidAuthorizationResponse
        }
        components.queryItems = [
            URLQueryItem(name: "client_id", value: configuration.clientID),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "redirect_uri", value: MicrosoftOAuthConfiguration.redirectURI),
            URLQueryItem(name: "response_mode", value: "query"),
            URLQueryItem(name: "scope", value: scope),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "nonce", value: nonce),
            URLQueryItem(name: "prompt", value: "select_account"),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256")
        ]
        guard let url = components.url else {
            throw MicrosoftOAuthError.invalidAuthorizationResponse
        }

        let callback = try await authorizeURL(
            url,
            callbackScheme: MicrosoftOAuthConfiguration.callbackScheme
        )
        guard let query = URLComponents(
            url: callback,
            resolvingAgainstBaseURL: false
        )?.queryItems else {
            throw MicrosoftOAuthError.invalidAuthorizationResponse
        }
        let values: [String: String] = Dictionary(
            query.map { ($0.name, $0.value ?? "") },
            uniquingKeysWith: { first, _ in first }
        )
        if let error = values["error"] {
            if error == "access_denied" {
                throw MicrosoftOAuthError.cancelled
            }
            throw MicrosoftOAuthError.authorizationFailed(error)
        }
        guard values["state"] == state, let code = values["code"], !code.isEmpty else {
            throw MicrosoftOAuthError.invalidAuthorizationResponse
        }
        return try await service.exchangeAuthorizationCode(
            code: code,
            codeVerifier: codeVerifier,
            nonce: nonce,
            scope: scope
        )
    }

    func cancel() {
        let pending = continuation
        continuation = nil
        generation = UUID()
        session?.cancel()
        session = nil
        pending?.resume(throwing: MicrosoftOAuthError.cancelled)
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        NSApp.keyWindow
            ?? NSApp.mainWindow
            ?? NSApp.windows.first
            ?? NSWindow()
    }

    private func authorizeURL(
        _ url: URL,
        callbackScheme: String
    ) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            let generation = UUID()
            self.generation = generation
            self.continuation = continuation
            let session = ASWebAuthenticationSession(
                url: url,
                callbackURLScheme: callbackScheme
            ) { [weak self] callbackURL, error in
                Task { @MainActor in
                    guard let self, self.generation == generation else { return }
                    let pending = self.continuation
                    self.continuation = nil
                    self.session = nil
                    if let error {
                        if let authError = error as? ASWebAuthenticationSessionError,
                           authError.code == .canceledLogin {
                            pending?.resume(throwing: MicrosoftOAuthError.cancelled)
                        } else {
                            pending?.resume(
                                throwing: MicrosoftOAuthError.unableToStartAuthorization
                            )
                        }
                    } else if let callbackURL {
                        pending?.resume(returning: callbackURL)
                    } else {
                        pending?.resume(
                            throwing: MicrosoftOAuthError.invalidAuthorizationResponse
                        )
                    }
                }
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = false
            self.session = session
            if !session.start() {
                self.session = nil
                self.continuation = nil
                continuation.resume(
                    throwing: MicrosoftOAuthError.unableToStartAuthorization
                )
            }
        }
    }
}

private enum MicrosoftOAuthPKCE {
    static func verifier() -> String {
        randomValue()
    }

    static func challenge(for verifier: String) -> String {
        let digest = SHA256.hash(data: Data(verifier.utf8))
        return base64URL(Data(digest))
    }

    static func randomValue() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        for index in bytes.indices {
            bytes[index] = UInt8.random(in: UInt8.min...UInt8.max)
        }
        return base64URL(Data(bytes))
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
