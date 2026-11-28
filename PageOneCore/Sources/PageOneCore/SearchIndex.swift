import Foundation
import SQLite3

/// Full-text index (SQLite FTS5) over entries. A disposable cache: it lives outside the journal folder
/// (so it never syncs) and is rebuilt from the files whenever it is missing or out of date.
public final class SearchIndex: @unchecked Sendable {
    private var db: OpaquePointer?
    private let lock = NSLock()
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    public init(url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            throw Self.error("open", db)
        }
        try exec("""
            CREATE VIRTUAL TABLE IF NOT EXISTS entries USING fts5(
                id UNINDEXED, modified UNINDEXED, title, body, tags, place,
                tokenize = 'unicode61 remove_diacritics 2'
            );
            """)
    }

    deinit { sqlite3_close(db) }

    /// Default location: the app's caches, one index per journal folder.
    public static func defaultURL(for root: URL) -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        let key = String(EntryCodec.stableID(for: root.standardizedFileURL.path).dropFirst(5))
        return caches.appending(path: "SearchIndex/\(key).sqlite", directoryHint: .notDirectory)
    }

    /// Brings the index in line with `entries`: adds new and changed ones, drops removed ones.
    public func sync(with entries: [Entry]) throws {
        lock.lock(); defer { lock.unlock() }
        var indexed: [String: String] = [:]
        try query("SELECT id, modified FROM entries", bind: []) { row in indexed[row[0]] = row[1] }
        let current = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        try exec("BEGIN")
        do {
            for id in indexed.keys where current[id] == nil {
                try run("DELETE FROM entries WHERE id = ?", [id])
            }
            for entry in entries {
                let stamp = String(entry.modified.timeIntervalSince1970) + entry.body.count.description
                guard indexed[entry.id] != stamp else { continue }
                if indexed[entry.id] != nil { try run("DELETE FROM entries WHERE id = ?", [entry.id]) }
                try run("INSERT INTO entries (id, modified, title, body, tags, place) VALUES (?, ?, ?, ?, ?, ?)",
                        [entry.id, stamp, entry.title, entry.body, entry.tags.joined(separator: " "),
                         [entry.location?.name, entry.location?.locality, entry.location?.country].compactMap { $0 }.joined(separator: " ")])
            }
            try exec("COMMIT")
        } catch {
            try? exec("ROLLBACK")
            throw error
        }
    }

    /// Ids of entries matching every word (prefix match), best match first.
    public func search(_ text: String, limit: Int = 500) throws -> [String] {
        let words = text.split(whereSeparator: \.isWhitespace).map { $0.replacingOccurrences(of: "\"", with: "") }.filter { !$0.isEmpty }
        guard !words.isEmpty else { return [] }
        let match = words.map { "\"\($0)\"*" }.joined(separator: " AND ")
        lock.lock(); defer { lock.unlock() }
        var ids: [String] = []
        try query("SELECT id FROM entries WHERE entries MATCH ? ORDER BY bm25(entries, 0, 0, 10.0, 1.0, 5.0, 2.0) LIMIT \(limit)",
                  bind: [match]) { ids.append($0[0]) }
        return ids
    }

    /// Like `search`, but returns nil instead of waiting when the index is busy (for example while it is
    /// being built after launch), so the window never stalls on it.
    public func searchIfIdle(_ text: String, limit: Int = 500) -> [String]? {
        let words = text.split(whereSeparator: \.isWhitespace).map { $0.replacingOccurrences(of: "\"", with: "") }.filter { !$0.isEmpty }
        guard !words.isEmpty, lock.try() else { return nil }
        defer { lock.unlock() }
        let match = words.map { "\"\($0)\"*" }.joined(separator: " AND ")
        var ids: [String] = []
        let ok = (try? query("SELECT id FROM entries WHERE entries MATCH ? ORDER BY bm25(entries, 0, 0, 10.0, 1.0, 5.0, 2.0) LIMIT \(limit)",
                             bind: [match]) { ids.append($0[0]) }) != nil
        return ok ? ids : nil
    }

    public var count: Int {
        lock.lock(); defer { lock.unlock() }
        var n = 0
        try? query("SELECT count(*) FROM entries", bind: []) { n = Int($0[0]) ?? 0 }
        return n
    }

    // MARK: SQLite helpers

    private func exec(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw Self.error(sql, db) }
    }

    private func run(_ sql: String, _ values: [String]) throws {
        try query(sql, bind: values) { _ in }
    }

    private func query(_ sql: String, bind values: [String], row: ([String]) -> Void) throws {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { throw Self.error(sql, db) }
        defer { sqlite3_finalize(statement) }
        for (index, value) in values.enumerated() {
            sqlite3_bind_text(statement, Int32(index + 1), value, -1, Self.transient)
        }
        while true {
            let status = sqlite3_step(statement)
            if status == SQLITE_DONE { break }
            guard status == SQLITE_ROW else { throw Self.error(sql, db) }
            let columns = sqlite3_column_count(statement)
            row((0..<columns).map { sqlite3_column_text(statement, $0).map { String(cString: $0) } ?? "" })
        }
    }

    private static func error(_ context: String, _ db: OpaquePointer?) -> Error {
        let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
        return CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey: "Search index: \(message) (\(context.prefix(40)))"])
    }
}
