import Foundation
import ShuttleCore

// See docs/notes/implementation-notes.md#codex-engine
actor CodexUtility {
    private struct Current {
        let id: Int
        let opening: Task<CodexConnection, any Error>
    }

    private let connect: @Sendable () async throws -> CodexConnection
    private let idleLimit: Duration
    /// After a call nobody waits for; the server takes 35 to 43 MB.
    private let backgroundIdleLimit: Duration
    private var current: Current?
    private var lastID = 0
    /// Replaced by a newer CLI while calls still ran on them.
    private var retired: [Int: Current] = [:]
    private let signIns = CodexSignIns()
    /// By connection.
    private var callsInFlight: [Int: Int] = [:]
    private var idleTimer: Task<Void, Never>?
    private var staysUntil = ContinuousClock.now

    init(idleLimit: Duration, backgroundIdleLimit: Duration,
         connect: @escaping @Sendable () async throws -> CodexConnection) {
        self.idleLimit = idleLimit
        self.backgroundIdleLimit = min(backgroundIdleLimit, idleLimit)
        self.connect = connect
    }

    // MARK: - Calls

    /// Newest first, the threads of every folder in one list.
    func threads(in folders: [URL]) async throws -> [JSONValue] {
        guard !folders.isEmpty else { return [] }
        return try await use(isBackground: true) { connection in
            try await connection.pages("thread/list", [
                "cwd": .array(folders.map { .string($0.path) }), "sortKey": "updated_at", "limit": 100,
            ])
        }.flatMap(CodexModes.listEntries)
    }

    /// Reads without loading the thread. See docs/notes/implementation-notes.md#codex-resume-mode
    func resume(of threadID: String, in folder: URL) async throws -> CodexResume {
        try await use { connection in
            async let config = try? connection.request("config/read", ["cwd": .string(folder.path)])
            let answer = try await connection.request("thread/read", ["threadId": .string(threadID)])
            let thread = answer["thread"]
            let path = thread?["path"]?.stringValue
            return CodexResume(last: path.flatMap { CodexRollout.lastSettings(at: URL(fileURLWithPath: $0)) },
                               config: await config.flatMap { CodexSettings(config: $0["config"] ?? .null) },
                               model: thread?["model"]?.stringValue, effort: thread?["reasoningEffort"]?.stringValue)
        }
    }

    /// Reads without loading the thread.
    func contextUsage(of threadID: String, for model: String?) async throws -> ContextUsage? {
        let answer = try await use { try await $0.request("thread/read", ["threadId": .string(threadID)]) }
        guard let thread = answer["thread"], let path = thread["path"]?.stringValue else { return nil }
        return CodexRollout.contextUsage(at: URL(fileURLWithPath: path), for: model ?? thread["model"]?.stringValue)
    }

    /// Oldest first, with every item.
    func turns(of threadID: String) async throws -> [JSONValue] {
        try await use { connection in
            try await connection.pages("thread/turns/list", [
                "threadId": .string(threadID), "itemsView": "full", "sortDirection": "asc",
            ])
        }.flatMap(CodexModes.listEntries)
    }

    func archive(_ threadID: String) async throws {
        _ = try await use { try await $0.request("thread/archive", ["threadId": .string(threadID)]) }
    }

    func lists(for folder: URL) async throws -> CodexLists {
        try await use(isBackground: true) { await CodexLists.read(for: folder, through: $0) }
    }

    func toolServers(in folder: URL) async throws -> [ToolServer] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return try await use { connection in
            func servers(in folder: URL) async throws -> [String: CodexServers.Configured] {
                CodexServers.configured(in: try await connection.request("config/read", ["cwd": .string(folder.path)])) ?? [:]
            }
            async let status = CodexServers.status(of: nil, through: connection)
            async let own = servers(in: home)
            return try await CodexServers.list(status: status, config: servers(in: folder), home: Set(own.keys),
                                               states: [:])
        }
    }

    func signIn(to server: String, open: OpenSignInPage) async throws {
        try await use { try await signIns.signIn(to: server, thread: nil, through: $0, open: open) }
    }

    // MARK: - The connection

    private func use<Value: Sendable>(isBackground: Bool = false,
                                      _ body: @Sendable (CodexConnection) async throws -> Value) async throws -> Value {
        idleTimer?.cancel()
        let (id, connection) = try await connection()
        defer {
            if current?.id == id {
                staysUntil = max(staysUntil, .now + (isBackground ? backgroundIdleLimit : idleLimit))
            }
            callEnded(on: id)
        }
        return try await body(connection)
    }

    /// Counts the caller's call on the connection from before it opens; `callEnded(on:)` takes it off.
    private func connection() async throws -> (Int, CodexConnection) {
        while let current {
            callsInFlight[current.id, default: 0] += 1
            do {
                let connection = try await current.opening.value
                guard await connection.isOver else { return (current.id, connection) }
            } catch {
                callEnded(on: current.id)
                throw error
            }
            await end(current.id)
            callEnded(on: current.id)
        }
        lastID += 1
        let id = lastID
        staysUntil = .now
        let opening = Task { [connect] in
            let connection = try await connect()
            do {
                try await connection.initialize(clientName: "shuttle", version: CodexLiveSession.clientVersion)
            } catch {
                throw await CodexLiveSession.failure(error, closing: connection)
            }
            return connection
        }
        current = Current(id: id, opening: opening)
        callsInFlight[id] = 1
        do {
            let connection = try await opening.value
            drain(connection.incoming, from: ObjectIdentifier(connection), of: id)
            return (id, connection)
        } catch {
            if current?.id == id { current = nil }
            callEnded(on: id)
            throw error
        }
    }

    private func callEnded(on id: Int) {
        callsInFlight[id, default: 1] -= 1
        guard callsInFlight[id] == 0 else { return }
        callsInFlight[id] = nil
        if retired[id] != nil {
            Task { await end(id) }
        } else if current?.id == id {
            startIdleTimer(of: id)
        }
    }

    /// The next call starts the installed CLI; calls already made finish on the connection they have.
    func cliChanged() async {
        guard let old = current else { return }
        idleTimer?.cancel()
        current = nil
        retired[old.id] = old
        if callsInFlight[old.id] == nil { await end(old.id) }
    }

    /// Only how a sign-in went matters here, but the rest would pile up unread.
    private func drain(_ incoming: AsyncStream<CodexIncoming>, from connection: ObjectIdentifier, of id: Int) {
        Task { [weak self, signIns] in
            for await item in incoming {
                if case .notification("mcpServer/oauthLogin/completed", let params) = item { signIns.note(params, from: connection) }
            }
            signIns.ended(connection)
            await self?.end(id)
        }
    }

    private func end(_ id: Int) async {
        guard let ending = current?.id == id ? current : retired.removeValue(forKey: id) else { return }
        if current?.id == id { current = nil }
        try? await ending.opening.value.close()
    }

    private func startIdleTimer(of id: Int) {
        idleTimer = Task { [weak self, staysUntil] in
            try? await Task.sleep(until: staysUntil)
            guard !Task.isCancelled else { return }
            await self?.endIfUnused(id)
        }
    }

    private func endIfUnused(_ id: Int) async {
        if callsInFlight[id] == nil { await end(id) }
    }
}
