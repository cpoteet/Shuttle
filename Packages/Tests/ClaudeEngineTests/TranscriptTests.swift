import Foundation
import ShuttleCore
import Testing
@testable import ClaudeEngine

/// A subagent's transcript file read as a thread (spike Q13 §3).
@MainActor
@Suite struct TranscriptTests {
    private static func fixture() throws -> URL {
        try #require(Bundle.module.url(forResource: "claude-p5-subagent-transcript", withExtension: "jsonl",
                                       subdirectory: "Fixtures"))
    }

    private static func withTempFolder(_ body: (URL) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("shuttle-transcript-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await body(folder)
    }

    private static func row(_ entry: HistoryEntry) -> String? {
        switch entry {
        case .userMessage(let message): "user: " + String(message.text.prefix(21))
        case .event(.toolCall(let call)): "call \(call.name) \(call.id.suffix(6))"
        case .event(.toolResult(let result)): "result \(result.toolCallID.suffix(6))"
        case .event(.assistantText(_, let text)): "text: " + String(text.prefix(20))
        default: nil
        }
    }

    @Test func transcriptReadsSidechainLines() async throws {
        try await Self.withTempFolder { folder in
            let url = folder.appendingPathComponent("agent-a0d9d6c3bbaff3237.jsonl")
            try FileManager.default.copyItem(at: try Self.fixture(), to: url)
            let engine = ClaudeEngine(projectsRoot: folder, tasksRoot: folder)
            let entries = try await engine.transcript(.transcript(url))

            #expect(entries.compactMap(Self.row) == [
                "user: In the current folder",
                "call Read MR3iZY", "result MR3iZY",
                "call Read nZJio9", "result nZJio9",
                "call Bash EBt5n5", "result EBt5n5",
                "call Grep 8a1WbH", "result 8a1WbH",
                "call Bash ppP5Ez", "result ppP5Ez",
                "text: Both files are stubs",
            ])
            #expect(entries.first == .event(.turnStarted(.user)))
            #expect(!entries.contains { entry in
                switch entry {
                case .event(.modelChanged), .event(.checklist), .event(.compacted): true
                default: false
                }
            })

            let model = SessionModel(now: { Date(timeIntervalSince1970: 0) })
            model.loadHistory(entries)
            #expect(model.turns.count == 1)
            #expect(model.items.count == 7)

            let session = ClaudeHistoryReader.entries(from: try Data(contentsOf: url))
            #expect(session.compactMap(Self.row).isEmpty)
        }
    }

    @Test func logOutputHasNoTranscript() async throws {
        try await Self.withTempFolder { folder in
            let log = folder.appendingPathComponent("b1.output")
            try Data("line 1\n".utf8).write(to: log)
            let engine = ClaudeEngine(projectsRoot: folder, tasksRoot: folder)
            await #expect(throws: ClaudeEngineError.noTranscript) { try await engine.transcript(.log(log)) }
        }
    }

    @Test func unreadableTranscriptThrows() async throws {
        try await Self.withTempFolder { folder in
            let missing = folder.appendingPathComponent("agent-gone.jsonl")
            let engine = ClaudeEngine(projectsRoot: folder, tasksRoot: folder)
            await #expect(throws: ClaudeEngineError.transcriptUnreadable("agent-gone.jsonl")) {
                try await engine.transcript(.transcript(missing))
            }
            let error = ClaudeEngineError.transcriptUnreadable("agent-gone.jsonl")
            #expect(error.errorDescription == "This task's transcript could not be read (agent-gone.jsonl).")
        }
    }
}
