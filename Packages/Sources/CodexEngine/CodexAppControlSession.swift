import Foundation
import ShuttleCore

// See docs/notes/implementation-notes.md#mac-apps-for-claude
actor CodexAppControlSession: AppControlSession {
    static let server = "cua_repl"

    private enum Words {
        static let stopped = "The user stopped this."
        static let tooMany = "Too many actions in one call: some of them were done. Look at the app again, then use at "
            + "most 8 per call."
        static let late = "The user's answer came too late for this call, so what followed the question wasn't done. Look "
            + "at the app, then do the rest."
        static let missing = "Using Mac apps needs the ChatGPT app with Computer Use set up. Tell the user."
        static let lost = "The connection to the Mac's apps was lost. Start again with getApp."
    }

    private struct Link {
        let connection: CodexConnection
        let threadID: String
    }

    private let connect: @Sendable () async throws -> CodexConnection
    private var connection: CodexConnection?
    private var link: Link?
    /// By bundle id, never by the name an app shows.
    private var allowed: Set<String> = []
    private var ask: AskForApp?
    private var last: Task<AppControlAnswer, Never>?
    private var waitingSteps = 0
    private var restsAfterSteps = false
    private var stops = 0
    private var lastStep = 0
    private var currentStep: Int?
    private var cancelled: Set<Int> = []
    private let idleLimit: Duration
    private var idleTimer: Task<Void, Never>?

    init(idleLimit: Duration = .seconds(180), connect: @escaping @Sendable () async throws -> CodexConnection) {
        self.idleLimit = idleLimit
        self.connect = connect
    }

    // MARK: - Steps

    func run(_ step: AppControlStep, ask: @escaping AskForApp) async -> AppControlAnswer {
        let previous = last
        lastStep += 1
        let turn = Turn(id: lastStep, stops: stops)
        waitingSteps += 1
        restsAfterSteps = false
        idleTimer?.cancel()
        let running = Task {
            _ = await previous?.value
            return await self.perform(step, ask: ask, turn)
        }
        last = running
        let answer = await withTaskCancellationHandler {
            await running.value
        } onCancel: {
            Task { await self.cancel(turn.id) }
        }
        cancelled.remove(turn.id)
        waitingSteps -= 1
        if waitingSteps == 0 {
            // It would keep the last answer's pictures.
            last = nil
            if restsAfterSteps { await disconnect() } else { closeWhenIdle() }
        }
        return answer
    }

    private struct Turn {
        let id: Int
        let stops: Int
    }

    private func isStopped(_ turn: Turn) -> Bool { stops != turn.stops || cancelled.contains(turn.id) }

    private func cancel(_ id: Int) async {
        cancelled.insert(id)
        if currentStep == id { await disconnect() }
    }

    /// For a step that a background subagent ran after the turn: nothing else may come to end it.
    private func closeWhenIdle() {
        idleTimer = Task { [idleLimit] in
            try? await Task.sleep(for: idleLimit)
            if !Task.isCancelled, waitingSteps == 0 { await disconnect() }
        }
    }

    func rest() async {
        if waitingSteps == 0 { await disconnect() } else { restsAfterSteps = true }
    }

    func stop() async {
        stops += 1
        await disconnect()
    }

    private func disconnect() async {
        restsAfterSteps = false
        idleTimer?.cancel()
        let open = connection
        connection = nil
        link = nil
        await open?.close()
    }

    private func perform(_ step: AppControlStep, ask: @escaping AskForApp, _ turn: Turn) async -> AppControlAnswer {
        self.ask = ask
        currentStep = turn.id
        defer {
            self.ask = nil
            currentStep = nil
        }
        do {
            let link = try await openLink(for: turn)
            let answer = try await link.connection.request("mcpServer/tool/call", [
                "threadId": .string(link.threadID), "server": .string(Self.server), "tool": "js",
                "arguments": ["title": .string(step.title), "code": .string(step.code)],
            ], hasLimit: false)
            return Self.answer(answer)
        } catch {
            if isStopped(turn) { return Self.failure(Words.stopped) }
            if let words = Self.words(for: error) { return Self.failure(words) }
            await disconnect()
            let problem = error.localizedDescription
            return Self.failure(problem + (problem.hasSuffix(".") ? "" : ".") + " Start again with getApp.")
        }
    }

    private static func answer(_ result: JSONValue) -> AppControlAnswer {
        AppControlAnswer(parts: (result["content"]?.arrayValue ?? []).compactMap { part in
            if let text = part["text"]?.stringValue { return .text(text) }
            guard part["type"] == "image", let data = part["data"]?.stringValue,
                  let type = part["mimeType"]?.stringValue else { return nil }
            return .picture(base64: data, mimeType: type)
        }, isError: result["isError"]?.boolValue == true)
    }

    private static func failure(_ text: String) -> AppControlAnswer {
        AppControlAnswer(parts: [.text(text)], isError: true)
    }

    /// nil for what may have broken the connection for good.
    private static func words(for error: any Error) -> String? {
        switch error as? CodexError {
        case .rejected(_, let message) where message.contains("MRTR rounds"): Words.tooMany
        case .rejected(_, let message) where message.contains("expired node_repl continuation"): Words.late
        case .rejected(_, let message) where message.contains("unknown MCP server"): Words.missing
        case .closed: Words.lost
        default: nil
        }
    }

    // MARK: - The connection

    private func openLink(for turn: Turn) async throws -> Link {
        guard !isStopped(turn) else { throw CodexError.closed }
        if let link, await !link.connection.isOver { return link }
        await connection?.close()
        let connection = try await connect()
        guard !isStopped(turn) else {
            await connection.close()
            throw CodexError.closed
        }
        self.connection = connection
        answerRequests(of: connection)
        do {
            try await connection.initialize(clientName: "shuttle", version: CodexLiveSession.clientVersion)
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            let config = try await connection.request("config/read", ["cwd": .string(home)])["config"]
            let thread = try await connection.request("thread/start", [
                "cwd": .string(home), "ephemeral": true, "sandbox": "read-only", "approvalPolicy": "on-request",
                "config": Self.ownServerOnly(config),
            ])
            guard let id = thread["thread"]?["id"]?.stringValue else {
                throw CodexError.rejected(code: 0, message: "the answer names no thread")
            }
            let link = Link(connection: connection, threadID: id)
            if !isStopped(turn) { self.link = link }
            return link
        } catch {
            await connection.close()
            throw error
        }
    }

    /// The user's other servers would start with the thread.
    static func ownServerOnly(_ config: JSONValue?) -> JSONValue {
        func off(_ key: String) -> JSONValue {
            let names = (config?[key]?.objectValue ?? [:]).keys.filter { !$0.hasPrefix(CodexAppControl.plugin) }
            return .object(Dictionary(uniqueKeysWithValues: names.map { ($0, ["enabled": false]) }))
        }
        return ["mcp_servers": off("mcp_servers"), "plugins": off("plugins"), "features.apps": false]
    }

    // MARK: - Permission

    private func answerRequests(of connection: CodexConnection) {
        Task { [weak self] in
            for await item in connection.incoming {
                guard case .serverRequest(let id, let method, let params) = item else { continue }
                guard method == "mcpServer/elicitation/request", let asked = CodexElicitation(params) else {
                    try? await connection.respondError(to: id, code: -32601,
                                                       message: "Shuttle does not handle \(method) here.")
                    continue
                }
                let answer = await self?.decide(asked) ?? ["action": "decline"]
                try? await connection.respond(to: id, result: answer)
            }
        }
    }

    private func decide(_ asked: CodexElicitation) async -> JSONValue {
        let remembers = asked.appID != nil && asked.isLowRisk && asked.offersSession
        if remembers, let app = asked.appID, allowed.contains(app) { return asked.answer(.allow) }
        guard let ask else { return asked.answer(.deny(message: nil, interrupt: false)) }
        let decision = await ask(remembers ? asked.card : asked.card.withoutSessionRule)
        guard decision == .allowForSession else { return asked.answer(decision) }
        if remembers, let app = asked.appID { allowed.insert(app) }
        return asked.answer(.allow)
    }
}

private extension ApprovalRequest.Kind {
    var withoutSessionRule: Self {
        guard case .tool(let name, let summary, let detail, _, let switchMode) = self else { return self }
        return .tool(name: name, summary: summary, detail: detail, sessionRule: nil, switchMode: switchMode)
    }
}
