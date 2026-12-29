import Foundation
import ShuttleCore
import Synchronization

// See docs/notes/implementation-notes.md#signing-in-to-a-tool-server
/// The sign-ins under way.
final class CodexSignIns: Sendable {
    private struct Attempt {
        let connection: ObjectIdentifier
        let completions: AsyncStream<JSONValue>.Continuation
    }

    private let attempts = Mutex<[UUID: Attempt]>([:])

    /// For each notification `mcpServer/oauthLogin/completed`.
    func note(_ params: JSONValue, from connection: ObjectIdentifier) {
        for completions in completions(on: connection) { completions.yield(params) }
    }

    func ended(_ connection: ObjectIdentifier) {
        for completions in completions(on: connection) { completions.finish() }
    }

    private func completions(on connection: ObjectIdentifier) -> [AsyncStream<JSONValue>.Continuation] {
        attempts.withLock { $0.values.filter { $0.connection == connection }.map(\.completions) }
    }

    func signIn(to server: String, thread: String?, through connection: CodexConnection,
                open: OpenSignInPage) async throws {
        let id = UUID()
        let (completions, continuation) = AsyncStream.makeStream(of: JSONValue.self)
        let attempt = Attempt(connection: ObjectIdentifier(connection), completions: continuation)
        attempts.withLock { $0[id] = attempt }
        defer { attempts.withLock { $0[id] = nil } }
        var params: [String: JSONValue] = ["name": .string(server),
                                           "timeoutSecs": .number(Double(SignInFailed.limit.components.seconds))]
        params["threadId"] = thread.map(JSONValue.string)
        let answer = try await connection.request("mcpServer/oauth/login", .object(params))
        guard let page = answer["authorizationUrl"]?.stringValue.flatMap(URL.init(string:)) else { throw SignInFailed(nil) }
        try await open(page)
        for await completion in completions
        where completion["name"]?.stringValue == server && completion["loginId"] == answer["loginId"] {
            if completion["success"]?.boolValue == true { return }
            let reason = completion["error"]?.stringValue
            throw reason?.contains("timed out") == true ? SignInFailed.timedOut : SignInFailed(reason)
        }
        try Task.checkCancellation()
        throw CodexError.closed
    }
}
