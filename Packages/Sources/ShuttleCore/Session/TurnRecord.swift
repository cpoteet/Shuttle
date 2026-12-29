import Foundation

public struct TurnRecord: Sendable, Equatable, Identifiable {
    public let id: String
    public var origin: TurnOrigin
    public var userMessageID: UUID?
    public var startedAt: Date
    public var durationMs: Int?
    /// nil while the turn runs, and for a turn the session's end cut off.
    public var outcome: TurnOutcome?
    public var itemIDs: [String]

    public init(id: String, origin: TurnOrigin, userMessageID: UUID? = nil, startedAt: Date, durationMs: Int? = nil,
                outcome: TurnOutcome? = nil, itemIDs: [String] = []) {
        self.id = id
        self.origin = origin
        self.userMessageID = userMessageID
        self.startedAt = startedAt
        self.durationMs = durationMs
        self.outcome = outcome
        self.itemIDs = itemIDs
    }
}

public enum ChangedFiles {
    // See docs/notes/implementation-notes.md#changes-made-by-commands
    public static func shown(_ items: [ThreadItem], in folders: [URL]) -> [FileChange] {
        var order: [String] = []
        var merged: [String: FileChange] = [:]
        for item in items {
            guard case .tool(_, let result?) = item else { continue }
            for change in (result.fileChange.map { [$0] } ?? []) + result.commandChanges
            where !isScratch(change.path, outside: folders) {
                guard let earlier = merged[change.path] else {
                    order.append(change.path)
                    merged[change.path] = change
                    continue
                }
                if earlier.isNewFile, change.isDeleted {
                    order.removeAll { $0 == change.path }
                    merged[change.path] = nil
                } else {
                    merged[change.path] = earlier.followed(by: change)
                }
            }
        }
        return order.compactMap { merged[$0] }
    }

    // See docs/notes/implementation-notes.md#scratch-files
    public static func isScratch(_ path: String, outside folders: [URL]) -> Bool {
        let path = withoutPrivate(path)
        guard ["/tmp/", "/var/tmp/", "/var/folders/"].contains(where: path.hasPrefix) else { return false }
        return !folders.contains { folder in
            let root = withoutPrivate(folder.path)
            return path.hasPrefix(root.hasSuffix("/") ? root : root + "/")
        }
    }

    private static func withoutPrivate(_ path: String) -> Substring {
        path.hasPrefix("/private/") ? path.dropFirst("/private".count) : path[...]
    }

    /// Only what the agent's own edits changed.
    public static func collect(_ items: [ThreadItem], in folders: [URL]) -> [FileChange] {
        var order: [String] = []
        var merged: [String: FileChange] = [:]
        for item in items {
            guard case .tool(_, let result) = item, let change = result?.fileChange,
                  !isScratch(change.path, outside: folders) else { continue }
            if let earlier = merged[change.path] {
                merged[change.path] = FileChange(path: change.path, isNewFile: earlier.isNewFile,
                                                 hunks: earlier.hunks + change.hunks)
            } else {
                order.append(change.path)
                merged[change.path] = change
            }
        }
        return order.compactMap { merged[$0] }
    }
}

private extension FileChange {
    func followed(by later: FileChange) -> FileChange {
        let count: LineCount = switch (lineCount, later.lineCount) {
        case (.inHunks, .inHunks): .inHunks
        case (.unknown, _), (_, .unknown): .unknown
        default: .totals(added: added + later.added, removed: removed + later.removed)
        }
        return FileChange(path: path, isNewFile: isNewFile, isDeleted: later.isDeleted,
                          isFromCommand: isFromCommand && later.isFromCommand, hunks: hunks + later.hunks,
                          lineCount: count)
    }
}
