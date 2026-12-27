import Foundation

// See docs/notes/implementation-notes.md#session-titles
extension Workspace {
    private enum TitleAnswer {
        case title(String)
        /// The user or the agent named the session meanwhile.
        case alreadyNamed
        case failed
    }

    /// `listed`: the engine's entry; nil while it has none.
    func name(of sessionID: String, listedAs listed: SessionSummary?) -> String {
        titles[sessionID] ?? listed.flatMap { ownTitle($0, of: sessionID) } ?? generatedTitles[sessionID]
            ?? links[sessionID]?.fork?.title ?? listed?.title ?? "New session"
    }

    func replyStarted(in controller: SessionController, of ref: SessionRef) {
        guard !isNamed(ref), !titlesGivenUp.contains(ref.sessionID), titleText(of: ref, in: controller) != nil,
              controller.titleAttempts.replyStarted() else { return }
        askForTitle(of: ref, from: controller)
    }

    func replyEnded(in controller: SessionController, of ref: SessionRef) {
        guard controller.titleAttempts.replyEnded() else { return }
        askForTitle(of: ref, from: controller)
    }

    /// In Shuttle, or by the agent as last listed; only a new listing says whether the agent has named it since.
    private func isNamed(_ ref: SessionRef) -> Bool {
        if titles[ref.sessionID] != nil || generatedTitles[ref.sessionID] != nil { return true }
        return listedSummary(of: ref).flatMap { ownTitle($0, of: ref.sessionID) } != nil
    }

    private func askForTitle(of ref: SessionRef, from controller: SessionController) {
        guard !isNamed(ref) else {
            _ = controller.titleAttempts.answered(gotTitle: true)
            return
        }
        controller.titleTask = Task { [weak self] in
            guard let answer = await self?.titleAnswer(for: ref, from: controller), !Task.isCancelled else { return }
            self?.noteTitle(answer, of: ref, from: controller)
        }
    }

    private func titleAnswer(for ref: SessionRef, from controller: SessionController) async -> TitleAnswer {
        // The sidebar needs this listing too, so dropping the title doesn't cancel it.
        let listing = Task { await refresh(projects: [ref.projectID], engines: [ref.engine]) }
        guard let listed = await listing.value[ref.engine], !Task.isCancelled else { return .failed }
        let agentID = agentSessionID(of: ref)
        guard !isNamed(ref), !listed.contains(where: { $0.id == agentID && ownTitle($0, of: ref.sessionID) != nil })
        else { return .alreadyNamed }
        controller.titleAttempts.hasReachedAgent = true
        guard let text = titleText(of: ref, in: controller) else { return .failed }
        return forkTitle(await controller.makeTitle(for: text), of: ref.sessionID, for: text)
            .map(TitleAnswer.title) ?? .failed
    }

    private func noteTitle(_ answer: TitleAnswer, of ref: SessionRef, from controller: SessionController) {
        guard hosts(controller, as: ref), !isDeleting(ref) else {
            controller.titleAttempts = TitleAttempts()
            return
        }
        switch answer {
        case .title(let title):
            generatedTitles[ref.sessionID] = title
            _ = controller.titleAttempts.answered(gotTitle: true)
            save()
            rebuildSessions()
        case .alreadyNamed:
            _ = controller.titleAttempts.answered(gotTitle: true)
        case .failed:
            if controller.titleAttempts.answered(gotTitle: false) {
                askForTitle(of: ref, from: controller)
            } else if controller.titleAttempts.hasGivenUp {
                guard controller.titleAttempts.hasReachedAgent else {
                    controller.titleAttempts = TitleAttempts()
                    return
                }
                titlesGivenUp.insert(ref.sessionID)
                save()
            }
        }
    }
}
