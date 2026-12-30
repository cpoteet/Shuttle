import Foundation

// See docs/notes/implementation-notes.md#who-started-a-session
extension Workspace {
    /// The session that started this one, also for a side chat; nil when the same list doesn't show it.
    public func parent(of ref: SessionRef) -> SessionRef? {
        ancestors(of: ref, among: listedRefs(in: ref.projectID)).first
    }

    /// The sub-sessions it started itself, newest first. Side chats are none.
    public func children(of ref: SessionRef) -> [SessionRef] {
        let listed = listedRefs(in: ref.projectID)
        return (sessions[ref.projectID] ?? []).map(\.ref).filter {
            !isSideChat($0) && ancestors(of: $0, among: listed).first == ref
        }
    }

    public func isSideChat(_ ref: SessionRef) -> Bool { link(of: ref)?.isSideChat ?? false }

    /// What a row says for its session and for those that only it stands for.
    public func status(of ref: SessionRef, hiding inside: [SessionRef]) -> SessionStatus {
        let own = status(of: ref)
        guard !inside.isEmpty else { return own }
        let all = [own] + inside.map { status(of: $0) }
        return [.approval, .question, .failed, .working].first(where: all.contains) ?? own
    }

    /// From its parent to the top; empty when the links lead back to one of them.
    func ancestors(of ref: SessionRef, among listed: Set<SessionRef>) -> [SessionRef] {
        var chain: [SessionRef] = []
        var last = ref
        while let link = link(of: last) {
            let parent = SessionRef(engine: ref.engine, sessionID: shuttleSessionID(for: link.parentID),
                                    projectID: ref.projectID)
            guard listed.contains(parent) else { break }
            if parent == ref || chain.contains(parent) { return [] }
            chain.append(parent)
            last = parent
        }
        return chain
    }

    private func link(of ref: SessionRef) -> SessionLink? {
        links[ref.sessionID] ?? records[ref.engine]?.links[agentSessionID(of: ref)]
    }

    private func listedRefs(in projectID: UUID) -> Set<SessionRef> { Set((sessions[projectID] ?? []).map(\.ref)) }

    /// Its own link, and those that name it as the parent. A fork keeps its link: its name depends on the original's.
    func forgetLinks(of ref: SessionRef) {
        let ids = [ref.sessionID, agentSessionID(of: ref)]
        for (child, link) in links where ids.contains(link.parentID) { noteRoleChanged(of: child) }
        links = links.filter { child, link in
            child != ref.sessionID && (link.fork != nil || !ids.contains(link.parentID))
        }
    }

    // MARK: - Records of another app

    /// One reading at a time for each engine; asked meanwhile, it reads once more.
    func readCompanionRecords(of engine: any AgentEngine) {
        let id = engine.descriptor.id
        guard recordReadings[id] == nil else {
            recordsAskedAgain.insert(id)
            return
        }
        recordReadings[id] = Task(priority: .utility) { [weak self] in
            repeat {
                self?.recordsAskedAgain.remove(id)
                let read = await engine.companionRecords()
                self?.noteRecords(read, of: id)
            } while self?.recordsAskedAgain.contains(id) == true
            self?.recordReadings[id] = nil
        }
    }

    private func noteRecords(_ read: CompanionRecords, of engine: EngineID) {
        let known = records[engine]
        guard read != known else { return }
        records[engine] = read
        if read.links != known?.links ?? [:] { rebuildSessions() }
    }

    /// For tests.
    func companionRecordsRead() async {
        while let reading = recordReadings.values.first { await reading.value }
    }
}
