import Foundation
import ShuttleCore

// See docs/notes/implementation-notes.md#no-folder
enum ClaudeNoFolder {
    static let modes = [asking, plan]
    static let settings = #"{"permissions":{"allow":["WebSearch","WebFetch"]}}"#
    static let instruction = "This conversation has no project folder. Only a new file needs a place: before you create "
        + "one, ask the user where to save it and wait for the answer; then use the absolute path they give. Do not "
        + "save files the user asked for in the current directory or in a temporary or scratch directory. Running "
        + "commands, reading files and changing files that already exist need no folder, so do those without asking "
        + "where."
    static let launchArguments = ["--settings", settings]

    static let noSuchMode = ClaudeEngineError.controlRejected("this session has no such permission mode")
    static let takesNoFolders = ClaudeEngineError.controlRejected("a session without a project folder takes no folders")

    private static let asking = "default"
    private static let plan = "plan"

    static func mode(_ requested: String?) -> String {
        requested == plan ? plan : asking
    }

    /// Throws for a control that would let the session do more than it opened with.
    static func check(_ control: SessionControl) throws {
        switch control {
        case .setPermissionMode(let mode) where !modes.contains(mode): throw noSuchMode
        case .setExtraFolders(let folders) where !folders.isEmpty: throw takesNoFolders
        default: break
        }
    }

    /// An approved plan names its mode: with a plain allow the CLI would pick one.
    static func decision(_ decision: ApprovalDecision, onPlan: Bool) -> ApprovalDecision {
        switch decision {
        case .allow, .allowForSession, .allowAndSetMode: onPlan ? .allowAndSetMode(asking) : .allow
        case .deny, .answer: decision
        }
    }
}
