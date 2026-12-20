import Foundation
import Synchronization
import Testing
@testable import ShuttleCore

struct HistoryWatcherTests {
    @Test func fileWriteIsReported() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "ShuttleHistoryWatcherTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let reported = Mutex<[String]>([])
        let watcher = HistoryWatcher(latency: .milliseconds(100)) { paths in
            reported.withLock { $0 += paths }
        }
        defer { watcher.stop() }
        watcher.watch([directory])

        let file = directory.appending(path: "session.jsonl")
        let deadline = ContinuousClock.now + .seconds(3)
        var line = 0
        while ContinuousClock.now < deadline,
              !reported.withLock({ $0.contains { $0.hasSuffix("/session.jsonl") } }) {
            line += 1
            try Data("{\"line\":\(line)}\n".utf8).write(to: file)
            try await Task.sleep(for: .milliseconds(100))
        }
        let paths = reported.withLock { $0 }
        #expect(paths.contains(HistoryWatcher.canonicalPath(file)))
    }

    @Test func canonicalPathResolvesLinksAndMissingTails() {
        #expect(HistoryWatcher.canonicalPath(URL(fileURLWithPath: "/tmp")) == "/private/tmp")
        #expect(HistoryWatcher.canonicalPath(URL(fileURLWithPath: "/tmp/shuttle-missing/a/", isDirectory: true))
            == "/private/tmp/shuttle-missing/a")
    }
}
