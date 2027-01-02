import Foundation

/// What a session launches or resumes with, besides its folder and id.
struct SessionSettings: Codable, Equatable {
    var model: String?
    var effort: String?
    var permissionMode: String?
    var previousPermissionMode: String?
    var fastMode: Bool?
    var extraFolders: [URL] = []
    /// See docs/notes/implementation-notes.md#controls-before-the-first-message
    var droppedFolders: [URL] = []
    /// nil when nothing was ever chosen, which is not the same as an empty value.
    var toolServers: ToolServerChoices?
    var usesMacApps = false

    init(model: String? = nil, effort: String? = nil, permissionMode: String? = nil,
         previousPermissionMode: String? = nil, fastMode: Bool? = nil, extraFolders: [URL] = [],
         droppedFolders: [URL] = [], toolServers: ToolServerChoices? = nil, usesMacApps: Bool = false) {
        self.model = model
        self.effort = effort
        self.permissionMode = permissionMode
        self.previousPermissionMode = previousPermissionMode
        self.fastMode = fastMode
        self.extraFolders = extraFolders
        self.droppedFolders = droppedFolders
        self.toolServers = toolServers
        self.usesMacApps = usesMacApps
    }

    init(_ request: SessionRequest) {
        self.init(model: request.model, effort: request.effort, permissionMode: request.permissionMode,
                  previousPermissionMode: request.previousPermissionMode, fastMode: request.fastMode,
                  extraFolders: request.extraFolders, droppedFolders: request.droppedFolders,
                  toolServers: request.toolServers, usesMacApps: request.usesMacApps)
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        model = try container.decodeIfPresent(String.self, forKey: .model)
        effort = try container.decodeIfPresent(String.self, forKey: .effort)
        permissionMode = try container.decodeIfPresent(String.self, forKey: .permissionMode)
        previousPermissionMode = try? container.decodeIfPresent(String.self, forKey: .previousPermissionMode)
        fastMode = try container.decodeIfPresent(Bool.self, forKey: .fastMode)
        extraFolders = try container.decodeIfPresent([URL].self, forKey: .extraFolders) ?? []
        droppedFolders = (try? container.decodeIfPresent([URL].self, forKey: .droppedFolders)) ?? []
        toolServers = try? container.decodeIfPresent(ToolServerChoices.self, forKey: .toolServers)
        usesMacApps = (try? container.decodeIfPresent(Bool.self, forKey: .usesMacApps)) ?? false
    }

    func request(folder: URL, resumeSessionID: String? = nil, newSessionID: String? = nil) -> SessionRequest {
        SessionRequest(folder: folder, resumeSessionID: resumeSessionID, newSessionID: newSessionID, model: model,
                       effort: effort, permissionMode: permissionMode,
                       previousPermissionMode: previousPermissionMode, fastMode: fastMode, extraFolders: extraFolders,
                       droppedFolders: droppedFolders, toolServers: toolServers, usesMacApps: usesMacApps)
    }
}

struct WorkspaceState: Codable, Equatable {
    var projects: [Project] = []
    /// How many projects the sidebar lists above No folder.
    var noFolderIndex = 0
    /// By session id.
    var titles: [String: String] = [:]
    /// By session id.
    var sessionSettings: [String: SessionSettings] = [:]
    /// Newest first.
    var recentFolders: [URL] = []
    /// Shuttle's session id to the id the agent assigned, where they differ.
    var aliases: [String: String] = [:]
    var lastUsedEngine: EngineID?
    var lastUsedProject: UUID?
    /// By raw engine id.
    var defaults: [String: SessionDefaults] = [:]
    /// By raw engine id.
    var serverDefaults: [String: ToolServerChoices] = [:]
    /// By Homebrew package name.
    var latestVersions: [String: String] = [:]
    var updatesCheckedAt: Date?
    var latestRelease: String?
    var releaseCheckedAt: Date?
    var releaseHiddenUntil: Date?
    /// By raw engine id.
    var agentStates: [String: AgentState] = [:]
    /// Raw engine ids.
    var agentsUsedAnyway: Set<String> = []
    /// By session id.
    var generatedTitles: [String: String] = [:]
    /// Session ids that got no title in two tries.
    var titlesGivenUp: Set<String> = []
    /// By session id.
    var marks: [String: SessionMark] = [:]
    /// By sub-session id, those Shuttle started.
    var links: [String: SessionLink] = [:]
    /// By session id: when the user last had it in front of them.
    var seenAt: [String: Date] = [:]
    /// Everything before it counts as seen.
    var newSince: Date?
    /// By parent id: reports it hasn't been given.
    var waitingReports: [String: [SessionReport]] = [:]
    /// Sub-sessions that owe their parent a report.
    var owedReports: Set<String> = []

    init() {}

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        projects = try container.decodeIfPresent([Project].self, forKey: .projects) ?? []
        noFolderIndex = (try? container.decodeIfPresent(Int.self, forKey: .noFolderIndex)) ?? 0
        titles = try container.decodeIfPresent([String: String].self, forKey: .titles) ?? [:]
        sessionSettings = try container.decodeIfPresent([String: SessionSettings].self, forKey: .sessionSettings) ?? [:]
        recentFolders = try container.decodeIfPresent([URL].self, forKey: .recentFolders) ?? []
        aliases = (try? container.decodeIfPresent([String: String].self, forKey: .aliases)) ?? [:]
        lastUsedEngine = try? container.decodeIfPresent(EngineID.self, forKey: .lastUsedEngine)
        lastUsedProject = try? container.decodeIfPresent(UUID.self, forKey: .lastUsedProject)
        defaults = (try? container.decodeIfPresent([String: SessionDefaults].self, forKey: .defaults)) ?? [:]
        serverDefaults = (try? container.decodeIfPresent([String: ToolServerChoices].self,
                                                         forKey: .serverDefaults)) ?? [:]
        latestVersions = (try? container.decodeIfPresent([String: String].self, forKey: .latestVersions)) ?? [:]
        updatesCheckedAt = try? container.decodeIfPresent(Date.self, forKey: .updatesCheckedAt)
        latestRelease = try? container.decodeIfPresent(String.self, forKey: .latestRelease)
        releaseCheckedAt = try? container.decodeIfPresent(Date.self, forKey: .releaseCheckedAt)
        releaseHiddenUntil = try? container.decodeIfPresent(Date.self, forKey: .releaseHiddenUntil)
        agentStates = (try? container.decodeIfPresent([String: AgentState].self, forKey: .agentStates)) ?? [:]
        agentsUsedAnyway = (try? container.decodeIfPresent(Set<String>.self, forKey: .agentsUsedAnyway)) ?? []
        generatedTitles = (try? container.decodeIfPresent([String: String].self, forKey: .generatedTitles)) ?? [:]
        titlesGivenUp = (try? container.decodeIfPresent(Set<String>.self, forKey: .titlesGivenUp)) ?? []
        marks = (try? container.decodeIfPresent([String: SessionMark].self, forKey: .marks)) ?? [:]
        links = (try? container.decodeIfPresent([String: SessionLink].self, forKey: .links)) ?? [:]
        seenAt = (try? container.decodeIfPresent([String: Date].self, forKey: .seenAt)) ?? [:]
        newSince = try? container.decodeIfPresent(Date.self, forKey: .newSince)
        waitingReports = (try? container.decodeIfPresent([String: [SessionReport]].self,
                                                         forKey: .waitingReports)) ?? [:]
        owedReports = (try? container.decodeIfPresent(Set<String>.self, forKey: .owedReports)) ?? []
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

    /// Returns whether it was written.
    @discardableResult
    func save(_ state: WorkspaceState) -> Bool {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(state) else { return false }
        let folder = file.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return (try? data.write(to: file, options: .atomic)) != nil
    }
}
