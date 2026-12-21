import Foundation
import ShuttleCore

// See docs/notes/implementation-notes.md#codex-undo
struct CodexUndo {
    private struct Turn {
        let id: String
        var messageIDs: Set<UUID> = []
        var patches: [Patch] = []
        /// From a history that does not show whether the turn was undone.
        var isUnclear = false
    }

    private struct Patch {
        let itemID: String
        let changes: [CodexItems.Change]
    }

    private var turns: [Turn] = []
    private let undoneMessageIDs: Set<UUID>
    /// Replaced in tests. nil content removes the file.
    var writeFile: (_ content: Data?, _ path: String) throws -> Void = CodexUndo.writeInPlace

    init(undoneMessageIDs: Set<UUID> = []) {
        self.undoneMessageIDs = undoneMessageIDs
    }

    // MARK: - Recording

    mutating func note(item: JSONValue, turnID: String, completed: Bool) {
        switch item["type"]?.stringValue {
        case "userMessage":
            guard let message = CodexItems.messageID(item) else { return }
            turns[index(of: turnID)].messageIDs.insert(message)
        case "fileChange":
            guard completed, item["status"]?.stringValue == "completed", let id = item["id"]?.stringValue else { return }
            let index = index(of: turnID)
            guard !turns[index].patches.contains(where: { $0.itemID == id }) else { return }
            turns[index].patches.append(Patch(itemID: id, changes: CodexItems.changes(item)))
        default:
            return
        }
    }

    private mutating func index(of turnID: String) -> Int {
        if let index = turns.lastIndex(where: { $0.id == turnID }) { return index }
        turns.append(Turn(id: turnID))
        return turns.count - 1
    }

    /// `fetched`: every turn of the thread, oldest first, with full items. A turn seen live keeps its live record.
    mutating func addHistory(_ fetched: [JSONValue]) {
        var history = CodexUndo()
        for turn in fetched {
            guard let id = turn["id"]?.stringValue else { continue }
            for item in turn["items"]?.arrayValue ?? [] { history.note(item: item, turnID: id, completed: true) }
        }
        history.leaveOutUndoneTurns(undoneMessageIDs)
        let known = Set(turns.map(\.id))
        turns = history.turns.filter { !known.contains($0.id) } + turns
    }

    // See docs/notes/implementation-notes.md#codex-undo
    private mutating func leaveOutUndoneTurns(_ undone: Set<UUID>) {
        let allFound = undone.isSubset(of: turns.reduce(into: []) { $0.formUnion($1.messageIDs) })
        var followsUndone = false
        for index in turns.indices {
            if !turns[index].messageIDs.isDisjoint(with: undone) {
                turns[index].patches = []
                followsUndone = true
            } else if !turns[index].patches.isEmpty {
                if !turns[index].messageIDs.isEmpty { followsUndone = false }
                turns[index].isUnclear = followsUndone || !allFound
            }
        }
    }

    func knows(_ messageID: UUID) -> Bool {
        turns.contains { $0.messageIDs.contains(messageID) }
    }

    // MARK: - Undoing

    /// Reverses every change from the message's turn on, or none of them.
    mutating func undo(before messageID: UUID, preview: Bool, folder: String) -> FileUndo {
        guard let first = turns.firstIndex(where: { $0.messageIDs.contains(messageID) }) else {
            return FileUndo(canUndo: false, files: [], error: "Codex has no record of this message.")
        }
        let changes = turns[first...].flatMap(\.patches).flatMap(\.changes)
        guard !turns[first...].contains(where: \.isUnclear) else {
            return FileUndo(canUndo: false, files: Self.paths(changes),
                            error: "Shuttle can't tell from Codex's history which of these changes were already undone.")
        }
        var files = FileStates()
        var refused: Set<String> = []
        for change in changes.reversed() where !refused.contains(change.fileChange.path) {
            if !files.reverse(change) { refused.insert(change.fileChange.path) }
        }
        guard refused.isEmpty else {
            let names = Self.paths(changes.filter { refused.contains($0.fileChange.path) })
                .map { CodexItems.display($0, cwd: folder) }
            return FileUndo(canUndo: false, files: Self.paths(changes),
                            error: "These files changed since: " + names.joined(separator: ", "))
        }
        let touched = files.changedPaths
        let restored = Self.paths(changes.filter { change in
            touched.contains(change.path) || change.movePath.map(touched.contains) == true
        })
        guard !preview else { return FileUndo(canUndo: true, files: restored, error: nil) }
        if let failure = files.write(with: writeFile) {
            var error = "\(CodexItems.display(failure.path, cwd: folder)) could not be restored: \(failure.reason)"
            if !failure.leftChanged.isEmpty {
                error += " These files were left changed: "
                    + failure.leftChanged.map { CodexItems.display($0, cwd: folder) }.joined(separator: ", ")
            }
            return FileUndo(canUndo: false, files: restored, error: error)
        }
        // So a later undo does not reverse them again.
        for index in turns.indices[first...] { turns[index].patches = [] }
        return FileUndo(canUndo: true, files: restored, error: nil)
    }

    static func writeInPlace(_ content: Data?, _ path: String) throws {
        let url = URL(fileURLWithPath: path)
        guard let content else { return try FileManager.default.removeItem(at: url) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // In place, so the file keeps its permissions and a symlink stays one.
        try content.write(to: url)
    }

    /// Each path once, as the thread's rows name it.
    private static func paths(_ changes: [CodexItems.Change]) -> [String] {
        var seen: Set<String> = []
        return changes.map(\.fileChange.path).filter { seen.insert($0).inserted }
    }
}

// MARK: - Files

/// The files an undo touches, changed in memory first.
private struct FileStates {
    enum Content: Equatable {
        case absent
        case bytes([UInt8])
        case unreadable
    }

    struct Failure {
        let path: String
        let reason: String
        /// Files the undo could not put back either.
        let leftChanged: [String]
    }

    private var onDisk: [String: Content] = [:]
    private var current: [String: Content] = [:]

    var changedPaths: Set<String> { Set(current.keys.filter { current[$0] != onDisk[$0] }) }

    /// False when the file is not exactly as the change left it.
    mutating func reverse(_ change: CodexItems.Change) -> Bool {
        let content = content(change.path)
        let recorded = Content.bytes(Array(change.diff.utf8))
        switch change.kind {
        case "add":
            guard content == recorded else { return false }
            current[change.path] = .absent
        case "delete":
            guard content == .absent else { return false }
            current[change.path] = recorded
        case "update":
            let target = change.movePath ?? change.path
            guard case .bytes(let bytes) = self.content(target),
                  let old = LinePatch(change.diff, isMove: change.movePath != nil)?.reversed(bytes) else { return false }
            if target != change.path {
                guard content == .absent else { return false }
                current[target] = .absent
            }
            current[change.path] = .bytes(old)
        default:
            return false
        }
        return true
    }

    private mutating func content(_ path: String) -> Content {
        if let known = current[path] { return known }
        let read = Self.read(path)
        onDisk[path] = read
        current[path] = read
        return read
    }

    private static func read(_ path: String) -> Content {
        var info = stat()
        guard lstat(path, &info) == 0 else { return errno == ENOENT || errno == ENOTDIR ? .absent : .unreadable }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return .unreadable }
        return .bytes(Array(data))
    }

    /// nil once every file is written; on a failure the files written before it go back.
    func write(with writeFile: (Data?, String) throws -> Void) -> Failure? {
        var written: [String] = []
        for path in changedPaths.sorted() {
            do {
                written.append(path)
                try Self.write(current[path] ?? .unreadable, to: path, with: writeFile)
            } catch {
                for path in written { try? Self.write(onDisk[path] ?? .unreadable, to: path, with: writeFile) }
                return Failure(path: path, reason: error.localizedDescription,
                               leftChanged: written.filter { Self.read($0) != onDisk[$0] })
            }
        }
        return nil
    }

    private static func write(_ content: Content, to path: String, with writeFile: (Data?, String) throws -> Void)
        throws {
        switch content {
        case .absent:
            if read(path) != .absent { try writeFile(nil, path) }
        case .bytes(let bytes):
            try writeFile(Data(bytes), path)
        case .unreadable:
            break
        }
    }
}

// MARK: - Hunks

/// A unified diff as bytes, so line endings and a missing final newline survive.
private struct LinePatch {
    private typealias Line = ArraySlice<UInt8>

    private struct Side {
        let start: Int
        let count: Int
        var lines: [Line] = []

        mutating func dropFinalNewline() {
            if let last = lines.popLast() { lines.append(last.dropLast()) }
        }
    }

    private struct Hunk {
        var old: Side
        var new: Side
        /// Only the end of the file leaves a hunk without context after its last change.
        var endsTheFile = false

        var isComplete: Bool { old.lines.count == old.count && new.lines.count == new.count }
    }

    private var hunks: [Hunk] = []

    /// nil when the diff can't be read in full. A move's diff may name its target after the hunks.
    init?(_ diff: String, isMove: Bool) {
        var lastSides: (old: Bool, new: Bool) = (false, false)
        for line in Self.lines(Array(diff.utf8)) {
            if hunks.last?.isComplete ?? true, line.starts(with: Array("@@".utf8)) {
                guard let hunk = Self.header(line) else { return nil }
                hunks.append(hunk)
                continue
            }
            let isMarker = line.first == UInt8(ascii: "\\")
            guard let index = hunks.indices.last, isMarker || !hunks[index].isComplete else {
                let isBlank = line.allSatisfy { $0 == UInt8(ascii: "\n") }
                guard isBlank || (isMove && line.starts(with: Array("Moved to:".utf8))) else { return nil }
                continue
            }
            if isMarker {
                if lastSides.old { hunks[index].old.dropFinalNewline() }
                if lastSides.new { hunks[index].new.dropFinalNewline() }
                continue
            }
            switch line.first {
            case UInt8(ascii: " "): lastSides = (true, true)
            case UInt8(ascii: "-"): lastSides = (true, false)
            case UInt8(ascii: "+"): lastSides = (false, true)
            default: return nil
            }
            if lastSides.old { hunks[index].old.lines.append(line.dropFirst()) }
            if lastSides.new { hunks[index].new.lines.append(line.dropFirst()) }
            hunks[index].endsTheFile = !(lastSides.old && lastSides.new)
        }
        guard hunks.allSatisfy(\.isComplete) else { return nil }
    }

    /// `bytes` before the change; nil when a hunk's result is not where the change left it.
    func reversed(_ bytes: [UInt8]) -> [UInt8]? {
        var lines = Self.lines(bytes)
        let count = lines.count
        for hunk in hunks.reversed() {
            // An empty side names the line before it.
            let first = hunk.new.count == 0 ? hunk.new.start : hunk.new.start - 1
            let end = first + hunk.new.count
            guard first >= 0, end <= lines.count, !hunk.endsTheFile || end == count,
                  lines[first..<end].elementsEqual(hunk.new.lines) else { return nil }
            lines.replaceSubrange(first..<end, with: hunk.old.lines)
        }
        return Array(lines.joined())
    }

    /// Each line with its newline.
    private static func lines(_ bytes: [UInt8]) -> [Line] {
        var lines: [Line] = []
        var start = 0
        for index in bytes.indices where bytes[index] == UInt8(ascii: "\n") {
            lines.append(bytes[start...index])
            start = index + 1
        }
        if start < bytes.count { lines.append(bytes[start...]) }
        return lines
    }

    private static func header(_ line: Line) -> Hunk? {
        let text = String(decoding: line, as: UTF8.self)
        guard let match = text.firstMatch(of: /^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@/),
              let oldStart = Int(match.1), let newStart = Int(match.3) else { return nil }
        return Hunk(old: Side(start: oldStart, count: match.2.flatMap { Int($0) } ?? 1),
                    new: Side(start: newStart, count: match.4.flatMap { Int($0) } ?? 1))
    }
}
