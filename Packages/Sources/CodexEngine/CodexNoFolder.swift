import Foundation
import ShuttleCore

// See docs/notes/implementation-notes.md#no-folder
enum CodexNoFolder {
    static let instruction = "This conversation has no project folder. Only a new file needs a place: before you create "
        + "one, ask the user where to save it and wait for the answer; never pick a place yourself. Running commands, "
        + "reading files and changing files that already exist need no folder, so do those without asking where. When "
        + "the sandbox does not let you write in a folder the user has given, or to a file that already exists, "
        + "request escalated permissions for that command or edit, so the user can approve it. Do not refuse because "
        + "the sandbox is read-only."

    static let takesNoFolders = CodexError.rejected(code: 0,
                                                    message: "a session without a project folder takes no folders")

    /// `request` as it may open; one with a folder comes back unchanged.
    static func request(_ request: SessionRequest) -> SessionRequest {
        guard request.hasNoFolder else { return request }
        var result = request
        result.extraFolders = []
        result.droppedFolders = []
        return result
    }
}
