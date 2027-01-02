import ClaudeEngine
import CodexEngine
import Foundation
import ShuttleCore
import Synchronization
import Testing

/// Claude in Calculator, through Codex. See docs/notes/implementation-notes.md#mac-apps-for-claude
@Suite struct LiveMacAppsTests {
    private static let environment = ProcessInfo.processInfo.environment
    private static let isEnabled = ["SHUTTLE_LIVE_CLAUDE", "SHUTTLE_LIVE_TESTS"].contains { environment[$0] == "1" }

    private static func executable(_ variable: String) -> URL? {
        environment[variable].map { URL(fileURLWithPath: $0) }
    }

    private struct Seen {
        var asked: [String] = []
        var calls: [ToolCall] = []
        var results: [ToolResult] = []
        var outcome: TurnOutcome?
    }

    /// Opens Calculator in the background and only reads it; any other app is refused.
    @Test(.enabled(if: isEnabled), .timeLimit(.minutes(3)))
    func liveClaudeUsesAnApp() async throws {
        let codex = CodexEngine(executableOverride: Self.executable("SHUTTLE_CODEX_EXECUTABLE"))
        try #require(await codex.appControl.state() == .ready, "needs the ChatGPT app's computer use")
        let claude = ClaudeEngine(executableOverride: Self.executable("SHUTTLE_CLAUDE_EXECUTABLE"),
                                  appControl: codex.appControl)
        let folder = FileManager.default.temporaryDirectory.appending(path: "shuttle-live-apps-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let session = try await claude.open(SessionRequest(folder: folder, model: "sonnet", permissionMode: "auto",
                                                           usesMacApps: true))
        let before = Self.servers()
        try await session.send(UserInput(text: "Look at the Calculator app with the tool for Mac apps and take a picture "
            + "of it. Press nothing. Then reply with the single word done."))
        var seen = Seen()
        for await event in session.events {
            switch event {
            case .approvalRequested(let request):
                guard case .tool(let name, _, _, _, _) = request.kind else { continue }
                seen.asked.append(name)
                try await session.respond(to: request.id, with: name.contains("\"Calculator\"") ? .allowForSession
                    : .deny(message: nil, interrupt: true))
            case .toolCall(let call): seen.calls.append(call)
            case .toolResult(let result): seen.results.append(result)
            case .turnFinished(let usage): seen.outcome = usage.outcome
            default: break
            }
            if seen.outcome != nil { break }
        }
        #expect(seen.outcome == .completed)
        #expect(seen.asked == ["Allow Computer Use to use \"Calculator\"?"], "asked: \(seen.asked)")
        let steps = seen.calls.filter { $0.name == "Computer use" }
        #expect(!steps.isEmpty && steps.allSatisfy { $0.summary != "Computer use" }, "no title for a step")
        #expect(seen.results.contains { result in !result.images.isEmpty && steps.contains { $0.id == result.toolCallID } })
        // The turn is over, so nothing of it may stay, also while the session is open.
        for _ in 0..<50 where !Self.servers().subtracting(before).isEmpty { try await Task.sleep(for: .milliseconds(100)) }
        #expect(Self.servers().subtracting(before).isEmpty, "a server is still running")
        await session.close()
    }

    /// The `codex app-server` processes this test process started.
    private static func servers() -> Set<String> {
        let ps = Process(), output = Pipe()
        ps.executableURL = URL(fileURLWithPath: "/bin/ps")
        ps.arguments = ["-axo", "ppid=,pid=,command="]
        ps.standardOutput = output
        guard (try? ps.run()) != nil else { return [] }
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        ps.waitUntilExit()
        return Set(text.split(separator: "\n").map(String.init).filter { line in
            line.contains("app-server") && line.split(separator: " ").first == Substring(String(getpid()))
        })
    }
}
