import Foundation
import ShuttleCore
import Testing
@testable import ClaudeEngine

// See docs/notes/implementation-notes.md#session-records-of-the-desktop-app
@Suite(.enabled(if: ProcessInfo.processInfo.environment["SHUTTLE_REAL_HISTORY"] == "1"))
struct DesktopFilesTests {
    /// Reads only, and prints counts, never content. Nothing here fails: the files aren't the CLI's.
    @Test func thisMacsFilesStillGiveLinks() {
        let root = ClaudeDesktopSessions.defaultRoot
        let files = (FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?.allObjects ?? [])
            .compactMap { $0 as? URL }
            .filter { $0.lastPathComponent.hasPrefix("local_") && $0.pathExtension == "json" }
        guard !files.isEmpty else {
            print("DESKTOP FILES ok: none on this Mac")
            return
        }
        let mention = BytePattern(#""spawnedFrom""#)
        func fields(_ file: URL) -> [String: Any]? {
            (try? Data(contentsOf: file)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        }
        var expected: [String: String] = [:]
        var withParent = 0
        for file in files {
            autoreleasepool {
                guard let data = try? Data(contentsOf: file), mention.isIn(data), let child = fields(file),
                      let origin = child["spawnedFrom"] as? [String: Any],
                      let parent = origin["sessionId"] as? String else { return }
                withParent += 1
                let parentFile = file.deletingLastPathComponent().appendingPathComponent("\(parent).json")
                guard let id = child["cliSessionId"] as? String,
                      let parentID = fields(parentFile)?["cliSessionId"] as? String else { return }
                expected[id] = parentID
            }
        }
        let read = ClaudeDesktopSessions(root: root).records()
        let links = read.links.mapValues(\.parentID)
        if links.isEmpty {
            print("DESKTOP FILES warning: \(files.count) sessions and no link, \(withParent) name a parent")
        } else if links != expected || read.seenAt.isEmpty {
            print("DESKTOP FILES warning: \(links.count) links read, \(expected.count) in the files, "
                + "\(read.seenAt.count) with a last look")
        } else {
            print("DESKTOP FILES ok: \(links.count) links in \(files.count) sessions, "
                + "\(read.seenAt.count) with a last look")
        }
    }
}
