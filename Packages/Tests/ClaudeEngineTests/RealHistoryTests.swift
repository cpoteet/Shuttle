import Foundation
import ShuttleCore
import Testing
@testable import ClaudeEngine

// See docs/notes/implementation-notes.md#cli-checks
@Suite(.enabled(if: ProcessInfo.processInfo.environment["SHUTTLE_REAL_HISTORY"] == "1"))
struct RealHistoryTests {
    private static let readTypes: Set<String> = ["user", "assistant", "system", "attachment", "custom-title",
                                                 "ai-title"]

    private static func newestSessionFiles(_ count: Int) -> [URL] {
        let root = ClaudeEngine.defaultProjectsRoot
        // The live tests and the recorders leave one-turn sessions behind; they are not the user's work.
        let scratch = ["-superpowers-spikes-runs-", "-T-shuttle-record-", "-T-shuttle-test-", "-T-shuttle-nofolder-"]
        let projects = ((try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [])
            .filter { project in !scratch.contains { project.lastPathComponent.contains($0) } }
        let files = projects.flatMap { project in
            (try? FileManager.default.contentsOfDirectory(at: project,
                                                          includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        }.filter { $0.pathExtension == "jsonl" }
        func modified(_ file: URL) -> Date {
            (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        }
        return Array(files.sorted { modified($0) > modified($1) }.prefix(count))
    }

    /// Reads only, and prints counts and type names, never content.
    @Test func newestSessionsOpen() throws {
        let files = Self.newestSessionFiles(5)
        guard !files.isEmpty else {
            print("REAL HISTORY claude: nothing to check, no saved session found")
            return
        }
        var entryCount = 0
        var messages: [UserMessage] = []
        var otherTypes: Set<String> = []
        var passages = 0
        for (index, file) in files.enumerated() {
            let data = try Data(contentsOf: file, options: .mappedIfSafe)
            var types: Set<String> = []
            for line in FixtureLine.lines(data) {
                guard let object = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
                      let type = object["type"] as? String else { continue }
                types.insert(type)
            }
            let entries = ClaudeHistoryReader.entries(from: data)
            entryCount += entries.count
            passages += SearchPassage.all(in: entries).count
            messages += entries.compactMap { if case .userMessage(let message) = $0 { message } else { nil } }
            otherTypes.formUnion(types.subtracting(Self.readTypes))
            if types.isSuperset(of: ["user", "assistant"]) {
                #expect(!entries.isEmpty, "session \(index + 1) of \(files.count) has messages but read as empty")
            }
        }
        let timed = messages.filter { $0.sentAt != nil }.count
        try #require(!messages.isEmpty, "\(files.count) sessions and no message read")
        try #require(timed == messages.count, "\(messages.count - timed) of \(messages.count) messages have no time")
        try #require(passages > messages.count, "a search finds only \(passages) texts")
        print("REAL HISTORY claude: \(files.count) sessions, \(entryCount) entries, \(passages) texts to search, "
            + "\(timed) of \(messages.count) messages with a time, "
            + "\(otherTypes.count) line types the reader skips")
    }

    /// Through the installed CLI, without a message; prints numbers only.
    @Test(.timeLimit(.minutes(1)))
    func aSavedSessionsContextIsReadable() async throws {
        let saved = Self.newestSessionFiles(20).lazy.compactMap { file -> (file: URL, folder: URL)? in
            guard let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return nil }
            let lines = FixtureLine.lines(data).lazy.compactMap { try? JSONValue(parsing: $0) }
            guard let cwd = lines.compactMap({ $0["cwd"]?.stringValue }).first,
                  lines.contains(where: { $0["type"] == "assistant" }),
                  FileManager.default.fileExists(atPath: cwd) else { return nil }
            return (file, URL(fileURLWithPath: cwd, isDirectory: true))
        }.first
        guard let saved else {
            print("REAL HISTORY claude context: nothing to check, no saved session with a reply found")
            return
        }
        let engine = ClaudeEngine(executableOverride: LiveClaudeTests.executable)
        let id = saved.file.deletingPathExtension().lastPathComponent
        let usage = try #require(await engine.savedContextUsage(of: id, in: saved.folder, runFolder: saved.folder,
                                                                model: nil), "a saved session's context is not readable")
        #expect(usage.usedTokens > 0 && usage.windowTokens > 0)
        #expect(await engine.hasProcess(for: id) != nil, "the CLI's list of running sessions is not readable")
        print("REAL HISTORY claude context: \(usage.usedTokens) of \(usage.windowTokens) tokens")
    }
}
