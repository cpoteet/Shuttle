import Foundation
import ShuttleCore

// See docs/notes/implementation-notes.md#agent-states-and-setup
enum CodexSignInState {
    /// `account`: the answer to `account/read`.
    static func state(account: JSONValue?) -> AgentState {
        guard let fields = account?.objectValue, let needsSignIn = fields["requiresOpenaiAuth"]?.boolValue else {
            return .unknown
        }
        if !needsSignIn { return .ready }
        guard let account = fields["account"] else { return .unknown }
        return account == .null ? .signedOut : .ready
    }

    /// The connection is this check's own: a server that runs keeps its first answer.
    static func read(through connection: CodexConnection, within limit: Duration) async -> AgentState {
        let timer = Task {
            try? await Task.sleep(for: limit)
            if !Task.isCancelled { await connection.close() }
        }
        var account: JSONValue?
        do {
            try await connection.initialize(clientName: "shuttle", version: CodexLiveSession.clientVersion)
            account = try await connection.request("account/read", ["refreshToken": false])
        } catch {}
        timer.cancel()
        Task { await connection.close() }
        return state(account: account)
    }
}
