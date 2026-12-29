import Foundation

// See docs/notes/implementation-notes.md#worktrees
/// The checkout a folder is in: a repository's main folder, or a worktree of it.
public struct GitCheckout: Sendable, Equatable {
    public let folder: URL
    public let isWorktree: Bool
    /// The path of the git directory all the repository's checkouts share.
    private let shared: String

    /// nil outside a repository, and for a folder that is gone and has none above it.
    public init?(containing folder: URL) {
        var place = Self.real(folder)
        while true {
            let git = place.appending(path: ".git")
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: git.path(percentEncoded: false), isDirectory: &isDirectory) {
                if isDirectory.boolValue {
                    (self.folder, isWorktree, shared) = (place, false, FolderPath.key(git))
                    return
                }
                if let shared = Self.sharedDirectory(from: git, in: place) {
                    (self.folder, isWorktree, self.shared) = (place, true, shared)
                    return
                }
            }
            guard place.pathComponents.count > 1 else { return nil }
            place.deleteLastPathComponent()
        }
    }

    /// The repository's main folder; nil for a repository without one.
    public var main: URL? {
        let shared = URL(filePath: shared, directoryHint: .isDirectory)
        return shared.lastPathComponent == ".git" ? shared.deletingLastPathComponent() : nil
    }

    /// False for a folder inside the checkout, which can be missing while the checkout is there.
    public func isAt(_ folder: URL) -> Bool { FolderPath.key(self.folder) == FolderPath.key(Self.real(folder)) }

    /// Where a session of `project` works while its agent is in `folder`; nil unless that is another worktree of the
    /// project's repository.
    public static func worktree(at folder: URL, for project: URL) -> URL? {
        guard let checkout = GitCheckout(containing: folder), checkout.isWorktree,
              let own = GitCheckout(containing: project), own.shared == checkout.shared,
              FolderPath.key(own.folder) != FolderPath.key(checkout.folder) else { return nil }
        return checkout.folder
    }

    /// nil for a submodule, whose `.git` is a file too.
    private static func sharedDirectory(from file: URL, in folder: URL) -> String? {
        guard let text = try? String(contentsOf: file, encoding: .utf8), text.hasPrefix("gitdir:") else { return nil }
        let path = text.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespacesAndNewlines)
        let own = real(path.hasPrefix("/") ? URL(filePath: path, directoryHint: .isDirectory) : folder.appending(path: path))
        let worktrees = own.deletingLastPathComponent()
        guard worktrees.lastPathComponent == "worktrees" else { return nil }
        return FolderPath.key(worktrees.deletingLastPathComponent())
    }

    private static func real(_ folder: URL) -> URL {
        URL(filePath: FolderPath.key(folder.standardizedFileURL.resolvingSymlinksInPath()), directoryHint: .isDirectory)
    }
}
