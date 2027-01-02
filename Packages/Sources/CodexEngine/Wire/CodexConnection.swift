// Copied from Clarc (https://github.com/ttnear/Clarc), Clarc/Services/CodexService.swift, Apache License 2.0. Changed: an actor over a transport, JSONValue messages, timeouts, server requests and ordered writes.

import Foundation
import ShuttleCore

// See docs/notes/implementation-notes.md#codex-connection
actor CodexConnection {
    nonisolated let incoming: AsyncStream<CodexIncoming>

    private struct Pending {
        let continuation: CheckedContinuation<JSONValue, any Error>
        let timer: Task<Void, Never>
    }

    private let transport: any CodexTransport
    private let continuation: AsyncStream<CodexIncoming>.Continuation
    private let requestTimeout: Duration
    private var lastID = 0
    private var pending: [Int: Pending] = [:]
    private var lastWrite: Task<Void, any Error>?
    /// Set by `close()` or once the server can send no more.
    private(set) var isOver = false

    init(transport: any CodexTransport, requestTimeout: Duration = .seconds(60)) {
        let (incoming, continuation) = AsyncStream.makeStream(of: CodexIncoming.self)
        self.incoming = incoming
        self.continuation = continuation
        self.transport = transport
        self.requestTimeout = requestTimeout
        let lines = transport.lines
        Task { [weak self] in
            for await line in lines {
                guard let self else { return }
                await self.receive(line)
            }
            await self?.transportEnded()
        }
    }

    deinit {
        transport.terminateNow()
        continuation.finish()
    }

    /// Returns the server's own version, when its answer carries one.
    @discardableResult
    func initialize(clientName: String, version: String) async throws -> String? {
        let answer = try await request("initialize", [
            "clientInfo": ["name": .string(clientName), "title": "Shuttle", "version": .string(version)],
            "capabilities": ["experimentalApi": true,
                             "optOutNotificationMethods": .array(CodexWireDrift.unwanted.map { .string($0) })],
        ])
        try await notify("initialized", .null)
        return answer["userAgent"]?.stringValue.flatMap(CodexWireDrift.version(inUserAgent:))
    }

    /// Without a limit it waits for the answer or the end of the connection.
    func request(_ method: String, _ params: JSONValue, hasLimit: Bool = true) async throws -> JSONValue {
        guard !isOver else { throw CodexError.closed }
        lastID += 1
        let id = lastID
        let line = try CodexMessage.line(CodexMessage.request(id: id, method: method, params: params))
        // The waiter is stored and the write queued in one actor step, so the reply can't come first.
        return try await withCheckedThrowingContinuation { continuation in
            let timeout = requestTimeout
            let timer = Task { [weak self] in
                guard hasLimit else { return }
                try? await Task.sleep(for: timeout)
                guard !Task.isCancelled else { return }
                await self?.settle(id, .failure(.timedOut))
            }
            pending[id] = Pending(continuation: continuation, timer: timer)
            let write = queueWrite(line)
            Task { [weak self] in
                guard case .failure(let error) = await write.result else { return }
                await self?.settle(id, .failure(Self.writeError(error)))
            }
        }
    }

    func notify(_ method: String, _ params: JSONValue) async throws {
        try await send(CodexMessage.notification(method: method, params: params))
    }

    func respond(to id: JSONValue, result: JSONValue) async throws {
        try await send(CodexMessage.response(id: id, result: result))
    }

    func respondError(to id: JSONValue, code: Int, message: String) async throws {
        try await send(CodexMessage.errorResponse(id: id, code: code, message: message))
    }

    /// Ends the server; pending requests fail with `.closed` at once.
    func close() async {
        isOver = true
        failPending()
        await transport.close()
    }

    nonisolated func terminateNow() {
        transport.terminateNow()
    }

    // MARK: - Writing

    private func send(_ message: JSONValue) async throws {
        guard !isOver else { throw CodexError.closed }
        let line = try CodexMessage.line(message)
        if case .failure(let error) = await queueWrite(line).result { throw Self.writeError(error) }
    }

    private func queueWrite(_ line: Data) -> Task<Void, any Error> {
        let previous = lastWrite
        let transport = transport
        let write = Task {
            _ = await previous?.result
            try await transport.write(line)
        }
        lastWrite = write
        return write
    }

    private static func writeError(_ error: any Error) -> CodexError {
        error as? CodexError ?? .closed
    }

    // MARK: - Reading

    private func receive(_ line: Data) {
        guard let message = CodexMessage.decode(line) else { return }
        switch message {
        case .response(let id, let result):
            settle(id, result)
        case .notification(let method, let params):
            guard !CodexMessage.droppedNotifications.contains(method) else { return }
            continuation.yield(.notification(method: method, params: params))
        case .serverRequest(let id, let method, let params):
            continuation.yield(.serverRequest(id: id, method: method, params: params))
        }
    }

    private func transportEnded() async {
        isOver = true
        failPending()
        let status = await transport.exitStatus()
        let stderrTail = status.stderrTail.trimmingCharacters(in: .whitespacesAndNewlines)
        continuation.yield(.ended(exitCode: status.exitCode, stderrTail: stderrTail))
        continuation.finish()
    }

    private func settle(_ id: Int, _ result: Result<JSONValue, CodexError>) {
        guard let waiter = pending.removeValue(forKey: id) else { return }
        waiter.timer.cancel()
        waiter.continuation.resume(with: result.mapError { $0 as any Error })
    }

    private func failPending() {
        for id in Array(pending.keys) { settle(id, .failure(.closed)) }
    }
}
