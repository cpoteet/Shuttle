import Foundation
import ShuttleCore
import Testing
@testable import ClaudeEngine

// See docs/notes/implementation-notes.md#fixture-replay-exceptions
@MainActor
@Suite struct FixtureReplayTests {
    /// Every `claude-*.ndjson` stdout capture (not the `*.sent.ndjson` host side).
    nonisolated static let fixtures: [String] = {
        let urls = Bundle.module.urls(forResourcesWithExtension: "ndjson", subdirectory: "Fixtures") ?? []
        return urls.map { $0.deletingPathExtension().lastPathComponent }
            .filter { $0.hasPrefix("claude-") && !$0.hasSuffix(".sent") }
            .sorted()
    }()

    /// The turn is open and these task ids are still running.
    struct Leftover: Equatable {
        var turnRunning: Bool
        var runningTaskIDs: [String]
    }

    /// Fixtures captured before all their work finished.
    nonisolated static let exceptions: [String: Leftover] = [:]

    @Test func everyStdoutFixtureIsReplayed() {
        // A lost resource bundle must not pass vacuously.
        #expect(Self.fixtures.count >= 34, "found \(Self.fixtures)")
    }

    @Test(arguments: fixtures)
    func fixtureEndsWithNoOpenTurnAndNoRunningTask(_ name: String) throws {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "ndjson", subdirectory: "Fixtures"))
        let model = SessionModel(now: { Date(timeIntervalSince1970: 0) })
        var mapper = ClaudeEventMapper()
        var buffer = NDJSONLineBuffer()

        let data = try Data(contentsOf: url)
        // A capture with no init line had no message sent: the CLI starts no session until one is.
        let hadMessage = FixtureLine.lines(data).contains {
            if case .systemInit = ClaudeWireEvent.decode($0) { true } else { false }
        }
        // In stream-json input mode the CLI does nothing until the host sends a message.
        if hadMessage { mapper.userMessageSent(id: UUID().uuidString.lowercased()).forEach(model.apply) }
        // Odd-sized chunks, so lines also arrive split across reads.
        var offset = 0
        while offset < data.count {
            let end = min(offset + 997, data.count)
            for line in buffer.append(data.subdata(in: offset..<end)) { mapper.map(line: line).forEach(model.apply) }
            offset = end
        }
        if let rest = buffer.finish() { mapper.map(line: rest).forEach(model.apply) }

        let leftover = Leftover(turnRunning: model.isTurnRunning,
                                runningTaskIDs: model.tasks.filter { $0.status == .running }.map(\.id))
        #expect(!hadMessage || model.sessionID != nil, "no session id in \(name)")
        #expect(leftover == Self.exceptions[name] ?? Leftover(turnRunning: false, runningTaskIDs: []),
                "\(name) ends with work still open")
    }
}
