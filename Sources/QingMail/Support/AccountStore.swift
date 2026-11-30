import Foundation

struct AccountStore {
    private let fileURL: URL

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        let directory = base.appendingPathComponent("QingMail", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        fileURL = directory.appendingPathComponent("accounts.json")
    }

    func load() -> [MailAccount] {
        guard let data = try? Data(contentsOf: fileURL),
              let accounts = try? JSONDecoder().decode([MailAccount].self, from: data) else {
            return []
        }
        return accounts
    }

    func save(_ accounts: [MailAccount]) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(accounts)
        try data.write(to: fileURL, options: .atomic)
    }
}
