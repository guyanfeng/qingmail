import Foundation
import Testing

@testable import QingMail

struct OAuthFixtureCredentials {
    let serverToken: String
    let clientToken: String
    private let username: String

    init(username: String, acceptsToken: Bool) {
        self.username = username
        self.serverToken = UUID().uuidString
        self.clientToken = acceptsToken ? serverToken : UUID().uuidString
    }

    func requireRedacted(_ transcript: [String]) throws {
        let redacted = !transcript.contains(where: exposesCredentials)
        try #require(redacted, "Authentication transcript retained synthetic credentials")
    }

    func expectRejected(_ login: () async throws -> Void) async {
        do {
            try await login()
            Issue.record("Expected the fixture to reject the wrong token")
        } catch {
            let redacted =
                !exposesCredentials(error.localizedDescription)
                && !exposesCredentials(String(reflecting: error))
            #expect(redacted, "Authentication error retained synthetic credentials")
            guard case .authentication(let detail) = error as? MailError else {
                Issue.record("Expected a mail authentication error")
                return
            }
            let requestsAuthorization = detail.contains("重新授权")
            #expect(requestsAuthorization, "Expected the error to ask for reauthorization")
        }
    }

    private func exposesCredentials(_ text: String) -> Bool {
        [serverToken, clientToken].contains { token in
            let payload = Data("user=\(username)\u{01}auth=Bearer \(token)\u{01}\u{01}".utf8)
            return text.contains(token) || text.contains(payload.base64EncodedString())
        }
    }
}
