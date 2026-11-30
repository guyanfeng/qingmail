import Foundation

struct MailboxState: Equatable, Sendable {
    let accountID: UUID
    let generation: String
    let hasMore: Bool
    let lastSync: Date?
    let inventory: [MailInventoryEntry]
}

struct BodyCacheEviction: Equatable, Sendable {
    let accountID: UUID
    let generation: String
    let serverID: String
    let deletedLocalCopyMessage: Bool
}

struct BodySaveResult: Equatable, Sendable {
    let evictions: [BodyCacheEviction]

    var evictedServerIDs: [String] {
        evictions.map(\.serverID)
    }

    var deletedLocalCopyServerIDs: [String] {
        evictions.filter(\.deletedLocalCopyMessage).map(\.serverID)
    }

    var didEvict: Bool {
        !evictions.isEmpty
    }
}

final class MailStore: @unchecked Sendable {
    static let defaultBodyCacheLimitBytes = 512 * 1024 * 1024
    private static let currentSchemaVersion: Int64 = 2

    static var defaultDatabaseURL: URL {
        let base = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support")
        return base
            .appendingPathComponent("QingMail", isDirectory: true)
            .appendingPathComponent("mail.sqlite")
    }

    let databaseURL: URL
    let bodyCacheLimitBytes: Int

    private let database: SQLiteDatabase
    private let lock = NSLock()

    init(
        databaseURL: URL = MailStore.defaultDatabaseURL,
        bodyCacheLimitBytes: Int = MailStore.defaultBodyCacheLimitBytes
    ) throws {
        self.databaseURL = databaseURL
        self.bodyCacheLimitBytes = max(0, bodyCacheLimitBytes)

        let parent = databaseURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: parent,
            withIntermediateDirectories: true
        )
        do {
            database = try Self.openDatabase(at: databaseURL)
        } catch {
            Self.removeDatabaseFiles(at: databaseURL)
            database = try Self.openDatabase(at: databaseURL)
        }
    }

    static func generation(for account: MailAccount, uidValidity: UInt32?) -> String {
        MailGeneration.make(account: account, uidValidity: uidValidity)
    }

    func loadAllMessages() throws -> [MailMessage] {
        try withLock {
            let statement = try database.prepare(
                """
                SELECT account_id, account_email, server_id, ordinal, date, size,
                       subject, sender_name, sender_address, recipients_json,
                       is_unread, is_flagged, is_answered, is_local_copy, header_raw
                FROM messages
                ORDER BY date DESC, ordinal DESC, server_id DESC
                """
            )
            var messages: [MailMessage] = []
            while try statement.step() {
                guard let accountID = UUID(uuidString: statement.string(at: 0)) else {
                    continue
                }
                let storedRecipients: [MailAddress]
                if let data = statement.string(at: 9).data(using: .utf8),
                   let decoded = try? JSONDecoder().decode([MailAddress].self, from: data) {
                    storedRecipients = decoded
                } else {
                    storedRecipients = []
                }
                let senderName = statement.optionalString(at: 7)
                messages.append(
                    MailMessage(
                        accountID: accountID,
                        accountEmail: statement.string(at: 1),
                        serverID: statement.string(at: 2),
                        mailbox: "INBOX",
                        subject: statement.string(at: 6),
                        sender: MailAddress(
                            name: senderName?.isEmpty == true ? nil : senderName,
                            address: statement.string(at: 8)
                        ),
                        recipients: storedRecipients,
                        date: Date(timeIntervalSince1970: statement.double(at: 4)),
                        size: statement.int(at: 5),
                        isUnread: statement.int(at: 10) != 0,
                        isFlagged: statement.int(at: 11) != 0,
                        isAnswered: statement.int(at: 12) != 0,
                        serverOrdinal: statement.int(at: 3),
                        isLocalCopy: statement.int(at: 13) != 0
                    )
                )
            }
            return messages
        }
    }

    func upsertMessages(
        _ messages: [MailMessage],
        accountID: UUID,
        generation: String
    ) throws {
        try withLock {
            try database.transaction {
                try ensureMailboxStateLocked(accountID: accountID, generation: generation)
                try deleteOtherGenerationsLocked(accountID: accountID, keeping: generation)

                let statement = try database.prepare(
                    """
                    INSERT INTO messages (
                        account_id, generation, server_id, ordinal, date, size,
                        subject, sender_name, sender_address, recipients_json,
                        is_unread, is_flagged, is_answered, is_local_copy,
                        header_raw, account_email
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(account_id, generation, server_id) DO UPDATE SET
                        ordinal = excluded.ordinal,
                        date = excluded.date,
                        size = excluded.size,
                        subject = excluded.subject,
                        sender_name = excluded.sender_name,
                        sender_address = excluded.sender_address,
                        recipients_json = excluded.recipients_json,
                        is_unread = excluded.is_unread,
                        is_flagged = excluded.is_flagged,
                        is_answered = excluded.is_answered,
                        is_local_copy = excluded.is_local_copy,
                        header_raw = COALESCE(messages.header_raw, excluded.header_raw),
                        account_email = excluded.account_email
                    """
                )
                let encoder = JSONEncoder()
                for message in messages where message.accountID == accountID {
                    let recipients = try encoder.encode(message.recipients)
                    statement.bind(accountID.uuidString, at: 1)
                    statement.bind(generation, at: 2)
                    statement.bind(message.serverID, at: 3)
                    statement.bind(message.serverOrdinal, at: 4)
                    statement.bind(message.date.timeIntervalSince1970, at: 5)
                    statement.bind(message.size, at: 6)
                    statement.bind(message.subject, at: 7)
                    statement.bind(message.sender.name, at: 8)
                    statement.bind(message.sender.address, at: 9)
                    statement.bind(String(decoding: recipients, as: UTF8.self), at: 10)
                    statement.bind(message.isUnread ? 1 : 0, at: 11)
                    statement.bind(message.isFlagged ? 1 : 0, at: 12)
                    statement.bind(message.isAnswered ? 1 : 0, at: 13)
                    statement.bind(message.isLocalCopy ? 1 : 0, at: 14)
                    statement.bind(nil as Data?, at: 15)
                    statement.bind(message.accountEmail, at: 16)
                    try statement.run()
                }
            }
        }
    }

    @discardableResult
    func setUnread(
        _ isUnread: Bool,
        accountID: UUID,
        generation: String,
        serverIDs: [String]
    ) throws -> Int {
        guard !serverIDs.isEmpty else { return 0 }
        let uniqueServerIDs = Array(Set(serverIDs))
        return try withLock {
            try database.transaction {
                let statement = try database.prepare(
                    """
                    UPDATE messages SET is_unread = ?
                    WHERE account_id = ? AND generation = ? AND server_id = ?
                    """
                )
                var updated = 0
                for serverID in uniqueServerIDs {
                    statement.bind(isUnread ? 1 : 0, at: 1)
                    statement.bind(accountID.uuidString, at: 2)
                    statement.bind(generation, at: 3)
                    statement.bind(serverID, at: 4)
                    try statement.run()
                    updated += database.changes()
                }
                return updated
            }
        }
    }

    @discardableResult
    func deleteMessages(
        accountID: UUID,
        generation: String,
        serverIDs: [String]
    ) throws -> Int {
        guard !serverIDs.isEmpty else { return 0 }
        let uniqueServerIDs = Array(Set(serverIDs))
        return try withLock {
            try database.transaction {
                let body = try database.prepare(
                    """
                    DELETE FROM bodies
                    WHERE account_id = ? AND generation = ? AND server_id = ?
                    """
                )
                let message = try database.prepare(
                    """
                    DELETE FROM messages
                    WHERE account_id = ? AND generation = ? AND server_id = ?
                    """
                )
                var deleted = 0
                for serverID in uniqueServerIDs {
                    body.bind(accountID.uuidString, at: 1)
                    body.bind(generation, at: 2)
                    body.bind(serverID, at: 3)
                    try body.run()

                    message.bind(accountID.uuidString, at: 1)
                    message.bind(generation, at: 2)
                    message.bind(serverID, at: 3)
                    try message.run()
                    deleted += database.changes()
                }
                return deleted
            }
        }
    }

    func deleteMessage(
        accountID: UUID,
        generation: String,
        serverID: String
    ) throws {
        try withLock {
            try database.transaction {
                let body = try database.prepare(
                    "DELETE FROM bodies WHERE account_id = ? AND generation = ? AND server_id = ?"
                )
                body.bind(accountID.uuidString, at: 1)
                body.bind(generation, at: 2)
                body.bind(serverID, at: 3)
                try body.run()

                let message = try database.prepare(
                    "DELETE FROM messages WHERE account_id = ? AND generation = ? AND server_id = ?"
                )
                message.bind(accountID.uuidString, at: 1)
                message.bind(generation, at: 2)
                message.bind(serverID, at: 3)
                try message.run()
            }
        }
    }

    @discardableResult
    func setLocalCopy(
        _ isLocalCopy: Bool,
        accountID: UUID,
        generation: String,
        serverID: String
    ) throws -> Bool {
        try withLock {
            try database.transaction {
                let statement = try database.prepare(
                    """
                    UPDATE messages SET is_local_copy = ?
                    WHERE account_id = ? AND generation = ? AND server_id = ?
                    """
                )
                statement.bind(isLocalCopy ? 1 : 0, at: 1)
                statement.bind(accountID.uuidString, at: 2)
                statement.bind(generation, at: 3)
                statement.bind(serverID, at: 4)
                try statement.run()
                return database.changes() > 0
            }
        }
    }

    func isLocalCopy(
        accountID: UUID,
        generation: String,
        serverID: String
    ) throws -> Bool? {
        try withLock {
            let statement = try database.prepare(
                """
                SELECT is_local_copy FROM messages
                WHERE account_id = ? AND generation = ? AND server_id = ?
                """
            )
            statement.bind(accountID.uuidString, at: 1)
            statement.bind(generation, at: 2)
            statement.bind(serverID, at: 3)
            guard try statement.step() else { return nil }
            return statement.int(at: 0) != 0
        }
    }

    func mailboxState(accountID: UUID) throws -> MailboxState? {
        try withLock {
            let statement = try database.prepare(
                """
                SELECT generation, has_more, last_sync, inventory_json
                FROM mailbox_state WHERE account_id = ?
                """
            )
            statement.bind(accountID.uuidString, at: 1)
            guard try statement.step() else { return nil }
            let inventory = (try? JSONDecoder().decode(
                [MailInventoryEntry].self,
                from: Data(statement.string(at: 3).utf8)
            )) ?? []
            return MailboxState(
                accountID: accountID,
                generation: statement.string(at: 0),
                hasMore: statement.int(at: 1) != 0,
                lastSync: statement.optionalDouble(at: 2).map(Date.init(timeIntervalSince1970:)),
                inventory: inventory
            )
        }
    }

    func updateMailboxState(
        accountID: UUID,
        generation: String,
        hasMore: Bool,
        lastSync: Date?,
        inventory: [MailInventoryEntry] = []
    ) throws {
        try withLock {
            try database.transaction {
                try ensureMailboxStateLocked(accountID: accountID, generation: generation)
                try deleteOtherGenerationsLocked(accountID: accountID, keeping: generation)
                let inventoryData = try JSONEncoder().encode(inventory)
                let statement = try database.prepare(
                    """
                    UPDATE mailbox_state
                    SET generation = ?, has_more = ?, last_sync = ?, inventory_json = ?
                    WHERE account_id = ?
                    """
                )
                statement.bind(generation, at: 1)
                statement.bind(hasMore ? 1 : 0, at: 2)
                statement.bind(lastSync?.timeIntervalSince1970, at: 3)
                statement.bind(
                    String(decoding: inventoryData, as: UTF8.self),
                    at: 4
                )
                statement.bind(accountID.uuidString, at: 5)
                try statement.run()
            }
        }
    }

    @discardableResult
    func saveBody(
        _ raw: Data,
        accountID: UUID,
        generation: String,
        serverID: String
    ) throws -> BodySaveResult {
        let result = try withLock {
            try database.transaction {
                let statement = try database.prepare(
                    """
                    INSERT INTO bodies (
                        account_id, generation, server_id, raw, byte_count, last_access
                    ) VALUES (?, ?, ?, ?, ?, ?)
                    ON CONFLICT(account_id, generation, server_id) DO UPDATE SET
                        raw = excluded.raw,
                        byte_count = excluded.byte_count,
                        last_access = excluded.last_access
                    """
                )
                statement.bind(accountID.uuidString, at: 1)
                statement.bind(generation, at: 2)
                statement.bind(serverID, at: 3)
                statement.bind(raw, at: 4)
                statement.bind(raw.count, at: 5)
                statement.bind(Date().timeIntervalSince1970, at: 6)
                try statement.run()
                return try evictBodiesIfNeededLocked()
            }
        }
        if result.didEvict {
            try incrementalVacuum()
        }
        return result
    }

    func body(
        accountID: UUID,
        generation: String,
        serverID: String
    ) throws -> Data? {
        try withLock {
            try database.transaction {
                let touch = try database.prepare(
                    """
                    UPDATE bodies SET last_access = ?
                    WHERE account_id = ? AND generation = ? AND server_id = ?
                    """
                )
                touch.bind(Date().timeIntervalSince1970, at: 1)
                touch.bind(accountID.uuidString, at: 2)
                touch.bind(generation, at: 3)
                touch.bind(serverID, at: 4)
                try touch.run()
                guard database.changes() > 0 else { return nil }

                let statement = try database.prepare(
                    """
                    SELECT raw FROM bodies
                    WHERE account_id = ? AND generation = ? AND server_id = ?
                    """
                )
                statement.bind(accountID.uuidString, at: 1)
                statement.bind(generation, at: 2)
                statement.bind(serverID, at: 3)
                guard try statement.step() else { return nil }
                return statement.data(at: 0)
            }
        }
    }

    func cachedBodyByteCount() throws -> Int {
        try withLock {
            Int(try database.scalarInt("SELECT COALESCE(SUM(byte_count), 0) FROM bodies"))
        }
    }

    func hasBody(
        accountID: UUID,
        generation: String,
        serverID: String
    ) throws -> Bool {
        try withLock {
            try database.scalarInt(
                """
                SELECT EXISTS(
                    SELECT 1 FROM bodies
                    WHERE account_id = ? AND generation = ? AND server_id = ?
                )
                """,
                bindings: [accountID.uuidString, generation, serverID]
            ) != 0
        }
    }

    func localCopyCount() throws -> Int {
        try withLock {
            Int(try database.scalarInt(
                "SELECT COUNT(*) FROM messages WHERE is_local_copy = 1"
            ))
        }
    }

    func clearBodies() throws {
        try withLock {
            try database.transaction {
                try database.execute("DELETE FROM bodies")
            }
        }
        try incrementalVacuum()
    }

    func clearAllCache() throws {
        try withLock {
            try database.transaction {
                try database.execute("DELETE FROM bodies")
                try database.execute("DELETE FROM messages")
                try database.execute("DELETE FROM mailbox_state")
            }
        }
        try incrementalVacuum()
    }

    func deleteOtherGenerations(accountID: UUID, keeping generation: String) throws {
        let removedBodies = try withLock {
            try database.transaction {
                let count = try database.scalarInt(
                    "SELECT COUNT(*) FROM bodies WHERE account_id = ? AND generation <> ?",
                    bindings: [accountID.uuidString, generation]
                )
                try deleteOtherGenerationsLocked(accountID: accountID, keeping: generation)
                return count > 0
            }
        }
        if removedBodies {
            try incrementalVacuum()
        }
    }

    func deleteAccountData(accountID: UUID) throws {
        let removedBodies = try withLock {
            try database.transaction {
                let count = try database.scalarInt(
                    "SELECT COUNT(*) FROM bodies WHERE account_id = ?",
                    bindings: [accountID.uuidString]
                )
                let body = try database.prepare("DELETE FROM bodies WHERE account_id = ?")
                body.bind(accountID.uuidString, at: 1)
                try body.run()

                let messages = try database.prepare("DELETE FROM messages WHERE account_id = ?")
                messages.bind(accountID.uuidString, at: 1)
                try messages.run()

                let state = try database.prepare("DELETE FROM mailbox_state WHERE account_id = ?")
                state.bind(accountID.uuidString, at: 1)
                try state.run()
                return count > 0
            }
        }
        if removedBodies {
            try incrementalVacuum()
        }
    }

    private func ensureMailboxStateLocked(accountID: UUID, generation: String) throws {
        let statement = try database.prepare(
            """
            INSERT INTO mailbox_state (
                account_id, generation, has_more, last_sync, inventory_json
            )
            VALUES (?, ?, 0, NULL, '[]')
            ON CONFLICT(account_id) DO UPDATE SET
                generation = excluded.generation,
                has_more = CASE
                    WHEN mailbox_state.generation = excluded.generation
                    THEN mailbox_state.has_more ELSE 0
                END,
                last_sync = CASE
                    WHEN mailbox_state.generation = excluded.generation
                    THEN mailbox_state.last_sync ELSE NULL
                END,
                inventory_json = CASE
                    WHEN mailbox_state.generation = excluded.generation
                    THEN mailbox_state.inventory_json ELSE '[]'
                END
            """
        )
        statement.bind(accountID.uuidString, at: 1)
        statement.bind(generation, at: 2)
        try statement.run()
    }

    private func deleteOtherGenerationsLocked(accountID: UUID, keeping generation: String) throws {
        let bodies = try database.prepare(
            "DELETE FROM bodies WHERE account_id = ? AND generation <> ?"
        )
        bodies.bind(accountID.uuidString, at: 1)
        bodies.bind(generation, at: 2)
        try bodies.run()

        let messages = try database.prepare(
            "DELETE FROM messages WHERE account_id = ? AND generation <> ?"
        )
        messages.bind(accountID.uuidString, at: 1)
        messages.bind(generation, at: 2)
        try messages.run()
    }

    private func evictBodiesIfNeededLocked() throws -> BodySaveResult {
        var total = Int(try database.scalarInt("SELECT COALESCE(SUM(byte_count), 0) FROM bodies"))
        guard total > bodyCacheLimitBytes else {
            return BodySaveResult(evictions: [])
        }

        struct BodyReference {
            let accountID: String
            let generation: String
            let serverID: String
            let byteCount: Int
        }

        let select = try database.prepare(
            """
            SELECT account_id, generation, server_id, byte_count
            FROM bodies
            ORDER BY last_access ASC, rowid ASC
            """
        )
        var references: [BodyReference] = []
        while try select.step() {
            references.append(
                BodyReference(
                    accountID: select.string(at: 0),
                    generation: select.string(at: 1),
                    serverID: select.string(at: 2),
                    byteCount: select.int(at: 3)
                )
            )
        }

        let delete = try database.prepare(
            "DELETE FROM bodies WHERE account_id = ? AND generation = ? AND server_id = ?"
        )
        let deleteMessage = try database.prepare(
            "DELETE FROM messages WHERE account_id = ? AND generation = ? AND server_id = ?"
        )
        var evictions: [BodyCacheEviction] = []
        for reference in references where total > bodyCacheLimitBytes {
            delete.bind(reference.accountID, at: 1)
            delete.bind(reference.generation, at: 2)
            delete.bind(reference.serverID, at: 3)
            try delete.run()
            total -= reference.byteCount

            let accountID = UUID(uuidString: reference.accountID)
            let isLocalCopy = accountID.map { _ in
                (try? database.scalarInt(
                    """
                    SELECT is_local_copy FROM messages
                    WHERE account_id = ? AND generation = ? AND server_id = ?
                    """,
                    bindings: [reference.accountID, reference.generation, reference.serverID]
                )) == 1
            } ?? false
            var deletedLocalCopyMessage = false
            if isLocalCopy {
                deleteMessage.bind(reference.accountID, at: 1)
                deleteMessage.bind(reference.generation, at: 2)
                deleteMessage.bind(reference.serverID, at: 3)
                try deleteMessage.run()
                deletedLocalCopyMessage = database.changes() > 0
            }
            if let accountID {
                evictions.append(
                    BodyCacheEviction(
                        accountID: accountID,
                        generation: reference.generation,
                        serverID: reference.serverID,
                        deletedLocalCopyMessage: deletedLocalCopyMessage
                    )
                )
            }
        }
        return BodySaveResult(evictions: evictions)
    }

    private func incrementalVacuum() throws {
        try withLock {
            try database.execute("PRAGMA incremental_vacuum")
        }
    }

    private func withLock<T>(_ operation: () throws -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        return try operation()
    }

    private static func openDatabase(at url: URL) throws -> SQLiteDatabase {
        let database = try SQLiteDatabase(url: url)
        do {
            try configure(database)
            return database
        } catch {
            database.close()
            throw error
        }
    }

    private static func configure(_ database: SQLiteDatabase) throws {
        if try database.scalarInt("PRAGMA auto_vacuum") != 2 {
            try database.execute("PRAGMA auto_vacuum = INCREMENTAL")
            try database.execute("VACUUM")
        }
        try database.execute("PRAGMA journal_mode = WAL")
        try database.execute("PRAGMA synchronous = NORMAL")
        try database.execute(
            """
            CREATE TABLE IF NOT EXISTS mailbox_state (
                account_id TEXT PRIMARY KEY,
                generation TEXT NOT NULL,
                has_more INTEGER NOT NULL DEFAULT 0,
                last_sync REAL,
                inventory_json TEXT NOT NULL DEFAULT '[]'
            );

            CREATE TABLE IF NOT EXISTS messages (
                account_id TEXT NOT NULL,
                generation TEXT NOT NULL,
                server_id TEXT NOT NULL,
                ordinal INTEGER NOT NULL,
                date REAL NOT NULL,
                size INTEGER NOT NULL,
                subject TEXT NOT NULL,
                sender_name TEXT,
                sender_address TEXT NOT NULL,
                recipients_json TEXT NOT NULL,
                is_unread INTEGER NOT NULL,
                is_flagged INTEGER NOT NULL,
                is_answered INTEGER NOT NULL,
                is_local_copy INTEGER NOT NULL,
                header_raw BLOB,
                account_email TEXT NOT NULL DEFAULT '',
                PRIMARY KEY(account_id, generation, server_id)
            );

            CREATE INDEX IF NOT EXISTS idx_messages_date
            ON messages(account_id, generation, date DESC);

            CREATE TABLE IF NOT EXISTS bodies (
                account_id TEXT NOT NULL,
                generation TEXT NOT NULL,
                server_id TEXT NOT NULL,
                raw BLOB NOT NULL,
                byte_count INTEGER NOT NULL,
                last_access REAL NOT NULL,
                PRIMARY KEY(account_id, generation, server_id)
            );

            UPDATE messages SET header_raw = NULL WHERE length(header_raw) = 0;
            """
        )

        var hasInventoryColumn = false
        let columns = try database.prepare("PRAGMA table_info(mailbox_state)")
        while try columns.step() {
            if columns.string(at: 1) == "inventory_json" {
                hasInventoryColumn = true
                break
            }
        }
        if !hasInventoryColumn {
            try database.execute(
                "ALTER TABLE mailbox_state ADD COLUMN inventory_json TEXT NOT NULL DEFAULT '[]'"
            )
        }

        var hasAccountEmailColumn = false
        let messageColumns = try database.prepare("PRAGMA table_info(messages)")
        while try messageColumns.step() {
            if messageColumns.string(at: 1) == "account_email" {
                hasAccountEmailColumn = true
                break
            }
        }
        if !hasAccountEmailColumn {
            try database.execute(
                "ALTER TABLE messages ADD COLUMN account_email TEXT NOT NULL DEFAULT ''"
            )
        }

        try migrateMessageMetadataIfNeeded(database)
    }

    private static func migrateMessageMetadataIfNeeded(
        _ database: SQLiteDatabase
    ) throws {
        guard try database.scalarInt("PRAGMA user_version") < currentSchemaVersion else {
            return
        }

        try database.transaction {
            let statement = try database.prepare(
                """
                SELECT account_id, generation, server_id, subject,
                       sender_name, sender_address, recipients_json
                FROM messages
                """
            )
            var rows: [LegacyMessageMetadata] = []
            while try statement.step() {
                rows.append(
                    LegacyMessageMetadata(
                        accountID: statement.string(at: 0),
                        generation: statement.string(at: 1),
                        serverID: statement.string(at: 2),
                        subject: statement.string(at: 3),
                        senderName: statement.optionalString(at: 4),
                        senderAddress: statement.string(at: 5),
                        recipientsJSON: statement.string(at: 6)
                    )
                )
            }

            let update = try database.prepare(
                """
                UPDATE messages
                SET subject = ?, sender_name = ?, sender_address = ?, recipients_json = ?
                WHERE account_id = ? AND generation = ? AND server_id = ?
                """
            )
            let encoder = JSONEncoder()
            for row in rows {
                let sender = HeaderDecoder.normalizingStoredAddresses([
                    MailAddress(name: row.senderName, address: row.senderAddress)
                ]).first ?? MailAddress(name: nil, address: "")
                let recipientsJSON: String
                if let data = row.recipientsJSON.data(using: .utf8),
                   let recipients = try? JSONDecoder().decode([MailAddress].self, from: data),
                   let encoded = try? encoder.encode(
                       HeaderDecoder.normalizingStoredAddresses(recipients)
                   ) {
                    recipientsJSON = String(decoding: encoded, as: UTF8.self)
                } else {
                    recipientsJSON = row.recipientsJSON
                }

                update.bind(HeaderDecoder.decode(row.subject), at: 1)
                update.bind(sender.name, at: 2)
                update.bind(sender.address, at: 3)
                update.bind(recipientsJSON, at: 4)
                update.bind(row.accountID, at: 5)
                update.bind(row.generation, at: 6)
                update.bind(row.serverID, at: 7)
                try update.run()
            }

            try database.execute("PRAGMA user_version = \(currentSchemaVersion)")
        }
    }

    private struct LegacyMessageMetadata {
        let accountID: String
        let generation: String
        let serverID: String
        let subject: String
        let senderName: String?
        let senderAddress: String
        let recipientsJSON: String
    }

    private static func removeDatabaseFiles(at url: URL) {
        let fileManager = FileManager.default
        for suffix in ["", "-wal", "-shm", "-journal"] {
            try? fileManager.removeItem(atPath: url.path + suffix)
        }
    }
}
