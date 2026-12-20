import Foundation

struct WorkspaceState: Codable, Equatable {
    var projects: [Project] = []
    /// By session id.
    var titles: [String: String] = [:]
    var selection: SessionRef?
    /// By session id: the user message ids whose replies were undone.
    var undone: [String: [UUID]] = [:]

    init() {}

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        projects = try container.decodeIfPresent([Project].self, forKey: .projects) ?? []
        titles = try container.decodeIfPresent([String: String].self, forKey: .titles) ?? [:]
        selection = try container.decodeIfPresent(SessionRef.self, forKey: .selection)
        undone = try container.decodeIfPresent([String: [UUID]].self, forKey: .undone) ?? [:]
    }
}

// See docs/notes/implementation-notes.md#workspace
struct WorkspaceStore {
    let file: URL

    init(storage: URL) {
        file = storage.appending(path: "workspace.json")
    }

    func load() -> WorkspaceState {
        guard FileManager.default.fileExists(atPath: file.path) else { return WorkspaceState() }
        if let data = try? Data(contentsOf: file),
           let state = try? JSONDecoder().decode(WorkspaceState.self, from: data) {
            return state
        }
        let setAside = file.deletingLastPathComponent().appending(path: file.lastPathComponent + ".unreadable")
        _ = try? FileManager.default.replaceItemAt(setAside, withItemAt: file)
        return WorkspaceState()
    }

    func save(_ state: WorkspaceState) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(state) else { return }
        let folder = file.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }
}
