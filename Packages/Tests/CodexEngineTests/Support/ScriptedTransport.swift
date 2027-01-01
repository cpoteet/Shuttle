import Foundation
import ShuttleCore
@testable import CodexEngine

/// A server the test plays by hand: it records what the code writes and sends what the test says.
actor ScriptedTransport: CodexTransport {
    nonisolated let lines: AsyncStream<Data>
    private nonisolated let continuation: AsyncStream<Data>.Continuation
    private let exit: (exitCode: Int32, stderrTail: String)
    private(set) var written: [JSONValue] = []
    private(set) var writtenLines: [Data] = []
    private var ended = false
    private let answer: Answer

    /// The `result` or `error` member a request is answered with at once; nil or empty leaves it to the test.
    typealias Answer = @Sendable (_ method: String, _ params: JSONValue) -> [String: JSONValue]?

    init(exitCode: Int32 = 0, stderrTail: String = "", answer: @escaping Answer = { _, _ in nil }) {
        (lines, continuation) = AsyncStream.makeStream(of: Data.self)
        exit = (exitCode, stderrTail)
        self.answer = answer
    }

    func write(_ line: Data) async throws {
        guard !ended else { throw CodexError.closed }
        writtenLines.append(line)
        let message = try JSONDecoder().decode(JSONValue.self, from: line)
        written.append(message)
        if let id = message["id"], let method = message["method"]?.stringValue,
           var reply = answer(method, message["params"] ?? .null), !reply.isEmpty {
            reply["id"] = id
            send(.object(reply))
        }
    }

    nonisolated func send(_ message: JSONValue) { continuation.yield(FixtureReplay.encode(message)) }

    nonisolated func sendRaw(_ line: String) { continuation.yield(Data(line.utf8)) }

    func close() async { end() }

    nonisolated func terminateNow() { continuation.finish() }

    func exitStatus() async -> (exitCode: Int32, stderrTail: String) { exit }

    func end() {
        ended = true
        continuation.finish()
    }

    /// True once it was closed; false after 5 s.
    func waitUntilEnded() async -> Bool {
        for _ in 0..<500 where !ended { try? await Task.sleep(for: .milliseconds(10)) }
        return ended
    }

    /// The first `count` written lines, once there are that many; nil after 5 s.
    func waitForWrites(_ count: Int) async -> [JSONValue]? {
        for _ in 0..<500 {
            if written.count >= count { return Array(written.prefix(count)) }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return nil
    }
}

/// Collects a connection's `incoming` until it finishes.
actor IncomingLog {
    private(set) var items: [CodexIncoming] = []
    private(set) var finished = false

    init(_ connection: CodexConnection) {
        let stream = connection.incoming
        Task { [weak self] in
            for await item in stream { await self?.append(item) }
            await self?.finish()
        }
    }

    private func append(_ item: CodexIncoming) { items.append(item) }
    private func finish() { finished = true }

    /// True once `condition` holds; false after 5 s.
    func wait(until condition: ([CodexIncoming]) -> Bool) async -> Bool {
        for _ in 0..<500 {
            if condition(items) { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition(items)
    }

    func waitUntilFinished() async -> Bool {
        for _ in 0..<500 {
            if finished { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return finished
    }

    var notificationMethods: [String] {
        items.compactMap { if case .notification(let method, _) = $0 { method } else { nil } }
    }
}
