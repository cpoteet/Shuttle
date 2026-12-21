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
    private var current: Current?
    private var lastID = 0
    private var callsInFlight = 0
    private var idleTimer: Task<Void, Never>?

    init(idleLimit: Duration, connect: @escaping @Sendable () async throws -> CodexConnection) {
        self.idleLimit = idleLimit
        self.connect = connect
    }

    // MARK: - Calls

    /// Newest first, the threads of every folder in one list.
    func threads(in folders: [URL]) async throws -> [JSONValue] {
        guard !folders.isEmpty else { return [] }
        return try await use { connection in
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
        try await use { await CodexLists.read(for: folder, through: $0) }
    }

    // MARK: - The connection

    private func use<Value: Sendable>(_ body: @Sendable (CodexConnection) async throws -> Value) async throws -> Value {
        callsInFlight += 1
        idleTimer?.cancel()
        defer {
            callsInFlight -= 1
            if callsInFlight == 0 { startIdleTimer() }
        }
        return try await body(try await connection())
    }

    private func connection() async throws -> CodexConnection {
        while let current {
            let connection = try await current.opening.value
            guard await connection.isOver else { return connection }
            await end(current.id)
        }
        lastID += 1
        let id = lastID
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
        do {
            let connection = try await opening.value
            drain(connection.incoming, of: id)
            return connection
        } catch {
            if current?.id == id { current = nil }
            throw error
        }
    }

    /// Nothing the server says unasked matters here, but unread it would pile up.
    private func drain(_ incoming: AsyncStream<CodexIncoming>, of id: Int) {
        Task { [weak self] in
            for await _ in incoming {}
            await self?.end(id)
        }
    }

    private func end(_ id: Int) async {
        guard let ending = current, ending.id == id else { return }
        current = nil
        try? await ending.opening.value.close()
    }

    private func startIdleTimer() {
        guard let id = current?.id else { return }
        idleTimer = Task { [weak self, idleLimit] in
            try? await Task.sleep(for: idleLimit)
            guard !Task.isCancelled else { return }
            await self?.endIfUnused(id)
        }
    }

    private func endIfUnused(_ id: Int) async {
        if callsInFlight == 0 { await end(id) }
    }
}
