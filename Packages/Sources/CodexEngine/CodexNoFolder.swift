import Foundation
import ShuttleCore

// See docs/notes/implementation-notes.md#no-folder
enum CodexNoFolder {
    static let modes = [CodexModes.readOnly, CodexModes.plan]
    static let instruction = "This conversation has no project folder. Before you create or change any file, ask the "
        + "user where to save it and wait for the answer; never pick a place yourself. The sandbox starts read-only. "
        + "Once the user has given a folder, write there by requesting escalated permissions for that command or edit, "
        + "so the user can approve it. Do not refuse because the sandbox is read-only."

    static let takesNoFolders = CodexError.rejected(code: 0,
                                                    message: "a session without a project folder takes no folders")

    /// `request` as it may open; one with a folder comes back unchanged.
    static func request(_ request: SessionRequest) -> SessionRequest {
        guard request.hasNoFolder else { return request }
        let isPlan = (request.permissionMode ?? request.shownPermissionMode) == CodexModes.plan
        var result = request
        result.permissionMode = isPlan ? CodexModes.plan : CodexModes.readOnly
        result.previousPermissionMode = isPlan ? CodexModes.readOnly : nil
        result.shownPermissionMode = nil
        result.extraFolders = []
        result.droppedFolders = []
        return result
    }

    /// Throws for a control that would let the session do more than it opened with.
    static func check(_ control: SessionControl) throws {
        switch control {
        case .setPermissionMode(let mode) where !modes.contains(mode): throw CodexLiveSession.noSuchMode
        case .setExtraFolders(let folders) where !folders.isEmpty: throw takesNoFolders
        default: break
        }
    }
}
