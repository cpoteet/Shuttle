import Foundation

/// A folder with settings of its own for an agent, which wait for the user's yes.
public struct TrustQuestion: Equatable, Sendable {
    public let folder: URL
    public let engine: EngineID
    public let agentName: String
}

// See docs/notes/implementation-notes.md#folders-nobody-trusted-yet
extension Workspace {
    /// Asks about the selected session's folder, once for each folder and agent.
    public func considerTrust() async {
        guard trustQuestion == nil, let selection, selection.projectID != Project.noFolderID,
              let folder = sections.first(where: { $0.id == selection.projectID })?.folder,
              let engine = engines[selection.engine], await engine.asksToTrust(folder),
              trustQuestion == nil, self.selection == selection else { return }
        trustQuestion = TrustQuestion(folder: folder, engine: selection.engine,
                                      agentName: engine.descriptor.displayName)
    }

    public func answerTrust(_ trusted: Bool) async {
        guard let question = trustQuestion else { return }
        trustQuestion = nil
        await engines[question.engine]?.setTrust(trusted, for: question.folder)
        if trusted { await refreshCatalogs(of: [question.engine]) }
        await considerTrust()
    }
}
