import Foundation
import SQLite3

public enum SQLValue: Sendable {
    case int(Int64), real(Double), text(String), blob(Data), null
}

public struct DatabaseError: Error, CustomStringConvertible {
    public let message: String
    public let sql: String
    public var description: String { "SQLite: \(message) in \(sql.prefix(200))" }
}

private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// A thin wrapper over the system SQLite. One instance belongs to one actor.
final class Database {
    struct Row {
        let stmt: OpaquePointer
        func int(_ i: Int32) -> Int64 { sqlite3_column_int64(stmt, i) }
        func real(_ i: Int32) -> Double { sqlite3_column_double(stmt, i) }
        func isNull(_ i: Int32) -> Bool { sqlite3_column_type(stmt, i) == SQLITE_NULL }
        func text(_ i: Int32) -> String {
            guard let p = sqlite3_column_text(stmt, i) else { return "" }
            return String(cString: p)
        }
        func blob(_ i: Int32) -> Data? {
            guard let p = sqlite3_column_blob(stmt, i) else { return nil }
            return Data(bytes: p, count: Int(sqlite3_column_bytes(stmt, i)))
        }
    }

    private var handle: OpaquePointer?
    private var cache: [String: OpaquePointer] = [:]

    init(path: String, readOnly: Bool = false) throws {
        let flags = (readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE) | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(path, &handle, flags, nil) == SQLITE_OK else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "cannot open"
            sqlite3_close_v2(handle)
            throw DatabaseError(message: message, sql: path)
        }
        sqlite3_busy_timeout(handle, 4000)
    }

    deinit {
        cache.values.forEach { sqlite3_finalize($0) }
        sqlite3_close_v2(handle)
    }

    var changes: Int { Int(sqlite3_changes(handle)) }
    var lastInsertID: Int64 { sqlite3_last_insert_rowid(handle) }

    private func fail(_ sql: String) -> DatabaseError {
        DatabaseError(message: String(cString: sqlite3_errmsg(handle)), sql: sql)
    }

    func exec(_ sql: String) throws {
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw fail(sql) }
    }

    /// VACUUM cannot run while cached statements are mid-step, so drop them first.
    func dropStatements() {
        cache.values.forEach { sqlite3_finalize($0) }
        cache.removeAll()
    }

    private func statement(_ sql: String, _ args: [SQLValue]) throws -> OpaquePointer {
        let stmt: OpaquePointer
        if let hit = cache[sql] {
            stmt = hit
        } else {
            var p: OpaquePointer?
            guard sqlite3_prepare_v2(handle, sql, -1, &p, nil) == SQLITE_OK, let made = p else { throw fail(sql) }
            if cache.count > 80 { dropStatements() }
            cache[sql] = made
            stmt = made
        }
        for (i, arg) in args.enumerated() {
            let n = Int32(i + 1)
            switch arg {
            case .int(let v): sqlite3_bind_int64(stmt, n, v)
            case .real(let v): sqlite3_bind_double(stmt, n, v)
            case .text(let v): sqlite3_bind_text(stmt, n, v, -1, transient)
            case .blob(let v):
                _ = v.withUnsafeBytes { sqlite3_bind_blob(stmt, n, $0.baseAddress, Int32(v.count), transient) }
            case .null: sqlite3_bind_null(stmt, n)
            }
        }
        return stmt
    }

    func run(_ sql: String, _ args: [SQLValue] = []) throws {
        let stmt = try statement(sql, args)
        defer { sqlite3_reset(stmt); sqlite3_clear_bindings(stmt) }
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_ROW: continue
            case SQLITE_DONE: return
            default: throw fail(sql)
            }
        }
    }

    func query<T>(_ sql: String, _ args: [SQLValue] = [], _ map: (Row) -> T) throws -> [T] {
        let stmt = try statement(sql, args)
        defer { sqlite3_reset(stmt); sqlite3_clear_bindings(stmt) }
        var out: [T] = []
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_ROW: out.append(map(Row(stmt: stmt)))
            case SQLITE_DONE: return out
            default: throw fail(sql)
            }
        }
    }

    func transaction(_ body: () throws -> Void) throws {
        try exec("BEGIN IMMEDIATE")
        do { try body(); try exec("COMMIT") } catch { try? exec("ROLLBACK"); throw error }
    }
}
