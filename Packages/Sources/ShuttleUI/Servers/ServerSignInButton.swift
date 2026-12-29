import AppKit
import ShuttleCore
import SwiftUI

/// Starts a sign-in, gives up the one under way, or tries again.
struct ServerSignInButton: View {
    let serverName: String
    /// nil before the first try.
    let state: ServerSignIn?
    let action: () -> Void

    nonisolated static func title(_ state: ServerSignIn?) -> String {
        switch state {
        case nil: "Sign in"
        case .waiting: "Cancel"
        case .failed: "Try again"
        }
    }

    var body: some View {
        Button(Self.title(state), action: action)
            .help(state == .waiting ? "Stops waiting for the browser" : "Opens the sign-in page in your browser")
            .accessibilityLabel("\(Self.title(state)), \(serverName)")
    }
}

extension Workspace {
    /// What the button does in the state it shows.
    func pressSignIn(to server: String, of engine: EngineID, from ref: SessionRef?) {
        if signIns(of: engine)[server] == .waiting { return cancelSignIn(to: server, of: engine) }
        signIn(to: server, of: engine, from: ref) { NSWorkspace.shared.open($0) }
    }
}

// MARK: - On a line in the thread

struct ThreadServers {
    let source: ToolServersSource
    let openList: () -> Void
}

extension EnvironmentValues {
    @Entry var threadServers: ThreadServers?
}

extension View {
    /// Lets the thread's lines sign in to the session's servers.
    public func signsIn(to source: ToolServersSource, openList: @escaping () -> Void) -> some View {
        environment(\.threadServers, ThreadServers(source: source, openList: openList))
    }
}
