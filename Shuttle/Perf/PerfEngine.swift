#if SHUTTLE_PERF
import Foundation
import ShuttleCore
import Synchronization

/// An agent that streams fixed text at a fixed pace, so every run does the same work.
nonisolated struct PerfEngine: AgentEngine {
    static let id = EngineID(rawValue: "perf")
    static let long = "perf-long"
    static let short = "perf-short"

    let descriptor = EngineDescriptor(
        id: PerfEngine.id, displayName: "Perf", cliName: "perf",
        capabilities: EngineCapabilities(acceptsInputMidTurn: true, canInterrupt: true, canStopTasks: false,
                                         changesModelInPlace: false, changesEffortInPlace: false,
                                         permissionModes: [], supportsFastMode: false, attachmentKinds: [],
                                         addsFoldersInPlace: false),
        bundledCatalog: .empty)

    func availability() async -> EngineAvailability {
        .installed(executable: URL(fileURLWithPath: "/usr/bin/true"))
    }

    func open(_ request: SessionRequest) async throws -> any LiveSession {
        PerfLiveSession(id: request.resumeSessionID ?? request.newSessionID ?? UUID().uuidString)
    }

    func sessions(in folders: [URL]) async throws -> [SessionSummary] {
        folders.filter { $0.lastPathComponent == PerfDriver.folderName }.flatMap { folder in
            [(Self.long, "A thread of 200 rows"), (Self.short, "A thread of 20 rows")].map { id, title in
                SessionSummary(id: id, engine: Self.id, folder: folder, title: title,
                               updatedAt: Date(timeIntervalSince1970: 1_790_000_000), hasTitle: true)
            }
        }
    }

    func history(of sessionID: String, in folder: URL) async throws -> [HistoryEntry] {
        switch sessionID {
        case Self.long: PerfHistory.long
        case Self.short: PerfHistory.short
        default: []
        }
    }

    func deleteSession(_ sessionID: String, in folder: URL) async throws {}
    func historyDirectories(for folder: URL) -> [URL] { [] }
    func transcript(_ output: TaskOutput) async throws -> [HistoryEntry] { [] }
    func catalog(in folder: URL) async throws -> EngineCatalog { .empty }
}

nonisolated enum PerfMessage {
    /// One tool that runs for 10 s and says nothing.
    static let wait = "wait"
    /// One sentence, all at once.
    static let brief = "brief"
    /// 6 KB in 12 s, the pace of a real reply.
    static let paced = "paced"
    /// Anything else streams `PerfText.reply`.
    static let stream = "Tell me how the panel works"
}

nonisolated final class PerfLiveSession: LiveSession {
    let events: AsyncStream<EngineEvent>
    private let continuation: AsyncStream<EngineEvent>.Continuation
    private let id: String
    private let turns = Mutex((count: 0, running: Task<Void, Never>?.none))

    init(id: String) {
        self.id = id
        (events, continuation) = AsyncStream.makeStream()
        continuation.yield(.sessionStarted(id: id, model: nil))
    }

    func send(_ input: UserInput) async throws {
        continuation.yield(.userMessage(id: input.id, delivery: .started))
        turns.withLock { turns in
            turns.count += 1
            let number = turns.count
            turns.running = Task { await self.play(input.text, turn: number) }
        }
    }

    private func play(_ text: String, turn: Int) async {
        let start = ContinuousClock.now
        continuation.yield(.turnStarted(.user))
        let messageID = "\(id)-reply-\(turn)"
        switch text {
        case PerfMessage.wait:
            let call = ToolCall(id: "\(id)-wait-\(turn)", name: "Bash", kind: .command, summary: "Wait for the server")
            continuation.yield(.toolCall(call))
            try? await Task.sleep(until: start + .seconds(10))
            continuation.yield(.toolResult(ToolResult(toolCallID: call.id, isError: false, text: "done")))
        case PerfMessage.brief:
            try? await Task.sleep(until: start + .milliseconds(600))
            continuation.yield(.assistantText(messageID: messageID, text: "Done. The panel opens as you asked."))
        case PerfMessage.paced:
            await stream(String(PerfText.reply.prefix(6 * 1024)), as: messageID, from: start, steps: 480, rate: 40)
        default:
            await stream(PerfText.reply, as: messageID, from: start, steps: 300, rate: 60)
        }
        continuation.yield(.turnFinished(TurnUsage(inputTokens: 0, outputTokens: 0, cacheCreationTokens: 0,
                                                   cacheReadTokens: 0, durationMs: nil, outcome: .completed,
                                                   tokensKnown: false)))
    }

    private func stream(_ reply: String, as messageID: String, from start: ContinuousClock.Instant, steps: Int,
                        rate: Int) async {
        for step in 1...steps {
            try? await Task.sleep(until: start + .milliseconds(1000 + step * 1000 / rate))
            let end = reply.index(reply.startIndex, offsetBy: reply.count * step / steps)
            continuation.yield(.assistantText(messageID: messageID, text: String(reply[..<end])))
        }
    }

    func perform(_ control: SessionControl) async throws {}
    func respond(to requestID: String, with decision: ApprovalDecision) async throws {}

    func close() async { terminateNow() }

    func terminateNow() {
        turns.withLock { $0.running?.cancel() }
        continuation.yield(.ended(exitCode: 0))
        continuation.finish()
    }
}

/// Four rows to a turn: a message, its work, the reply and the changed files.
nonisolated enum PerfHistory {
    static let longRows = 200
    static let shortRows = 20

    static let long = entries(turns: longRows / 4, seed: 11)
    static let short = entries(turns: shortRows / 4, seed: 23)

    private static func entries(turns: Int, seed: UInt64) -> [HistoryEntry] {
        var text = PerfText(seed: seed)
        return (0..<turns).flatMap { turn -> [HistoryEntry] in
            let read = ToolCall(id: "read-\(turn)", name: "Read", kind: .read, summary: "Read Panel\(turn).swift",
                                filePath: "/perf/Panel\(turn).swift")
            let run = ToolCall(id: "run-\(turn)", name: "Bash", kind: .command, summary: "swift test")
            let edit = ToolCall(id: "edit-\(turn)", name: "Edit", kind: .edit, summary: "Edit Panel\(turn).swift",
                                filePath: "/perf/Panel\(turn).swift")
            let hunk = DiffHunk(oldStart: 10, oldLines: 1, newStart: 10, newLines: 2,
                                lines: [DiffLine(kind: .removed, text: "let width = 300"),
                                        DiffLine(kind: .added, text: "let width = 312"),
                                        DiffLine(kind: .added, text: "let edge = 1")])
            let change = FileChange(path: "/perf/Panel\(turn).swift", isNewFile: false, hunks: [hunk])
            let events: [EngineEvent] = [
                .turnStarted(.user),
                .toolCall(read), .toolResult(ToolResult(toolCallID: read.id, isError: false, text: text.sentence())),
                .toolCall(run), .toolResult(ToolResult(toolCallID: run.id, isError: false, text: text.sentence())),
                .toolCall(edit), .toolResult(ToolResult(toolCallID: edit.id, isError: false, fileChange: change)),
                .assistantText(messageID: "reply-\(turn)", text: text.reply(paragraphs: 2 + turn % 3)),
                .turnFinished(TurnUsage(inputTokens: 0, outputTokens: 0, cacheCreationTokens: 0, cacheReadTokens: 0,
                                        durationMs: 42_000, outcome: .completed, tokensKnown: false)),
            ]
            let message = UserMessage(id: UUID(uuidString: String(format: "00000000-0000-4000-8000-%012X", turn + 1))!,
                                      text: text.sentence(), sentAt: Date(timeIntervalSince1970: 1_790_000_000))
            return [.userMessage(message)] + events.map(HistoryEntry.event)
        }
    }
}

/// Words from a fixed seed, so every build draws the same text.
nonisolated struct PerfText {
    /// 9 KB of markdown.
    static let reply: String = {
        var text = PerfText(seed: 42)
        var reply = ""
        while reply.utf8.count < 9 * 1024 { reply += text.reply(paragraphs: 3) + "\n\n" }
        return String(reply.prefix(9 * 1024))
    }()

    private static let words = """
        the panel opens beside thread and text wraps once before anything moves so long sessions stay smooth while \
        a reader scrolls back to check what changed in each file window sidebar row width height layout message
        """.split(separator: " ").map(String.init)

    private var state: UInt64

    init(seed: UInt64) { state = seed }

    private mutating func next(_ bound: Int) -> Int {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Int((state >> 33) % UInt64(bound))
    }

    mutating func sentence() -> String {
        let words = (0..<(8 + next(10))).map { _ in Self.words[next(Self.words.count)] }.joined(separator: " ")
        return words.prefix(1).uppercased() + words.dropFirst() + "."
    }

    mutating func reply(paragraphs: Int) -> String {
        (0..<paragraphs).map { index in
            switch index % 4 {
            case 1: (0..<3).map { _ in "- " + sentence() }.joined(separator: "\n")
            case 2: "```swift\nlet width = \(200 + next(200))\nlet panel = Panel(width: width)\n```"
            case 3: "## " + sentence() + "\n\n" + sentence() + " Uses `Panel.width` twice."
            default: (0..<4).map { _ in sentence() }.joined(separator: " ")
            }
        }.joined(separator: "\n\n")
    }
}
#endif
