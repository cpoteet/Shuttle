import Foundation

// See docs/notes/implementation-notes.md#new-in-the-thread
struct SessionNews {
    /// What the user has in front of them, from the moment they turned to it.
    struct Look {
        let ref: SessionRef
        /// Up to here everything was seen before.
        var seenUntil: Date
        let began: Date
        /// The user answered, so nothing is new in it any more.
        var isAnswered = false
        /// The thread was on screen, not only chosen.
        var wasShown = false
    }

    /// By session id.
    var seenAt: [String: Date]
    /// Everything before it counts as seen.
    let since: Date
    var look: Look?
    /// The thread on screen, once its history is in.
    var threadRef: SessionRef?
    weak var thread: SessionController?

    init(_ state: WorkspaceState, now: Date) {
        seenAt = state.seenAt
        since = state.newSince ?? now
    }

    static func firstNew(in items: [ThreadItem], after seen: Date, until began: Date) -> String? {
        items.first { item in
            guard case .session(let line) = item, line.isIncoming, let at = line.at else { return false }
            return at > seen && at <= began
        }?.id
    }
}

extension Workspace {
    /// The selected session's thread is about to show, with its history.
    public func threadShown(_ controller: SessionController, of ref: SessionRef) {
        guard ref == selection, news.thread !== controller else { return }
        news.thread = controller
        news.threadRef = ref
        if news.look?.ref == ref { news.look?.wasShown = true }
        if controller.model.newItemID != nil { controller.model.newItemID = nil }
        markNew()
    }

    /// Another session is selected, or none.
    func noteSelectedForNews() {
        news.thread = nil
        news.threadRef = nil
        noteLook()
    }

    /// What the user has in front of them may have changed; returns whether `seenAt` did.
    @discardableResult
    func noteLook() -> Bool {
        let viewed = viewed
        guard news.look?.ref != viewed else { return false }
        let ended = endLook()
        if let viewed {
            let began = now()
            news.look = SessionNews.Look(ref: viewed, seenUntil: lastSeen(viewed, before: began), began: began,
                                         wasShown: news.threadRef == viewed)
            markNew()
        }
        return ended
    }

    @discardableResult
    func endLook() -> Bool {
        guard let look = news.look else { return false }
        news.look = nil
        guard look.wasShown, !isUnusedStart(look.ref) else { return false }
        news.seenAt[look.ref.sessionID] = now()
        return true
    }

    func noteAnswered(_ ref: SessionRef, in controller: SessionController) {
        if news.look?.ref == ref { news.look?.isAnswered = true }
        if controller.model.newItemID != nil { controller.model.newItemID = nil }
    }

    /// `records` can arrive after a thread was opened, and say that its news was read elsewhere.
    func companionRecordsChanged() {
        guard let look = news.look, !look.isAnswered else { return }
        let seen = lastSeen(look.ref, before: look.began)
        guard seen > look.seenUntil else { return }
        news.look?.seenUntil = seen
        guard news.threadRef == look.ref, let model = news.thread?.model, model.newItemID != nil else { return }
        let first = SessionNews.firstNew(in: model.items, after: seen, until: look.began)
        if model.newItemID != first { model.newItemID = first }
    }

    /// A mark that still shows stays where it is.
    private func markNew() {
        guard let look = news.look, !look.isAnswered, news.threadRef == look.ref, let model = news.thread?.model,
              model.newItemID == nil,
              let first = SessionNews.firstNew(in: model.items, after: look.seenUntil, until: look.began) else { return }
        model.newItemID = first
    }

    private func lastSeen(_ ref: SessionRef, before now: Date) -> Date {
        let elsewhere = records[ref.engine]?.seenAt[agentSessionID(of: ref)].flatMap { $0 <= now ? $0 : nil }
        return max(news.since, news.seenAt[ref.sessionID] ?? .distantPast, elsewhere ?? .distantPast)
    }

    // MARK: - The session a line names

    /// By the agent's id, else by its title within the family; nil when no session or more than one fits.
    public func session(for line: SessionLine, near ref: SessionRef) -> SessionRef? {
        if let id = line.sessionID {
            let found = session(withAgentID: id, near: ref)
            return found == ref ? nil : found
        }
        return Self.session(titled: line.name, inFamilyOf: ref, among: sessions[ref.projectID] ?? [])
    }

    /// Of `ref`'s engine, in its project first.
    public func session(withAgentID id: String, near ref: SessionRef) -> SessionRef? {
        for project in [ref.projectID] + sections.map(\.id).filter({ $0 != ref.projectID }) {
            let found = sessions[project]?.first { $0.ref.engine == ref.engine && agentSessionID(of: $0.ref) == id }
            if let found { return found.ref }
        }
        return nil
    }

    static func session(titled title: String, inFamilyOf ref: SessionRef, among listed: [SidebarSession])
        -> SessionRef? {
        guard let own = listed.first(where: { $0.ref == ref }) else { return nil }
        let top = own.parent ?? ref
        let matches = listed.filter { ($0.ref == top || $0.parent == top) && $0.ref != ref && $0.title == title }
        return matches.count == 1 ? matches[0].ref : nil
    }
}

extension SessionLine {
    func arrived(at date: Date) -> SessionLine {
        at == nil ? SessionLine(id: id, kind: kind, name: name, sessionID: sessionID, text: text, at: date,
                                toolCallID: toolCallID) : self
    }
}
