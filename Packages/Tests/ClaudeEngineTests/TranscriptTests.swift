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
        case .event(.sessionLine(let line)): "\(line.kind) \(line.name): " + String(line.text.prefix(21))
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
                "brief the main conversation: In the current folder",
                "call Read MR3iZY", "result MR3iZY",
                "call Read nZJio9", "result nZJio9",
                "call Bash EBt5n5", "result EBt5n5",
                "call Grep 8a1WbH", "result 8a1WbH",
                "call Bash ppP5Ez", "result ppP5Ez",
                "text: Both files are stubs",
            ])
            #expect(!entries.contains { entry in
                switch entry {
                case .event(.checklist), .event(.compacted): true
                default: false
                }
            })

            let model = SessionModel(now: { Date(timeIntervalSince1970: 0) })
            model.loadHistory(entries)
            #expect(model.turns.count == 1)
            #expect(model.items.count == 7)
            #expect(model.model == "claude-haiku-5-5")

            let session = ClaudeHistoryReader.entries(from: try Data(contentsOf: url))
            #expect(session.compactMap(Self.row).isEmpty)
        }
    }

    // MARK: - Reports and messages

    private static func line(_ type: String, _ content: String, at second: Int, more: String = "") -> String {
        #"{"type":"\#(type)","isSidechain":true,"uuid":"\#(UUID().uuidString.lowercased())","#
            + #""timestamp":"2026-12-31T10:00:\#(second < 10 ? "0" : "")\#(second).000Z",\#(more)"#
            + #""message":{"role":"\#(type)","id":"m\#(second)","model":"claude-opus-5-6","content":\#(content)}}"#
    }

    private static func call(_ name: String, _ id: String, _ input: String, at second: Int) -> String {
        line("assistant", #"[{"type":"tool_use","id":"\#(id)","name":"\#(name)","input":\#(input)}]"#, at: second)
    }

    private static func result(_ id: String, at second: Int) -> String {
        line("user", #"[{"type":"tool_result","tool_use_id":"\#(id)","content":"ok"}]"#, at: second)
    }

    private static func entries(_ lines: [String]) -> [HistoryEntry] {
        ClaudeHistoryReader.transcriptEntries(from: Data(lines.joined(separator: "\n").utf8))
    }

    private static func model(_ entries: [HistoryEntry]) -> SessionModel {
        let model = SessionModel(now: { Date(timeIntervalSince1970: 0) })
        model.loadHistory(entries)
        return model
    }

    @Test func aHandedBackReportIsAReplyThatEndsItsTurn() {
        let entries = Self.entries([
            Self.line("user", #""Review it""#, at: 0),
            Self.call("Bash", "b1", #"{"command":"ls"}"#, at: 1), Self.result("b1", at: 2),
            Self.call("SubagentHandback", "h1", ##"{"message":"# Findings"}"##, at: 9), Self.result("h1", at: 9),
            Self.line("assistant", #"[{"type":"text","text":"I sent the report."}]"#, at: 10),
        ])
        #expect(entries.compactMap(Self.row) == ["brief the main conversation: Review it", "call Bash b1", "result b1",
                                                 "text: # Findings", "text: I sent the report."])
        let model = Self.model(entries)
        #expect(model.turns.map(\.itemIDs.count) == [2, 1])
        #expect(model.turns.first?.durationMs == 9_000)
    }

    @Test func anEmptyHandbackStaysACall() {
        let entries = Self.entries([Self.line("user", #""Go""#, at: 0),
                                    Self.call("SubagentHandback", "h1", #"{"message":" "}"#, at: 1),
                                    Self.result("h1", at: 2)])
        #expect(entries.compactMap(Self.row).suffix(2) == ["call SubagentHandback h1", "result h1"])
    }

    @Test func aLaterMessageFromTheMainAgentBeginsATurn() {
        let sent = #""The coordinator sent a message while you were working:\nFix round 1.\n\nTwo things.\n\nAddress this before completing your current task.""#
        let entries = Self.entries([
            Self.line("user", #""Review it""#, at: 0),
            Self.call("SubagentHandback", "h1", #"{"message":"Done"}"#, at: 3), Self.result("h1", at: 3),
            Self.line("user", #""<system-reminder>\nYour final report\n</system-reminder>""#, at: 4, more: #""isMeta":true,"#),
            Self.line("user", sent, at: 40, more: #""isMeta":true,"origin":{"kind":"coordinator"},"#),
            Self.call("SubagentHandback", "h2", #"{"message":"Fixed"}"#, at: 45), Self.result("h2", at: 45),
        ])
        #expect(entries.compactMap(Self.row) == ["brief the main conversation: Review it", "text: Done",
                                                 "received the main conversation: Fix round 1.\n\nTwo thi",
                                                 "text: Fixed"])
        #expect(Self.model(entries).turns.map(\.durationMs) == [3_000, 5_000])
        guard case .event(.sessionLine(let line))? = entries.first(where: { Self.row($0)?.hasPrefix("received") == true })
        else { return #expect(Bool(false), "no line") }
        #expect(line.text == "Fix round 1.\n\nTwo things.")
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
