#if SHUTTLE_PERF
import ClaudeEngine
import CodexEngine
import Foundation
import ShuttleCore
import Synchronization

nonisolated enum PromoSession: String, CaseIterable {
    case storefront, api, web = "web-app", ingest, infra

    var engine: EngineID { self == .api || self == .ingest ? .codex : .claude }

    var title: String {
        switch self {
        case .storefront: "Fix logout on token refresh"
        case .api: "Rate limit the public API"
        case .web: "Ship the invoice fix"
        case .ingest: "Port the importer to async"
        case .infra: "Speed up the e2e suite"
        }
    }

    var prompt: String {
        switch self {
        case .storefront: "Users get logged out when two requests refresh at once. Fix it."
        case .api: "Add rate limiting to the public API."
        case .web: "Invoices are dated a day early. Fix it and ship it."
        case .ingest: "Make the importer async. Don’t change what it writes."
        case .infra: "The e2e suite takes 19 minutes. Get it under 8."
        }
    }

    var waited: Double {
        switch self {
        case .web: 4320
        case .ingest: 3480
        case .storefront: 2460
        case .api: 1560
        case .infra: 4500
        }
    }

    var thread: String {
        switch self {
        case .storefront: "red"
        case .api: "orange"
        case .web: "gold"
        case .ingest: "teal"
        case .infra: "navy"
        }
    }
}

nonisolated struct PromoEngine: AgentEngine {
    let descriptor: EngineDescriptor

    static let claude = PromoEngine(descriptor: ClaudeEngine().descriptor)
    static let codex = PromoEngine(descriptor: CodexEngine().descriptor)

    func availability() async -> EngineAvailability { .installed(executable: URL(fileURLWithPath: "/usr/bin/true")) }

    func open(_ request: SessionRequest) async throws -> any LiveSession {
        let session = PromoSession(rawValue: request.folder.lastPathComponent) ?? .infra
        return PromoLiveSession(session, folder: request.folder)
    }

    func sessions(in folders: [URL]) async throws -> [SessionSummary] {
        folders.compactMap { folder in
            guard let session = PromoSession(rawValue: folder.lastPathComponent), session.engine == descriptor.id else { return nil }
            return SessionSummary(id: session.rawValue, engine: descriptor.id, folder: folder, title: session.title,
                                  updatedAt: Date().addingTimeInterval(-5400), hasTitle: true)
        }
    }

    func history(of sessionID: String, in folder: URL) async throws -> [HistoryEntry] { [] }
    func deleteSession(_ sessionID: String, in folder: URL) async throws {}
    func historyDirectories(for folder: URL) -> [URL] { [] }
    func transcript(_ output: TaskOutput) async throws -> [HistoryEntry] { [] }

    func catalog(in folder: URL) async throws -> EngineCatalog {
        let (id, name) = descriptor.id == .codex ? ("gpt-6.3-astra", "GPT-6.3 Astra") : ("opus", "Opus 5.6")
        let model = ModelOption(id: id, displayName: name, summary: nil, resolvedID: nil, effortLevels: ["medium"],
                                supportsFast: true, isRecommended: true, defaultEffort: "medium")
        return EngineCatalog(current: [model], more: [], commands: [])
    }
}

nonisolated final class PromoLiveSession: LiveSession {
    let events: AsyncStream<EngineEvent>
    private let continuation: AsyncStream<EngineEvent>.Continuation
    private let session: PromoSession
    private let folder: URL
    private let running = Mutex(Task<Void, Never>?.none)

    init(_ session: PromoSession, folder: URL) {
        self.session = session
        self.folder = folder
        (events, continuation) = AsyncStream.makeStream()
        continuation.yield(.sessionStarted(id: session.rawValue, model: nil))
    }

    func send(_ input: UserInput) async throws {
        continuation.yield(.userMessage(id: input.id, delivery: .started))
        running.withLock { $0 = Task { await self.open() } }
    }

    func respond(to requestID: String, with decision: ApprovalDecision) async throws {
        running.withLock { $0 = Task { await self.goOn(decision) } }
    }

    // MARK: - Script

    private func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }

    private func path(_ name: String) -> String { folder.appending(path: name).path }

    private func did(_ id: String, _ kind: ToolKind, _ summary: String, file: String? = nil, output: String = "") {
        let name = switch kind { case .read: "Read"; case .edit: "Edit"; case .search: "Grep"; default: "Bash" }
        continuation.yield(.toolCall(ToolCall(id: id, name: name, kind: kind, summary: summary, filePath: file.map(path))))
        continuation.yield(.toolResult(ToolResult(toolCallID: id, isError: false, text: output)))
    }

    private func starts(_ id: String, _ summary: String, _ kind: ToolKind = .command) {
        continuation.yield(.toolCall(ToolCall(id: id, name: kind == .edit ? "Edit" : "Bash", kind: kind, summary: summary,
                                              filePath: kind == .edit ? path(summary) : nil)))
    }

    private func say(_ text: String) { continuation.yield(.assistantText(messageID: UUID().uuidString, text: text)) }

    private func ask(_ request: ApprovalRequest) { continuation.yield(.approvalRequested(request)) }

    private func open() async {
        continuation.yield(.turnStarted(.user))
        switch session {
        case .storefront:
            did("s1", .search, "refreshToken")
            did("s2", .read, "src/auth/session.ts", file: "src/auth/session.ts")
            say("It’s a race: the second refresh revokes the first.")
            let lines = [
                DiffLine(kind: .added, text: "let inFlight: Promise<Token> | null = null;"),
                DiffLine(kind: .context, text: "export async function refresh() {"),
                DiffLine(kind: .removed, text: "  return await api.refreshToken();"),
                DiffLine(kind: .added, text: "  inFlight ??= api.refreshToken()"),
                DiffLine(kind: .added, text: "    .finally(() => { inFlight = null; });"),
                DiffLine(kind: .added, text: "  return inFlight;"),
            ]
            let file = path("src/auth/session.ts")
            ask(ApprovalRequest(id: "edit", toolCallID: nil,
                                kind: .tool(name: "Edit", summary: "src/auth/session.ts", detail: nil, sessionRule: nil,
                                            switchMode: ModeSwitch(title: "Allow and switch to Accept edits", modeID: "acceptEdits")),
                                toolKind: .edit, files: [file],
                                changes: [ProposedChange(path: file, effect: .edit, places: [lines])]))
        case .api:
            did("a1", .read, "src/server.ts", file: "src/server.ts")
            say("Redis is already in place. One thing to settle first.")
            ask(ApprovalRequest(id: "limit", toolCallID: nil, kind: .questions([
                AgentQuestion(question: "Whose requests should count together?", header: "Limit by", options: [
                    .init(label: "IP address", detail: "Simple, but an office shares one"),
                    .init(label: "API key", detail: "Fair to each customer"),
                ], allowsMultiple: false),
            ])))
        case .web:
            did("w1", .edit, "src/invoice/date.ts", file: "src/invoice/date.ts")
            did("w2", .command, "npm test", output: "214 passed")
            say("Fixed, and the tests pass. A plain push is refused.")
            ask(ApprovalRequest(id: "push", toolCallID: nil,
                                kind: .tool(name: "Bash", summary: "git push --force origin main",
                                            detail: "Force push the fix to main", sessionRule: nil, switchMode: nil),
                                toolKind: .command))
        case .ingest:
            did("i1", .read, "ingest/reader.py", file: "ingest/reader.py")
            did("i2", .edit, "ingest/reader.py", file: "ingest/reader.py")
            say("It’s async now. Next, check it writes the same rows.")
            ask(ApprovalRequest(id: "tests", toolCallID: nil,
                                kind: .tool(name: "Command", summary: "docker compose up -d db && pytest -q",
                                            detail: "The tests need the database.", sessionRule: "this exact command",
                                            switchMode: nil),
                                toolKind: .command))
        case .infra:
            did("n1", .command, "npx playwright test --list | tail -1", output: "Total: 214 tests in 38 files")
            did("n2", .edit, "playwright.config.ts", file: "playwright.config.ts")
            say("All 214 tests shared one database. Each worker gets its own now.")
            starts("n3", "npm run test:e2e")
        }
    }

    private func goOn(_ decision: ApprovalDecision) async {
        await pause(0.05)
        switch session {
        case .storefront:
            let file = path("src/auth/session.ts")
            continuation.yield(.toolCall(ToolCall(id: "s3", name: "Edit", kind: .edit, summary: "src/auth/session.ts", filePath: file)))
            await pause(0.35)
            continuation.yield(.toolResult(ToolResult(toolCallID: "s3", isError: false)))
            starts("s4", "npm test -- session")
        case .api:
            starts("a2", "src/middleware/rateLimit.ts", .edit)
        case .web:
            say("Right. I’ll open a pull request instead.")
            starts("w3", "gh pr create --fill")
        case .ingest:
            starts("i3", "pytest -q")
        case .infra:
            break
        }
    }

    // MARK: - Unused

    func perform(_ control: SessionControl) async throws {}
    func undoFiles(before messageID: UUID, preview: Bool) async throws -> FileUndo {
        FileUndo(canUndo: false, files: [], error: nil)
    }
    func close() async { terminateNow() }
    func terminateNow() {
        running.withLock { $0?.cancel() }
        continuation.yield(.ended(exitCode: 0))
        continuation.finish()
    }
}
#endif
