import Foundation

/// What adding a folder does. See docs/notes/implementation-notes.md#main-window
public struct FolderIntake {
    private let draft: ComposerDraft
    private let hasNoFolder: Bool
    private let addExtraFolder: (URL) -> Void

    public init(draft: ComposerDraft, hasNoFolder: Bool, addExtraFolder: @escaping (URL) -> Void) {
        self.draft = draft
        self.hasNoFolder = hasNoFolder
        self.addExtraFolder = addExtraFolder
    }

    public func take(_ folder: URL) {
        if hasNoFolder { draft.insert(folder: folder) } else { addExtraFolder(folder) }
    }

    /// For the typed command.
    public func command(choose: () -> Void) {
        guard hasNoFolder else { return choose() }
        draft.show("Adding a folder isn’t available without a project folder.")
    }
}
