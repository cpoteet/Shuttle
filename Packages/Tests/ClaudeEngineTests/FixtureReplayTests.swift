import Foundation
import ShuttleCore
import Testing
@testable import ClaudeEngine

/// Replays every captured stdout fixture through the whole decode path (line buffer, event
/// mapper, session model) and checks that the capture ends with no turn open and no task
/// still running. A fixture that legitimately ends mid-work goes in `exceptions`, with its
/// reason and the exact leftover state, rather than loosening the check.
@MainActor
@Suite struct FixtureReplayTests {
    /// Every `claude-*.ndjson` stdout capture (not the `*.sent.ndjson` host side).
    nonisolated static let fixtures: [String] = {
        let urls = Bundle.module.urls(forResourcesWithExtension: "ndjson", subdirectory: "Fixtures") ?? []
        return urls.map { $0.deletingPathExtension().lastPathComponent }
            .filter { $0.hasPrefix("claude-") && !$0.hasSuffix(".sent") }
            .sorted()
    }()

    /// What a fixture that ends mid-work leaves behind: the turn is open, and these task ids
    /// are still running.
    struct Leftover: Equatable {
        var turnRunning: Bool
        var runningTaskIDs: [String]
    }

    /// Fixtures captured before all their work finished. None so far.
    nonisolated static let exceptions: [String: Leftover] = [:]

    @Test func everyStdoutFixtureIsReplayed() {
        // 28 captures at the time of writing; a lost resource bundle must not pass vacuously.
        #expect(Self.fixtures.count >= 28, "found \(Self.fixtures)")
    }

    @Test(arguments: fixtures)
    func fixtureEndsWithNoOpenTurnAndNoRunningTask(_ name: String) throws {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "ndjson", subdirectory: "Fixtures"))
        let model = SessionModel(now: { Date(timeIntervalSince1970: 0) })
        var mapper = ClaudeEventMapper()
        var buffer = NDJSONLineBuffer()

        // Every capture begins with a message the host sent: in stream-json input mode the CLI
        // does nothing until one arrives.
        mapper.userMessageSent().forEach(model.apply)
        // Odd-sized chunks, so lines also arrive split across reads.
        let data = try Data(contentsOf: url)
        var offset = 0
        while offset < data.count {
            let end = min(offset + 997, data.count)
            for line in buffer.append(data.subdata(in: offset..<end)) { mapper.map(line: line).forEach(model.apply) }
            offset = end
        }
        if let rest = buffer.finish() { mapper.map(line: rest).forEach(model.apply) }

        let leftover = Leftover(turnRunning: model.isTurnRunning,
                                runningTaskIDs: model.tasks.filter { $0.status == .running }.map(\.id))
        #expect(model.sessionID != nil, "no session id in \(name)")
        #expect(leftover == Self.exceptions[name] ?? Leftover(turnRunning: false, runningTaskIDs: []),
                "\(name) ends with work still open")
    }
}
