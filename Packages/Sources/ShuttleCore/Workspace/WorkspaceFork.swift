import Foundation

// See docs/notes/implementation-notes.md#forking-and-going-back
extension Workspace {
    /// Without `messageID` it copies everything, or while a reply runs, everything before the message it answers.
    @discardableResult
    public func fork(_ ref: SessionRef, before messageID: UUID? = nil) -> (ref: SessionRef, message: UserMessage?) {
        let source = hostedController(for: ref)
        let cut = messageID ?? source?.messageBeingAnswered
        let listed = listedSummary(of: ref)
        let fork = SessionFork(after: nil, title: title(of: ref),
                               agentTitle: listed.flatMap { $0.hasTitle ? $0.title : nil })
        // The agent may not have saved a session's first message yet, and nothing before it is there to copy.
        let isEmpty = cut != nil && source?.model.items.first?.id == cut?.uuidString
        let new = makeCopy(of: ref, endingBefore: cut, isEmpty: isEmpty) { [weak self] ref, controller in
            if cut == nil { controller.endCopyHere() }
            self?.noteForkEnd(of: ref, in: controller, isNew: true)
        }
        links[new.sessionID] = SessionLink(parentID: agentSessionID(of: ref), isSideChat: true, fork: fork)
        save()
        show(copy: new, of: ref)
        return (new, cut.flatMap { source?.model.message($0) })
    }

    /// The session a fork was made from, and the last message of the user's that was copied.
    public func origin(ofFork ref: SessionRef) -> (ref: SessionRef, title: String, after: UUID?)? {
        guard let link = links[ref.sessionID], let fork = link.fork else { return nil }
        let origin = SessionRef(engine: ref.engine, sessionID: shuttleSessionID(for: link.parentID),
                                projectID: ref.projectID)
        guard isHostedOrListed(origin) else { return nil }
        return (origin, title(of: origin), fork.after)
    }

    /// Once the copied part is loaded, and again when an edit went back, maybe into it.
    func noteForkEnd(of ref: SessionRef, in controller: SessionController, isNew: Bool = false) {
        guard var link = links[ref.sessionID], var fork = link.fork else { return }
        if !isNew, fork.after.map({ controller.model.turn(openedBy: $0) != nil }) ?? true { return }
        let last = controller.model.turns.last { $0.origin == .user && $0.userMessageID != nil }
        guard fork.after != last?.userMessageID else { return }
        fork.after = last?.userMessageID
        link.fork = fork
        links[ref.sessionID] = link
        save()
    }

    // MARK: - Titles

    /// The title the agent lists, unless a fork has it from the original.
    func ownTitle(_ listed: SessionSummary, of sessionID: String) -> String? {
        guard listed.hasTitle else { return nil }
        let fork = links[sessionID]?.fork
        return fork?.title == listed.title || fork?.agentTitle == listed.title ? nil : listed.title
    }

    /// The first message, in a fork the first of its own.
    func titleText(of ref: SessionRef, in controller: SessionController) -> String? {
        guard let fork = links[ref.sessionID]?.fork else { return controller.firstMessageText }
        let model = controller.model
        let first = fork.after.map { model.turn(openedBy: $0).flatMap { model.messageOpening(after: $0.id) } }
            ?? model.turns.first { $0.origin == .user && $0.userMessageID != nil }?.userMessageID
        return first.flatMap { model.message($0)?.text }.flatMap { $0.allSatisfy(\.isWhitespace) ? nil : $0 }
    }

    /// An agent may give a fork the original's title whatever it is asked, so the message's first line stands in.
    func forkTitle(_ made: String?, of sessionID: String, for text: String) -> String? {
        guard let fork = links[sessionID]?.fork else { return made }
        if let made, made != fork.title, made != fork.agentTitle { return made }
        let line = text.split(whereSeparator: \.isNewline).lazy
            .map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
        return line.map { $0.count > 60 ? String($0.prefix(59)) + "…" : $0 }
    }
}
