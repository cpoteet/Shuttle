import Foundation
import ShuttleCore

// See docs/notes/implementation-notes.md#no-folder
enum ClaudeNoFolder {
    static let settings: [String: JSONValue] = ["permissions": ["allow": ["WebSearch", "WebFetch"]]]
    static let instruction = "This conversation has no project folder. Only a new file needs a place: before you create "
        + "one, ask the user where to save it and wait for the answer; then use the absolute path they give. Do not "
        + "save files the user asked for in the current directory or in a temporary or scratch directory. Running "
        + "commands, reading files and changing files that already exist need no folder, so do those without asking "
        + "where."

    static let takesNoFolders = ClaudeEngineError.controlRejected("a session without a project folder takes no folders")
}
