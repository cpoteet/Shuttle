/// One of the icon's five threads, a folder's color in the sidebar.
public enum FolderThread: String, Codable, CaseIterable, Sendable {
    case teal, orange, gold, red, navy

    /// A tie goes to the first case.
    static func leastUsed(in threads: [FolderThread]) -> FolderThread {
        let uses = threads.reduce(into: [:]) { $0[$1, default: 0] += 1 }
        return allCases.min { uses[$0, default: 0] < uses[$1, default: 0] } ?? .teal
    }
}
