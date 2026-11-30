import Foundation

enum MailCredential: Sendable, Equatable {
    case password(String)
    case oauthAccessToken(String)
}

protocol MailCredentialProviding: Sendable {
    func credential(
        for account: MailAccount,
        forceRefresh: Bool
    ) async throws -> MailCredential
}

struct FixedMailCredentialProvider: MailCredentialProviding {
    let value: MailCredential

    init(_ value: MailCredential) {
        self.value = value
    }

    func credential(
        for account: MailAccount,
        forceRefresh: Bool
    ) async throws -> MailCredential {
        value
    }
}

struct AppMailCredentialProvider: MailCredentialProviding {
    let passwordProvider: @Sendable (UUID) -> String?
    let oauthService: MicrosoftOAuthTokenService?

    func credential(
        for account: MailAccount,
        forceRefresh: Bool
    ) async throws -> MailCredential {
        switch account.authentication {
        case .password:
            guard let password = passwordProvider(account.id) else {
                throw MailError.authentication("钥匙串中找不到这个账户的密码，请重新添加账户。")
            }
            return .password(password)
        case .microsoftOAuth2:
            guard let oauthService else {
                throw MicrosoftOAuthError.missingClientID
            }
            let accessToken = try await oauthService.accessToken(
                for: account,
                forceRefresh: forceRefresh
            )
            return .oauthAccessToken(accessToken)
        }
    }
}
