import Foundation

/// Where a session without a message was, to open one like it at a later launch.
public struct StartPlace: Codable, Equatable, Sendable {
    /// nil while the user hadn't chosen a folder.
    public let projectID: UUID?
    public let engine: EngineID

    public init(projectID: UUID?, engine: EngineID) {
        self.projectID = projectID
        self.engine = engine
    }
}

// See docs/notes/implementation-notes.md#the-start-page
extension Workspace {
    /// Where a new session starts when nothing says where; nil when the user has to choose.
    public var startProject: UUID? {
        if let lastUsedProject, projects.contains(where: { $0.id == lastUsedProject }) { return lastUsedProject }
        if projects.count == 1 { return projects[0].id }
        guard lastUsedProject == nil, let recent = recentFolders.first.map(FolderPath.key) else { return nil }
        return projects.first { FolderPath.key($0.folder) == recent }?.id
    }

    /// Selects a new session in that project, else where one starts by itself.
    public func openStart(in projectID: UUID? = nil) {
        openStart(inKnown: projects.first { $0.id == projectID }?.id ?? startProject, engine: newSessionEngine)
    }

    /// The same with a place from an earlier launch, whose project or agent may be gone.
    public func openStart(at place: StartPlace) {
        let project = place.projectID.flatMap { id in sections.first { $0.id == id }?.id ?? startProject }
        openStart(inKnown: project, engine: engines[place.engine] != nil && isShown(place.engine) ? place.engine : newSessionEngine)
    }

    private func openStart(inKnown project: UUID?, engine: EngineID) {
        let new = newSession(in: project ?? Project.noFolderID, engine: engine)
        starts.insert(new.sessionID)
        if project == nil { folderless.insert(new.sessionID) }
        let notified = notifiedSelection
        selection = new
        notifiedSelection = notified
    }

    /// nil once the agent has a message of the session.
    public func startPlace(ofSession sessionID: String) -> StartPlace? {
        guard let ref = unsavedSession(sessionID) else { return nil }
        return StartPlace(projectID: needsFolder(ref) ? nil : ref.projectID, engine: ref.engine)
    }

    /// Nobody has said yet where the session works.
    public func needsFolder(_ ref: SessionRef) -> Bool { folderless.contains(ref.sessionID) }

    /// Opened by Shuttle itself, and nothing was sent in it.
    public func isUnusedStart(_ ref: SessionRef) -> Bool { starts.contains(ref.sessionID) && isBlank(ref) }

    public func dropStart(_ ref: SessionRef) {
        if isUnusedStart(ref) { forgetUnsaved(ref) }
    }
}
