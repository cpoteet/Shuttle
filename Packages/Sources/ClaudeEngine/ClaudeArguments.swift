import Foundation
import ShuttleCore

// See docs/notes/implementation-notes.md#one-process-per-session
enum ClaudeArguments {
    /// `newSessionID` is ignored when `request` resumes a session; `extra` goes last (tests and spikes).
    static func build(_ request: SessionRequest, newSessionID: String?, extra: [String]) -> [String] {
        var arguments = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                         "--include-partial-messages", "--thinking-display", "summarized"]
        if let resume = nonEmpty(request.resumeSessionID) {
            arguments += ["--resume", resume]
        } else if let newSessionID = nonEmpty(newSessionID) {
            arguments += ["--session-id", newSessionID]
        }
        if let model = nonEmpty(request.model) { arguments += ["--model", model] }
        if let effort = nonEmpty(request.effort) { arguments += ["--effort", effort] }
        if let mode = nonEmpty(request.permissionMode) { arguments += ["--permission-mode", flagName(mode: mode)] }
        // See docs/notes/implementation-notes.md#approvals
        arguments += ["--permission-prompt-tool", "stdio", "--allow-dangerously-skip-permissions"]
        // See docs/notes/implementation-notes.md#extra-folders
        for folder in request.extraFolders { arguments += ["--add-dir", folder.standardizedFileURL.path] }
        return arguments + extra
    }

    /// The flag calls Shuttle's `default` mode `manual`; `set_permission_mode` takes `default` as is.
    private static func flagName(mode: String) -> String {
        mode == "default" ? "manual" : mode
    }

    /// An empty option counts as unset: `--model ""` would make the CLI fail.
    private static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }
}
