import Foundation
import ShuttleCore
import Synchronization

/// What the desktop app keeps about its sessions. The files are its own, so whatever is missing in them is no record.
// See docs/notes/implementation-notes.md#session-records-of-the-desktop-app
final class ClaudeDesktopSessions: Sendable {
    static let defaultRoot = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Claude/claude-code-sessions", isDirectory: true)

    private struct Record: Sendable, Codable {
        var sessionID: String?
        var title: String?
        var seenAt: Date?
        /// As the desktop app names it.
        var parent: String?
        var isSideChat = false
    }

    private struct File: Sendable, Codable {
        let stamp: FileStamp
        let record: Record?
        /// The file couldn't be read, so `record` is what it said before.
        var isUnread = false
    }

    /// Fewer than this are read again at the next launch, rather than all written again now.
    private static let readsWorthSaving = 20

    private struct State {
        /// By path.
        var files: [String: File] = [:]
        var records = CompanionRecords()
        var isCurrent = false
        var filesRead = 0
    }

    private let root: String
    private let cache: URL?
    private let state = Mutex(State())
    /// Held for a whole reading, so a second caller waits for it instead of reading every file too.
    private let isCacheLoaded = Mutex(false)

    init(root: URL, cache: URL? = nil) {
        self.root = root.path(percentEncoded: false)
        self.cache = cache
    }

    /// For tests.
    var filesRead: Int { state.withLock { $0.filesRead } }

    func records() -> CompanionRecords {
        isCacheLoaded.withLock { isLoaded in
            if !isLoaded { loadCache() }
            isLoaded = true
            return readRecords()
        }
    }

    private func loadCache() {
        guard let cache, let data = try? Data(contentsOf: cache),
              let files = try? JSONDecoder().decode([String: File].self, from: data) else { return }
        state.withLock { state in state.files.merge(files) { known, _ in known } }
    }

    /// Only for this user: it holds the sessions' titles.
    private func saveCache(_ files: [String: File]) {
        guard let cache, let data = try? JSONEncoder().encode(files.filter { !$0.value.isUnread }) else { return }
        try? FileManager.default.createDirectory(at: cache.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard (try? data.write(to: cache, options: .atomic)) != nil else { return }
        chmod(cache.path(percentEncoded: false), 0o600)
    }

    private func readRecords() -> CompanionRecords {
        let listed = Self.folders(in: root).flatMap(Self.sessionFiles)
        let known = state.withLock { $0.files }
        let changed = listed.filter { known[$0.path]?.stamp != $0.stamp }
        let read = changed.map { path, stamp in
            (path, Self.file(at: path, stamp: stamp, known: known[path]))
        }
        let (records, files) = state.withLock { state in
            if !read.isEmpty || listed.count != state.files.count {
                let present = Set(listed.map(\.path))
                state.files = state.files.filter { present.contains($0.key) }
                for (path, file) in read { state.files[path] = file }
                state.filesRead += read.count
                state.isCurrent = false
            }
            if !state.isCurrent {
                state.records = Self.records(of: state.files)
                state.isCurrent = true
            }
            return (state.records, state.files)
        }
        // A deleted session leaves the cache at once.
        if read.count >= Self.readsWorthSaving || known.keys.contains(where: { files[$0] == nil }) { saveCache(files) }
        return records
    }

    /// The agent's id for a session the desktop app calls `local`.
    func sessionID(forLocal local: String) -> (id: String, title: String)? {
        guard local.hasPrefix(Self.prefix), !local.contains("/") else { return nil }
        for folder in Self.folders(in: root) {
            let path = "\(folder)/\(local)\(Self.suffix)"
            guard let stamp = Self.stamp(of: path) else { continue }
            let record = record(at: path, stamp: stamp)
            if let id = record?.sessionID { return (id, record?.title ?? "") }
        }
        return nil
    }

    /// Who started the session with this CLI id.
    func parent(ofSession id: String) -> (id: String, title: String)? {
        guard let parentID = records().links[id]?.parentID else { return nil }
        let title = state.withLock { $0.files.values.first { $0.record?.sessionID == parentID }?.record?.title }
        return (parentID, title ?? "")
    }

    private func record(at path: String, stamp: FileStamp) -> Record? {
        let known = state.withLock { $0.files[path] }
        if let known, known.stamp == stamp { return known.record }
        let file = Self.file(at: path, stamp: stamp, known: known)
        state.withLock { state in
            state.files[path] = file
            state.filesRead += 1
            state.isCurrent = false
        }
        return file.record
    }

    private static func file(at path: String, stamp: FileStamp, known: File?) -> File {
        let record = read(path)
        return File(stamp: stamp, record: record ?? known?.record, isUnread: record == nil)
    }

    private static func records(of files: [String: File]) -> CompanionRecords {
        var byLocal: [String: String] = [:]
        for (path, file) in files {
            guard let id = file.record?.sessionID else { continue }
            byLocal[String((path as NSString).lastPathComponent.dropLast(suffix.count))] = id
        }
        var records = CompanionRecords()
        for file in files.values {
            guard let record = file.record, let id = record.sessionID else { continue }
            if let seenAt = record.seenAt { records.seenAt[id] = seenAt }
            if let parent = record.parent.flatMap({ byLocal[$0] }) {
                records.links[id] = SessionLink(parentID: parent, isSideChat: record.isSideChat)
            }
        }
        return records
    }

    // MARK: - Files

    private static let prefix = "local_"
    private static let suffix = ".json"

    /// `<root>/<account>/<organization>`.
    private static func folders(in root: String) -> [String] {
        names(in: root) { !$0.hasPrefix(".") }.flatMap { account in
            names(in: "\(root)/\(account)") { !$0.hasPrefix(".") }.map { "\(root)/\(account)/\($0)" }
        }
    }

    private static func sessionFiles(in folder: String) -> [(path: String, stamp: FileStamp)] {
        names(in: folder) { $0.hasPrefix(prefix) && $0.hasSuffix(suffix) }.compactMap { name in
            let path = "\(folder)/\(name)"
            return stamp(of: path).map { (path, $0) }
        }
    }

    private static func names(in folder: String, where isWanted: (String) -> Bool) -> [String] {
        guard let directory = opendir(folder) else { return [] }
        defer { closedir(directory) }
        var names: [String] = []
        let nameOffset = MemoryLayout<dirent>.offset(of: \.d_name) ?? 0
        while let entry = readdir(directory) {
            let bytes = UnsafeRawBufferPointer(start: UnsafeRawPointer(entry) + nameOffset,
                                               count: Int(entry.pointee.d_namlen))
            let name = String(decoding: bytes, as: UTF8.self)
            if isWanted(name) { names.append(name) }
        }
        return names
    }

    private static func stamp(of path: String) -> FileStamp? {
        var info = stat()
        guard stat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        let modified = Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9
        return FileStamp(modified: Date(timeIntervalSince1970: modified), size: Int(info.st_size))
    }

    /// nil when the file isn't a whole JSON object.
    private static func read(_ path: String) -> Record? {
        autoreleasepool {
            guard let data = FileManager.default.contents(atPath: path),
                  let fields = JSONFields.read(["cliSessionId", "title", "lastFocusedAt", "spawnedFrom"], in: data)
            else { return nil }
            let decoder = JSONDecoder()
            func value<Value: Decodable>(_ type: Value.Type, _ name: String) -> Value? {
                fields[name].flatMap { try? decoder.decode(type, from: $0) }
            }
            let origin = value(Origin.self, "spawnedFrom")
            return Record(sessionID: value(String.self, "cliSessionId"), title: value(String.self, "title"),
                          seenAt: value(Double.self, "lastFocusedAt").map { Date(timeIntervalSince1970: $0 / 1000) },
                          parent: origin?.sessionId, isSideChat: origin?.btw ?? false)
        }
    }

    private struct Origin: Decodable {
        let sessionId: String?
        let btw: Bool?

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            sessionId = container.lenient(String.self, forKey: .sessionId)
            btw = container.lenient(Bool.self, forKey: .btw)
        }

        enum CodingKeys: String, CodingKey { case sessionId, btw }
    }
}

/// Finds a few fields of a large JSON object without decoding the rest.
enum JSONFields {
    /// The values of the object's own `names`, not of the objects inside it; nil when `data` isn't one whole object.
    static func read(_ names: Set<String>, in data: Data) -> [String: Data]? {
        data.withUnsafeBytes { raw in
            var scanner = Scanner(bytes: raw.bindMemory(to: UInt8.self))
            var found: [String: Data] = [:]
            guard scanner.take(UInt8(ascii: "{")) else { return nil }
            if scanner.take(UInt8(ascii: "}")) { return found }
            repeat {
                guard let name = scanner.value(), name.count >= 2, scanner.take(UInt8(ascii: ":")),
                      let value = scanner.value() else { return nil }
                let key = String(decoding: scanner.bytes[name].dropFirst().dropLast(), as: UTF8.self)
                if names.contains(key) { found[key] = Data(scanner.bytes[value]) }
            } while scanner.take(UInt8(ascii: ","))
            return scanner.take(UInt8(ascii: "}")) ? found : nil
        }
    }

    private struct Scanner {
        let bytes: UnsafeBufferPointer<UInt8>
        private var at = 0

        init(bytes: UnsafeBufferPointer<UInt8>) { self.bytes = bytes }

        /// Skips white space, then `byte` when it is next.
        mutating func take(_ byte: UInt8) -> Bool {
            while at < bytes.count, bytes[at] <= 0x20 { at += 1 }
            guard at < bytes.count, bytes[at] == byte else { return false }
            at += 1
            return true
        }

        mutating func value() -> Range<Int>? {
            while at < bytes.count, bytes[at] <= 0x20 { at += 1 }
            let start = at
            var depth = 0
            while at < bytes.count {
                switch bytes[at] {
                case UInt8(ascii: "\""):
                    guard skipString() else { return nil }
                    if depth == 0 { return start..<at }
                    continue
                case UInt8(ascii: "{"), UInt8(ascii: "["): depth += 1
                case UInt8(ascii: "}"), UInt8(ascii: "]"):
                    if depth == 0 { return start < at ? start..<at : nil }
                    depth -= 1
                    if depth == 0 {
                        at += 1
                        return start..<at
                    }
                case UInt8(ascii: ","), UInt8(ascii: ":"):
                    if depth == 0 { return start < at ? start..<at : nil }
                default: break
                }
                at += 1
            }
            return nil
        }

        private mutating func skipString() -> Bool {
            let start = at + 1
            var from = start
            while from < bytes.count, let base = bytes.baseAddress,
                  let quote = memchr(base + from, 0x22, bytes.count - from) {
                let end = UnsafeRawPointer(base).distance(to: UnsafeRawPointer(quote))
                var slash = end
                while slash > start, bytes[slash - 1] == UInt8(ascii: "\\") { slash -= 1 }
                if (end - slash).isMultiple(of: 2) {
                    at = end + 1
                    return true
                }
                from = end + 1
            }
            return false
        }
    }
}
