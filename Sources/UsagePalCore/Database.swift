import Foundation
import SQLite3

/// Thin SQLite wrapper. Not thread-safe by itself: LogIndex owns it and serialises access.
final class Database {
    private var db: OpaquePointer?
    private var cache: [String: OpaquePointer] = [:]
    struct Failure: Error, CustomStringConvertible { var description: String }

    init(path: String) throws {
        // Holds prompt text, so only this user may read it. SQLite gives its -wal and -shm files the same mode.
        let dir = (path as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let fd = open(path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0, fchmod(fd, 0o600) == 0 else { throw Failure(description: "cannot create \(path)") }
        close(fd)
        guard sqlite3_open(path, &db) == SQLITE_OK else { throw Failure(description: "cannot open \(path)") }
        sqlite3_busy_timeout(db, 3000)
        try exec("PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL;")
    }
    deinit {
        cache.values.forEach { sqlite3_finalize($0) }
        sqlite3_close(db)
    }

    func exec(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw Failure(description: String(cString: sqlite3_errmsg(db))) }
    }

    @discardableResult
    func run(_ sql: String, _ args: [Any?] = [], row: ((Row) -> Void)? = nil) throws -> Int {
        let st: OpaquePointer
        if let c = cache[sql] { st = c } else {
            var s: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &s, nil) == SQLITE_OK, let s else { throw Failure(description: String(cString: sqlite3_errmsg(db))) }
            cache[sql] = s
            st = s
        }
        defer { sqlite3_reset(st); sqlite3_clear_bindings(st) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (i, a) in args.enumerated() {
            let n = Int32(i + 1)
            switch a {
            case let v as String: sqlite3_bind_text(st, n, v, -1, transient)
            case let v as Int: sqlite3_bind_int64(st, n, Int64(v))
            case let v as Double: sqlite3_bind_double(st, n, v)
            case let v as Date: sqlite3_bind_double(st, n, v.timeIntervalSince1970)
            default: sqlite3_bind_null(st, n)
            }
        }
        while true {
            switch sqlite3_step(st) {
            case SQLITE_ROW: row?(Row(st: st))
            case SQLITE_DONE: return Int(sqlite3_changes(db))
            default: throw Failure(description: String(cString: sqlite3_errmsg(db)))
            }
        }
    }

    func transaction(_ body: () throws -> Void) throws {
        try exec("BEGIN IMMEDIATE")
        do { try body(); try exec("COMMIT") } catch { try? exec("ROLLBACK"); throw error }
    }

    struct Row {
        let st: OpaquePointer
        func string(_ i: Int32) -> String? { sqlite3_column_text(st, i).map { String(cString: $0) } }
        func int(_ i: Int32) -> Int { Int(sqlite3_column_int64(st, i)) }
        func double(_ i: Int32) -> Double? { sqlite3_column_type(st, i) == SQLITE_NULL ? nil : sqlite3_column_double(st, i) }
        func date(_ i: Int32) -> Date? { double(i).map(Date.init(timeIntervalSince1970:)) }
    }
}
