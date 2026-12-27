import Foundation
import SQLite3

/// A session as its agent knows it.
public struct SearchKey: Hashable, Sendable {
    public let engine: EngineID
    public let sessionID: String

    public init(engine: EngineID, sessionID: String) {
        self.engine = engine
        self.sessionID = sessionID
    }
}

/// The message of a session that fits best.
public struct SearchHit: Equatable, Sendable {
    public let key: SearchKey
    /// The `ThreadItem`'s id.
    public let itemID: String
    public let speaker: SearchPassage.Speaker
    /// The part of the message with the words, on one line.
    public let snippet: String
    /// Where the words are in `snippet`, by character.
    public let marks: [Range<Int>]
}

// See docs/notes/implementation-notes.md#search
/// The text of every session, kept in a file that can be made again at any time.
actor SearchIndex {
    private static let version = 1
    private static let wordsInSnippet = 32

    private let database: Database

    /// Makes the file again when it is damaged or from another version.
    init(file: URL, version: Int = version) throws {
        do {
            database = try Self.opened(file, version: version)
        } catch {
            for suffix in ["", "-journal"] { try? FileManager.default.removeItem(atPath: file.path + suffix) }
            database = try Self.opened(file, version: version)
        }
    }

    private static func opened(_ file: URL, version: Int) throws -> Database {
        if !FileManager.default.fileExists(atPath: file.path) {
            FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        let database = try Database(file)
        guard try database.rows("PRAGMA quick_check(1)", read: { $0.text(0) }) == ["ok"] else { throw Damaged() }
        let found = try database.rows("PRAGMA user_version", read: { $0.integer(0) }).first ?? 0
        if found == Int64(version) { return database }
        guard found == 0, try database.rows("SELECT name FROM sqlite_master", read: { $0.text(0) }).isEmpty else {
            throw Damaged()
        }
        try database.transaction {
            try database.run("""
                CREATE TABLE session (id INTEGER PRIMARY KEY, engine TEXT NOT NULL, agent_id TEXT NOT NULL, stamp REAL,
                UNIQUE (engine, agent_id))
                """)
            try database.run("""
                CREATE VIRTUAL TABLE passage USING fts5(text, item UNINDEXED, speaker UNINDEXED,
                tokenize = 'unicode61 remove_diacritics 2')
                """)
            try database.run("PRAGMA user_version = \(version)")
        }
        return database
    }

    private struct Damaged: Error {}

    /// `updatedAt` of each session as it was read; without one that must be read again.
    func stamps() throws -> [SearchKey: Date] {
        let rows = try database.rows("SELECT engine, agent_id, stamp FROM session WHERE stamp IS NOT NULL") {
            (Self.key($0.text(0), $0.text(1)), Date(timeIntervalSinceReferenceDate: $0.real(2)))
        }
        return Dictionary(rows, uniquingKeysWith: { first, _ in first })
    }

    func replace(_ key: SearchKey, stamp: Date?, passages: [SearchPassage]) throws {
        try database.transaction {
            try remove(key)
            try database.run("INSERT INTO session (engine, agent_id, stamp) VALUES (?, ?, ?)", [
                .text(key.engine.rawValue), .text(key.sessionID),
                stamp.map { .real($0.timeIntervalSinceReferenceDate) } ?? .null,
            ])
            let first = database.lastRowID << Self.sessionShift
            for (offset, passage) in passages.enumerated() {
                try database.run("INSERT INTO passage (rowid, text, item, speaker) VALUES (?, ?, ?, ?)", [
                    .integer(first + Int64(offset)), .text(passage.text), .text(passage.itemID),
                    .text(Self.stored(passage.speaker)),
                ])
            }
        }
    }

    func drop(_ keys: Set<SearchKey>) throws {
        guard !keys.isEmpty else { return }
        try database.transaction { for key in keys { try remove(key) } }
    }

    /// Every key kept, those without a stamp too.
    func keys() throws -> Set<SearchKey> {
        Set(try database.rows("SELECT engine, agent_id FROM session") { Self.key($0.text(0), $0.text(1)) })
    }

    /// One hit for each session: its best message, of equals the newest.
    func find(_ words: SearchWords) throws -> [SearchHit] {
        guard !words.isEmpty, !Task.isCancelled else { return [] }
        let match = Value.text(words.match)
        var best: [Int64: Int64] = [:]
        for row in try database.rows("SELECT rowid FROM passage WHERE passage MATCH ? ORDER BY rank, rowid DESC", [match],
                                     read: { $0.integer(0) }) where best[row >> Self.sessionShift] == nil {
            best[row >> Self.sessionShift] = row
        }
        let sessions = Dictionary(uniqueKeysWithValues: try database.rows("SELECT id, engine, agent_id FROM session") {
            ($0.integer(0), Self.key($0.text(1), $0.text(2)))
        })
        // The plus keeps this one reading of the index: by row number it would match anew for each session.
        return try database.rows("""
            SELECT rowid, item, speaker, snippet(passage, 0, '', '', '…', \(Self.wordsInSnippet)) FROM passage
            WHERE passage MATCH ? AND +rowid IN (\(best.values.map(String.init).joined(separator: ",")))
            """, [match]) { row in
            sessions[row.integer(0) >> Self.sessionShift].map { key in
                let snippet = Self.plain(row.text(3), showing: words)
                return SearchHit(key: key, itemID: row.text(1), speaker: Self.speaker(row.text(2)), snippet: snippet,
                                 marks: words.marksOfAny(in: snippet))
            }
        }.compactMap(\.self)
    }

    /// On one line, without the signs that make Markdown; a link's address stays when a word is only there.
    private static func plain(_ markdown: String, showing words: SearchWords) -> String {
        markdown.replacing(#/(?m)^[#]{1,6}[ ]/#, with: "")
            .replacing(/\[([^\]\n]*)\](\([^)\n]*\)?)/) { link in
                let (_, title, address) = link.output
                let isFoundInAddressOnly = words.marksOfAny(in: String(title)).isEmpty
                    && !words.marksOfAny(in: String(address)).isEmpty
                return isFoundInAddressOnly ? "\(title) \(address)" : String(title)
            }
            .replacing(/\*\*|`+/, with: "")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    // MARK: - Rows

    /// A passage's row is its session's number, then its own place, so a session's passages are one range.
    private static let sessionShift: Int64 = 24

    private func remove(_ key: SearchKey) throws {
        let names: [Value] = [.text(key.engine.rawValue), .text(key.sessionID)]
        for id in try database.rows("SELECT id FROM session WHERE engine = ? AND agent_id = ?", names,
                                    read: { $0.integer(0) }) {
            let first = id << Self.sessionShift
            try database.run("DELETE FROM passage WHERE rowid >= ? AND rowid < ?",
                             [.integer(first), .integer(first + (1 << Self.sessionShift))])
            try database.run("DELETE FROM session WHERE id = ?", [.integer(id)])
        }
    }

    private static func key(_ engine: String, _ sessionID: String) -> SearchKey {
        SearchKey(engine: EngineID(rawValue: engine), sessionID: sessionID)
    }

    private static func stored(_ speaker: SearchPassage.Speaker) -> String {
        switch speaker {
        case .user: "user"
        case .agent: "agent"
        case .session(let name): "session:" + name
        }
    }

    private static func speaker(_ stored: String) -> SearchPassage.Speaker {
        switch stored {
        case "user": .user
        case "agent": .agent
        default: .session(String(stored.dropFirst("session:".count)))
        }
    }
}

// MARK: - SQLite

private enum Value {
    case text(String), integer(Int64), real(Double), null
}

private struct SQLiteError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

private struct Row {
    fileprivate let statement: OpaquePointer

    func text(_ column: Int32) -> String { sqlite3_column_text(statement, column).map { String(cString: $0) } ?? "" }
    func integer(_ column: Int32) -> Int64 { sqlite3_column_int64(statement, column) }
    func real(_ column: Int32) -> Double { sqlite3_column_double(statement, column) }
}

/// Used by its actor alone.
private final class Database {
    private let handle: OpaquePointer
    private static let copied = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(_ file: URL) throws {
        var opened: OpaquePointer?
        let code = sqlite3_open_v2(file.path, &opened, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
        guard let opened, code == SQLITE_OK else {
            let message = opened.map { String(cString: sqlite3_errmsg($0)) } ?? "no memory"
            sqlite3_close_v2(opened)
            throw SQLiteError(message: message)
        }
        handle = opened
        sqlite3_busy_timeout(handle, 1_000)
    }

    deinit { sqlite3_close_v2(handle) }

    var lastRowID: Int64 { sqlite3_last_insert_rowid(handle) }

    func run(_ sql: String, _ values: [Value] = []) throws { _ = try rows(sql, values) { _ in } }

    func rows<Result>(_ sql: String, _ values: [Value] = [], read: (Row) -> Result) throws -> [Result] {
        var prepared: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &prepared, nil) == SQLITE_OK, let prepared else { throw failure }
        defer { sqlite3_finalize(prepared) }
        for (index, value) in values.enumerated() {
            let place = Int32(index + 1)
            let code = switch value {
            case .text(let text): sqlite3_bind_text(prepared, place, text, Int32(text.utf8.count), Self.copied)
            case .integer(let number): sqlite3_bind_int64(prepared, place, number)
            case .real(let number): sqlite3_bind_double(prepared, place, number)
            case .null: sqlite3_bind_null(prepared, place)
            }
            guard code == SQLITE_OK else { throw failure }
        }
        var results: [Result] = []
        while true {
            switch sqlite3_step(prepared) {
            case SQLITE_ROW: results.append(read(Row(statement: prepared)))
            case SQLITE_DONE: return results
            default: throw failure
            }
        }
    }

    func transaction(_ work: () throws -> Void) throws {
        try run("BEGIN IMMEDIATE")
        do {
            try work()
            try run("COMMIT")
        } catch {
            try? run("ROLLBACK")
            throw error
        }
    }

    private var failure: SQLiteError { SQLiteError(message: String(cString: sqlite3_errmsg(handle))) }
}
