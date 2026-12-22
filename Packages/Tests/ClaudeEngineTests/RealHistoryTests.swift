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
        let scratch = ["-superpowers-spikes-runs-", "shuttle-record-"]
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
        var entryCount = 0
        var otherTypes: Set<String> = []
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
            otherTypes.formUnion(types.subtracting(Self.readTypes))
            if types.isSuperset(of: ["user", "assistant"]) {
                #expect(!entries.isEmpty, "session \(index + 1) of \(files.count) has messages but read as empty")
            }
        }
        print("REAL HISTORY claude: \(files.count) sessions, \(entryCount) entries, "
            + "\(otherTypes.count) line types the reader skips")
    }
}
