import Foundation
import ShuttleCore

// See docs/notes/implementation-notes.md#one-process-per-session
enum ClaudeArguments {
    /// `newSessionID` is ignored when `request` resumes a session; `extra` goes last (tests and spikes).
    static func build(_ request: SessionRequest, purpose: ClaudeLiveSession.Purpose = .session, newSessionID: String?,
                      copyEndsAt cut: String? = nil, servers: ClaudeServerChoices? = nil,
                      usesOwnSettingsOnly: Bool = false, extra: [String]) -> [String] {
        var arguments = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                         "--include-partial-messages", "--thinking-display", "summarized"]
        // See docs/notes/implementation-notes.md#shuttles-tools
        if purpose == .session { arguments += ["--replay-user-messages"] }
        if let resume = nonEmpty(request.resumeSessionID) {
            arguments += ["--resume", resume]
        } else if let newSessionID = nonEmpty(newSessionID) {
            if let copied = nonEmpty(request.copiedSessionID) {
                arguments += ["--resume", copied, "--fork-session"]
                if let cut { arguments += ["--resume-session-at", cut] }
            }
            arguments += ["--session-id", newSessionID]
        }
        if let model = nonEmpty(request.model) { arguments += ["--model", model] }
        if let effort = nonEmpty(request.effort) { arguments += ["--effort", effort] }
        if let mode = mode(of: request) { arguments += ["--permission-mode", flagName(mode: mode)] }
        // See docs/notes/implementation-notes.md#approvals
        arguments += ["--permission-prompt-tool", "stdio"]
        arguments += ["--append-system-prompt", AgentInstructions.joined(
            [request.hasNoFolder ? ClaudeNoFolder.instruction : nil, ClaudeInstructions.everySession])]
        arguments += noMods
        // See docs/notes/implementation-notes.md#shuttles-tools
        if purpose == .session { arguments += ["--allowedTools", ClaudeShuttleTools.allowRule] }
        if usesOwnSettingsOnly { arguments += ClaudeFolderTrust.ownSettingsOnly }
        let denials = purpose == .session ? (servers ?? ClaudeServerChoices(request)).settings : [:]
        guard !request.hasNoFolder else {
            return arguments + settings(ClaudeNoFolder.settings.merging(denials) { $1 }) + extra
        }
        arguments += ["--allow-dangerously-skip-permissions"]
        // See docs/notes/implementation-notes.md#extra-folders
        for folder in request.extraFolders { arguments += ["--add-dir", folder.standardizedFileURL.path] }
        if [.mode, .context].contains(purpose) { arguments += readingOnly }
        if purpose == .servers { arguments += listOnly }
        arguments += settings(denials)
        if purpose == .session, let name = nonEmpty(request.name) { arguments += ["--name", name] }
        return arguments + extra
    }

    // See docs/notes/implementation-notes.md#mods-are-blocked
    private static let noMods = ["--managed-settings", #"{"pluginConfigs":{"cc-plugin-sec-default@builtin":"#
        + #"{"options":{"allowManagedModsOnly":true}}}}"#]

    /// No hook runs, no server starts and nothing is saved just to read something.
    private static let readingOnly = ["--strict-mcp-config"] + settings(["disableAllHooks": true])
        + ["--no-session-persistence"]

    private static let listOnly = settings(["disableAllHooks": true]) + ["--no-session-persistence"]

    /// The CLI takes one `--settings`, so a launch passes all of its settings together.
    private static func settings(_ values: [String: JSONValue]) -> [String] {
        guard !values.isEmpty else { return [] }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(JSONValue.object(values)) else { return [] }
        return ["--settings", String(decoding: data, as: UTF8.self)]
    }

    /// nil when the session gets no family tools.
    static func familyRole(of request: SessionRequest, purpose: ClaudeLiveSession.Purpose) -> FamilyRole? {
        purpose == .session && !request.hasNoFolder ? request.familyRole : nil
    }

    private static func mode(of request: SessionRequest) -> String? {
        let requested = nonEmpty(request.permissionMode)
        if request.hasNoFolder { return ClaudeNoFolder.mode(requested ?? request.shownPermissionMode) }
        return requested ?? request.shownPermissionMode.flatMap { strictModes.contains($0) ? $0 : nil }
    }

    static let plan = "plan"
    /// Kept on a resume when the user saw one: the settings may have become looser since, and can't be stricter.
    private static let strictModes: Set = [plan, "default", "dontAsk"]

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
