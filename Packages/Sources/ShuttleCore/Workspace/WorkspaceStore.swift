import Foundation

/// What a session launches or resumes with, besides its folder and id.
struct SessionSettings: Codable, Equatable {
    var model: String?
    var effort: String?
    var permissionMode: String?
    var fastMode: Bool?
    var extraFolders: [URL] = []

    init(model: String? = nil, effort: String? = nil, permissionMode: String? = nil, fastMode: Bool? = nil,
         extraFolders: [URL] = []) {
        self.model = model
        self.effort = effort
        self.permissionMode = permissionMode
        self.fastMode = fastMode
        self.extraFolders = extraFolders
    }

    init(_ request: SessionRequest) {
        self.init(model: request.model, effort: request.effort, permissionMode: request.permissionMode,
                  fastMode: request.fastMode, extraFolders: request.extraFolders)
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        model = try container.decodeIfPresent(String.self, forKey: .model)
        effort = try container.decodeIfPresent(String.self, forKey: .effort)
        permissionMode = try container.decodeIfPresent(String.self, forKey: .permissionMode)
        fastMode = try container.decodeIfPresent(Bool.self, forKey: .fastMode)
        extraFolders = try container.decodeIfPresent([URL].self, forKey: .extraFolders) ?? []
    }

    func request(folder: URL, resumeSessionID: String? = nil, newSessionID: String? = nil) -> SessionRequest {
        SessionRequest(folder: folder, resumeSessionID: resumeSessionID, newSessionID: newSessionID, model: model,
                       effort: effort, permissionMode: permissionMode, fastMode: fastMode, extraFolders: extraFolders)
    }
}

struct WorkspaceState: Codable, Equatable {
    var projects: [Project] = []
    /// By session id.
    var titles: [String: String] = [:]
    var selection: SessionRef?
    /// By session id: the user message ids whose replies were undone.
    var undone: [String: [UUID]] = [:]
    /// By session id.
    var sessionSettings: [String: SessionSettings] = [:]
    /// Newest first.
    var recentFolders: [URL] = []
    /// Shuttle's session id to the id the agent assigned, where they differ.
    var aliases: [String: String] = [:]
    var lastUsedEngine: EngineID?

    init() {}

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        projects = try container.decodeIfPresent([Project].self, forKey: .projects) ?? []
        titles = try container.decodeIfPresent([String: String].self, forKey: .titles) ?? [:]
        selection = try container.decodeIfPresent(SessionRef.self, forKey: .selection)
        undone = try container.decodeIfPresent([String: [UUID]].self, forKey: .undone) ?? [:]
        sessionSettings = try container.decodeIfPresent([String: SessionSettings].self, forKey: .sessionSettings) ?? [:]
        recentFolders = try container.decodeIfPresent([URL].self, forKey: .recentFolders) ?? []
        aliases = (try? container.decodeIfPresent([String: String].self, forKey: .aliases)) ?? [:]
        lastUsedEngine = try? container.decodeIfPresent(EngineID.self, forKey: .lastUsedEngine)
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
