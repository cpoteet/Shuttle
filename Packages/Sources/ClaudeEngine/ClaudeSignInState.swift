import Foundation
import ShuttleCore

// See docs/notes/implementation-notes.md#agent-states-and-setup
enum ClaudeSignInState {
    /// A gateway works without a sign-in, which `auth status` doesn't know.
    private static let gateway = ["ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_BASE_URL"]

    /// `answer`: what `auth status` printed.
    static func state(answer: Data?, environment: [String: String], settings: [URL]) -> AgentState {
        guard let answer = answer.flatMap({ try? JSONDecoder().decode(JSONValue.self, from: $0) }),
              let isSignedIn = answer["loggedIn"]?.boolValue else { return .unknown }
        if isSignedIn { return .ready }
        if gateway.contains(where: { environment[$0]?.isEmpty == false }) { return .unknown }
        return settings.allSatisfy(namesNoGateway) ? .signedOut : .unknown
    }

    private static func namesNoGateway(_ file: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: file.path) else { return true }
        guard let data = try? Data(contentsOf: file),
              let settings = try? JSONDecoder().decode(JSONValue.self, from: data).objectValue else { return false }
        return gateway.allSatisfy { settings["env"]?[$0] == nil }
    }
}
