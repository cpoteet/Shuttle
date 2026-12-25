import Foundation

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
        let project = projects.first { $0.id == projectID }?.id ?? startProject
        let new = newSession(in: project ?? Project.noFolderID, engine: newSessionEngine)
        starts.insert(new.sessionID)
        if project == nil { folderless.insert(new.sessionID) }
        let notified = notifiedSelection
        selection = new
        notifiedSelection = notified
    }

    /// Nobody has said yet where the session works.
    public func needsFolder(_ ref: SessionRef) -> Bool { folderless.contains(ref.sessionID) }

    /// Opened by Shuttle itself, and nothing was sent in it.
    public func isUnusedStart(_ ref: SessionRef) -> Bool { starts.contains(ref.sessionID) && isBlank(ref) }

    public func dropStart(_ ref: SessionRef) {
        if isUnusedStart(ref) { forgetUnsaved(ref) }
    }
}
