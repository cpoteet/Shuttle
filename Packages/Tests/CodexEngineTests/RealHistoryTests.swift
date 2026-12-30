import Foundation
import ShuttleCore
import Testing
@testable import CodexEngine

// See docs/notes/implementation-notes.md#cli-checks
@Suite(.enabled(if: ProcessInfo.processInfo.environment["SHUTTLE_REAL_HISTORY"] == "1"))
struct RealHistoryTests {
    /// The working folders of the newest `count` saved files, read from the first line of each.
    private static func newestFolders(_ count: Int) -> [URL] {
        let root = CodexEngine.userCodexHome.appendingPathComponent("sessions", isDirectory: true)
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys) else { return [] }
        var files: [(URL, Date)] = []
        for case let file as URL in walker where file.pathExtension == "jsonl" {
            let date = (try? file.resourceValues(forKeys: Set(keys)).contentModificationDate) ?? .distantPast
            files.append((file, date))
        }
        var folders: [String] = []
        for (file, _) in files.sorted(by: { $0.1 > $1.1 }).prefix(count) {
            guard let handle = try? FileHandle(forReadingFrom: file) else { continue }
            defer { try? handle.close() }
            let head = (try? handle.read(upToCount: 1 << 20)) ?? Data()
            guard let line = head.split(separator: UInt8(ascii: "\n")).first,
                  let meta = try? JSONDecoder().decode(JSONValue.self, from: Data(line)),
                  let cwd = meta["payload"]?["cwd"]?.stringValue, !folders.contains(cwd) else { continue }
            folders.append(cwd)
        }
        return folders.map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    /// Reads only, through the installed server, and prints counts, never content.
    @Test(.timeLimit(.minutes(3)))
    func newestThreadsOpen() async throws {
        // Many files are one-off runs and subagents, which the server doesn't list, so look well past five.
        let folders = Self.newestFolders(200)
        let engine = CodexEngine(executableOverride: LiveCodex.executable)
        let newest = try await engine.sessions(in: folders).sorted { $0.updatedAt > $1.updatedAt }.prefix(5)
        guard !newest.isEmpty else {
            print("REAL HISTORY codex: nothing to check, no saved thread found")
            return
        }
        var entryCount = 0
        var messages: [UserMessage] = []
        var passages = 0
        for thread in newest {
            let entries = try await engine.history(of: thread.id, in: thread.folder)
            entryCount += entries.count
            passages += SearchPassage.all(in: entries).count
            messages += entries.compactMap { if case .userMessage(let message) = $0 { message } else { nil } }
        }
        let timed = messages.filter { $0.sentAt != nil }.count
        // Codex leaves the time out of some; see docs/notes/implementation-notes.md#cli-checks
        try #require(!messages.isEmpty, "\(newest.count) threads and no message read")
        try #require(timed > 0, "none of \(messages.count) messages has a time")
        try #require(passages > messages.count, "a search finds only \(passages) texts")
        print("REAL HISTORY codex: \(newest.count) threads, \(entryCount) entries, \(passages) texts to search, "
            + "\(timed) of \(messages.count) messages with a time")
    }

    /// Reads only, and prints counts.
    @Test(.timeLimit(.minutes(2)))
    func savedThreadsHaveTheirContext() async throws {
        let engine = CodexEngine(executableOverride: LiveCodex.executable)
        let newest = try await engine.sessions(in: Self.newestFolders(200)).sorted { $0.updatedAt > $1.updatedAt }.prefix(5)
        guard !newest.isEmpty else {
            print("REAL HISTORY codex context: nothing to check, no saved thread found")
            return
        }
        var read = 0
        for thread in newest {
            let usage = await engine.savedContextUsage(of: thread.id, in: thread.folder, runFolder: thread.folder, model: nil)
            if let usage, usage.usedTokens > 0 { read += 1 }
        }
        // A thread without a reply has none.
        #expect(read > 0, "none of \(newest.count) threads has a readable context")
        print("REAL HISTORY codex context: read for \(read) of \(newest.count) threads")
    }
}
