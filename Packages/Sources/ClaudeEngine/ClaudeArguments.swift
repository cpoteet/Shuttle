import Foundation
import ShuttleCore

/// The `claude` command line for one long-lived session: print mode with stream-json in
/// and out, so one process takes many messages on stdin and reports every event on stdout.
enum ClaudeArguments {
    /// - Parameters:
    ///   - newSessionID: the id for a new session; ignored when `request` resumes one.
    ///   - extra: appended last (tests and spikes).
    static func build(_ request: SessionRequest, newSessionID: String?, extra: [String]) -> [String] {
        var arguments = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose"]
        if let resume = nonEmpty(request.resumeSessionID) {
            arguments += ["--resume", resume]
        } else if let newSessionID = nonEmpty(newSessionID) {
            arguments += ["--session-id", newSessionID]
        }
        if let model = nonEmpty(request.model) { arguments += ["--model", model] }
        if let effort = nonEmpty(request.effort) { arguments += ["--effort", effort] }
        if let mode = nonEmpty(request.permissionMode) { arguments += ["--permission-mode", mode] }
        return arguments + extra
    }

    /// An empty option counts as unset: `--model ""` would make the CLI fail.
    private static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }
}
