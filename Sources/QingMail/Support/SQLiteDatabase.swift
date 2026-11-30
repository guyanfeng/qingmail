import Foundation
import SQLite3

struct SQLiteStoreError: LocalizedError, Sendable {
    let operation: String
    let code: Int32?
    let message: String

    var errorDescription: String? {
        if let code {
            return "\(operation)失败（\(code)）：\(message)"
        }
        return "\(operation)失败：\(message)"
    }
}

final class SQLiteDatabase {
    private(set) var handle: OpaquePointer?

    init(url: URL) throws {
        var database: OpaquePointer?
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        let status = sqlite3_open_v2(url.path, &database, flags, nil)
        guard status == SQLITE_OK, let database else {
            let message = database.map { String(cString: sqlite3_errmsg($0)) }
                ?? "无法打开数据库"
            if let database {
                sqlite3_close(database)
            }
            throw SQLiteStoreError(operation: "打开数据库", code: status, message: message)
        }
        handle = database
        sqlite3_busy_timeout(database, 5_000)
    }

    deinit {
        close()
    }

    func close() {
        if let handle {
            sqlite3_close(handle)
        }
        handle = nil
    }

    func execute(_ sql: String) throws {
        guard let handle else {
            throw SQLiteStoreError(operation: "执行 SQL", code: SQLITE_MISUSE, message: "数据库已关闭")
        }
        var errorMessage: UnsafeMutablePointer<CChar>?
        let status = sqlite3_exec(handle, sql, nil, nil, &errorMessage)
        guard status == SQLITE_OK else {
            let message = errorMessage.map { String(cString: $0) }
                ?? String(cString: sqlite3_errmsg(handle))
            sqlite3_free(errorMessage)
            throw SQLiteStoreError(operation: "执行 SQL", code: status, message: message)
        }
        sqlite3_free(errorMessage)
    }

    func prepare(_ sql: String) throws -> SQLiteStatement {
        guard let handle else {
            throw SQLiteStoreError(operation: "准备 SQL", code: SQLITE_MISUSE, message: "数据库已关闭")
        }
        return try SQLiteStatement(database: handle, sql: sql)
    }

    func scalarInt(_ sql: String) throws -> Int64 {
        let statement = try prepare(sql)
        guard try statement.step() else { return 0 }
        return statement.int64(at: 0)
    }

    func scalarInt(_ sql: String, bindings: [String]) throws -> Int64 {
        let statement = try prepare(sql)
        for (offset, value) in bindings.enumerated() {
            statement.bind(value, at: Int32(offset + 1))
        }
        guard try statement.step() else { return 0 }
        return statement.int64(at: 0)
    }

    func changes() -> Int {
        guard let handle else { return 0 }
        return Int(sqlite3_changes(handle))
    }

    func transaction<T>(_ operation: () throws -> T) throws -> T {
        try execute("BEGIN IMMEDIATE")
        do {
            let result = try operation()
            try execute("COMMIT")
            return result
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }
}

final class SQLiteStatement {
    private let database: OpaquePointer
    private var statement: OpaquePointer?

    init(database: OpaquePointer, sql: String) throws {
        self.database = database
        let status = sqlite3_prepare_v2(database, sql, -1, &statement, nil)
        guard status == SQLITE_OK, statement != nil else {
            throw SQLiteStoreError(
                operation: "准备 SQL",
                code: status,
                message: String(cString: sqlite3_errmsg(database))
            )
        }
    }

    deinit {
        if let statement {
            sqlite3_finalize(statement)
        }
    }

    func bind(_ value: String, at index: Int32) {
        guard let statement else { return }
        sqlite3_bind_text(statement, index, value, -1, sqliteTransient)
    }

    func bind(_ value: String?, at index: Int32) {
        guard let statement else { return }
        if let value {
            sqlite3_bind_text(statement, index, value, -1, sqliteTransient)
        } else {
            sqlite3_bind_null(statement, index)
        }
    }

    func bind(_ value: Int, at index: Int32) {
        guard let statement else { return }
        sqlite3_bind_int64(statement, index, sqlite3_int64(value))
    }

    func bind(_ value: Int64, at index: Int32) {
        guard let statement else { return }
        sqlite3_bind_int64(statement, index, value)
    }

    func bind(_ value: Double, at index: Int32) {
        guard let statement else { return }
        sqlite3_bind_double(statement, index, value)
    }

    func bind(_ value: Double?, at index: Int32) {
        guard let statement else { return }
        if let value {
            sqlite3_bind_double(statement, index, value)
        } else {
            sqlite3_bind_null(statement, index)
        }
    }

    func bind(_ value: Data, at index: Int32) {
        guard let statement else { return }
        guard !value.isEmpty else {
            sqlite3_bind_zeroblob(statement, index, 0)
            return
        }
        _ = value.withUnsafeBytes { bytes in
            sqlite3_bind_blob(
                statement,
                index,
                bytes.baseAddress,
                Int32(bytes.count),
                sqliteTransient
            )
        }
    }

    func bind(_ value: Data?, at index: Int32) {
        guard let value else {
            bindNull(at: index)
            return
        }
        bind(value, at: index)
    }

    func bindNull(at index: Int32) {
        if let statement {
            sqlite3_bind_null(statement, index)
        }
    }

    func step() throws -> Bool {
        guard let statement else {
            throw SQLiteStoreError(operation: "读取 SQL", code: SQLITE_MISUSE, message: "语句已释放")
        }
        let status = sqlite3_step(statement)
        switch status {
        case SQLITE_ROW:
            return true
        case SQLITE_DONE:
            return false
        default:
            throw SQLiteStoreError(
                operation: "读取 SQL",
                code: status,
                message: String(cString: sqlite3_errmsg(database))
            )
        }
    }

    func run() throws {
        guard let statement else {
            throw SQLiteStoreError(operation: "执行 SQL", code: SQLITE_MISUSE, message: "语句已释放")
        }
        defer {
            sqlite3_reset(statement)
            sqlite3_clear_bindings(statement)
        }
        _ = try step()
    }

    func string(at index: Int32) -> String {
        guard let statement, let text = sqlite3_column_text(statement, index) else { return "" }
        return String(cString: text)
    }

    func optionalString(at index: Int32) -> String? {
        guard let statement, sqlite3_column_type(statement, index) != SQLITE_NULL else {
            return nil
        }
        return string(at: index)
    }

    func int(at index: Int32) -> Int {
        Int(int64(at: index))
    }

    func int64(at index: Int32) -> Int64 {
        guard let statement else { return 0 }
        return sqlite3_column_int64(statement, index)
    }

    func double(at index: Int32) -> Double {
        guard let statement else { return 0 }
        return sqlite3_column_double(statement, index)
    }

    func optionalDouble(at index: Int32) -> Double? {
        guard let statement, sqlite3_column_type(statement, index) != SQLITE_NULL else {
            return nil
        }
        return sqlite3_column_double(statement, index)
    }

    func data(at index: Int32) -> Data {
        guard let statement,
              let bytes = sqlite3_column_blob(statement, index) else {
            return Data()
        }
        return Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, index)))
    }
}

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
