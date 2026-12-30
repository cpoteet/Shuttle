import Foundation
import ShuttleCore

// See docs/notes/implementation-notes.md#codex-resume-mode
enum CodexRollout {
    /// The sandbox, approvals and collaboration mode a thread last had; nil when its file can't tell.
    static func lastSettings(at path: URL) -> CodexSettings? {
        guard path.pathExtension == "jsonl", let file = try? Data(contentsOf: path, options: .mappedIfSafe),
              case .found(let contextStart, let context) = lastLine(#""turn_context""#, in: file, where: {
                  $0["type"] == "turn_context"
              }),
              let ran = sandboxType(context["sandbox_policy"]) else { return nil }

        var fields: [String: JSONValue] = [:]
        fields["approvalPolicy"] = context["approval_policy"]
        fields["approvalsReviewer"] = context["approvals_reviewer"]
        fields["collaborationMode"] = context["collaboration_mode"]
        var sandbox = ran
        if case .found(let start, let line) = lastLine(#""thread_settings_applied""#, in: file, where: {
            $0["payload"]?["type"] == "thread_settings_applied"
        }), let applied = line["thread_settings"] {
            fields["collaborationMode"] = applied["collaboration_mode"] ?? fields["collaborationMode"]
            fields["activePermissionProfile"] = applied["active_permission_profile"]
            if start > contextStart {
                fields["approvalPolicy"] = applied["approval_policy"] ?? fields["approvalPolicy"]
                fields["approvalsReviewer"] = applied["approvals_reviewer"] ?? fields["approvalsReviewer"]
                if let set = sandboxType(ofProfile: applied["permission_profile"]) {
                    let hasProfile = applied["active_permission_profile"]?["id"]?.stringValue != nil
                    if hasProfile || CodexModes.isLooser(ran, than: set) { sandbox = set }
                }
            }
        }
        fields["sandboxPolicy"] = ["type": .string(sandbox)]
        return CodexSettings(.object(fields))
    }

    /// The last reading of a thread's context; nil when its file has none, or one taken on another model than `model`.
    static func contextUsage(at path: URL, for model: String?) -> ContextUsage? {
        guard path.pathExtension == "jsonl", let file = try? Data(contentsOf: path, options: .mappedIfSafe),
              case .found(let start, let line) = lastLine(#""token_count""#, in: file, where: {
                  $0["payload"]?["type"] == "token_count" && $0["payload"]?["info"]?.objectValue != nil
              }) else { return nil }
        if let model {
            guard case .found(_, let turn) = lastLine(#""turn_context""#, in: file[..<start], where: {
                $0["type"] == "turn_context"
            }), turn["model"]?.stringValue == model else { return nil }
        }
        return CodexUsage.contextUsage(fromRollout: line["info"] ?? .null)
    }

    private static func sandboxType(_ policy: JSONValue?) -> String? {
        policy?["type"]?.stringValue.flatMap(CodexModes.sandboxType(named:))
    }

    private static func sandboxType(ofProfile profile: JSONValue?) -> String? {
        guard profile?["type"] != "disabled" else { return "dangerFullAccess" }
        guard profile?["type"] == "managed", profile?["file_system"]?["type"] == "restricted",
              let entries = profile?["file_system"]?["entries"]?.arrayValue, !entries.isEmpty else { return nil }
        let access = entries.map { $0["access"]?.stringValue }
        if access.contains("write") { return "workspaceWrite" }
        return access.allSatisfy { $0 == "read" || $0 == "none" } ? "readOnly" : nil
    }

    // MARK: - Lines

    private enum Line {
        case found(start: Int, payload: JSONValue)
        case unreadable
        case missing
    }

    /// The last line with `marker` that `matches`; one that can't be read hides what came before it.
    private static func lastLine(_ marker: String, in file: Data, where matches: (JSONValue) -> Bool) -> Line {
        let newline = UInt8(ascii: "\n")
        var end = file.endIndex
        while let hit = file.range(of: Data(marker.utf8), options: .backwards, in: file.startIndex..<end) {
            let start = file[..<hit.lowerBound].lastIndex(of: newline).map { $0 + 1 } ?? file.startIndex
            let stop = file[hit.upperBound...].firstIndex(of: newline) ?? file.endIndex
            guard let line = try? JSONDecoder().decode(JSONValue.self, from: file[start..<stop]) else {
                return .unreadable
            }
            if matches(line) { return .found(start: start, payload: line["payload"] ?? .null) }
            end = start
        }
        return .missing
    }
}

// MARK: - The mode a saved thread opens in

/// What decides it when the request names no sandbox.
struct CodexResume: Sendable {
    /// From the thread's own file; nil when it can't tell.
    let last: CodexSettings?
    /// nil when Codex did not say.
    let config: CodexSettings?
    /// As `thread/read` names them; only shown.
    var model: String?
    var effort: String?
    /// The sandbox of the mode the user saw before the open.
    var shownSandbox: String?

    /// Sent on the resume, which would otherwise take the config's.
    var sandboxToRestore: String? {
        CodexModes.sandboxToRestore(last: last, config: config, shown: shownSandbox)
    }

    /// As the thread opens; nil fields can't be said.
    private var settings: CodexSettings? {
        guard var result = last ?? config else { return nil }
        if let sandboxToRestore {
            result.sandboxPolicy = ["type": .string(sandboxToRestore)]
            result.activeProfile = nil
        } else if last != nil, result.activeProfile == nil {
            result.sandboxPolicy = config?.sandboxPolicy
        }
        return result
    }

    var expectedSandbox: String? { sandboxToRestore ?? settings?.sandboxType }

    var shown: ResumeSettings {
        var shown = ResumeSettings(model: model, effort: effort)
        guard let settings, settings.sandboxType != nil, settings.policyName != nil else { return shown }
        shown.permissionMode = CodexModes.id(for: settings)
        if shown.permissionMode == CodexModes.plan {
            shown.previousPermissionMode = CodexModes.id(for: settings, ignoringPlan: true)
        }
        return shown
    }
}
