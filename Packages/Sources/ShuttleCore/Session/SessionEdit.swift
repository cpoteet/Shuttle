import Foundation

public enum EditResult: Sendable, Equatable {
    case sent
    /// Nothing went back yet: files changed since the agent's last edit, or Shuttle can't tell.
    case mustConfirm(UndoPlan)
    case failed(String)
}

// See docs/notes/implementation-notes.md#forking-and-going-back
extension SessionController {
    public func canEdit(_ messageID: UUID) -> Bool {
        canEditMessages && model.turn(openedBy: messageID) != nil
    }

    public var canEditMessages: Bool { canSend && canGoBack }

    /// How many messages of the user's an edit of this one takes away with it.
    public func messageCount(after messageID: UUID) -> Int {
        model.items.drop { $0.id != messageID.uuidString }.dropFirst()
            .count { if case .user = $0 { true } else { false } }
    }

    /// The background tasks an edit sent now leaves running, and whether it stops subagents.
    public var tasksGoingOn: (count: Int, stopsSubagents: Bool) {
        let running = model.runningTasks.filter(\.isBackground)
        let left = Self.goingOn(running, stopsSubagents: model.isTurnRunning && stopsSubagents)
        return (left.count, left.count < running.count)
    }

    static func goingOn(_ tasks: [TaskItem], stopsSubagents: Bool) -> [TaskItem] {
        stopsSubagents ? tasks.filter { $0.kind != .subagent } : tasks
    }

    /// What the agent's own edits changed since the message and Undo hasn't restored yet.
    public func filesToUndo(from messageID: UUID) -> [String] {
        guard canUndoFiles, let first = turnIndex(of: messageID) else { return [] }
        return Self.unique(model.turns[first...].filter { !$0.isUndone }
            .flatMap { model.changedFiles(of: $0).map(\.path) })
    }

    /// Stops a running reply, restores files when asked to, goes back to before the message and sends the new one.
    public func resend(_ messageID: UUID, text: String, attachments: [Attachment] = [], undoing: Bool = false,
                       confirmed: UndoPlan? = nil) async -> EditResult {
        guard canEdit(messageID) else { return .failed("This message can't be edited now.") }
        guard !hasUnsentMessages else {
            return .failed("Another message is still waiting to be sent. Send again to deliver it, then edit.")
        }
        await startOrWaitForOpen()
        var result = EditResult.failed(noSessionText)
        await chain { [self] in
            guard liveSession != nil else { return }
            rewindsInFlight += 1
            defer { rewindsInFlight -= 1 }
            result = await goBack(before: messageID, undoing: undoing, confirmed: confirmed)
            guard case .sent = result else { return }
            await sendEdited(messageID, text: text, attachments: attachments)
        }.value
        return result
    }

    private func turnIndex(of messageID: UUID) -> Int? {
        model.turns.firstIndex { $0.userMessageID == messageID && $0.origin == .user }
    }

    /// `.sent` when the conversation now ends before the message, which the thread still shows.
    private func goBack(before messageID: UUID, undoing: Bool, confirmed: UndoPlan?) async -> EditResult {
        guard await stopReply() else { return .failed("The reply could not be stopped.") }
        if undoing, let refusal = await undoFiles(from: messageID, confirmed: confirmed) { return refusal }
        guard let session = liveSession else { return .failed(noSessionText) }
        let back: WentBack
        do {
            back = try await session.goBack(before: messageID, past: messages(after: messageID))
        } catch {
            return .failed(Self.describe(error))
        }
        flushHeldEvents()
        if back.reached == messageID { return .sent }
        if let reached = back.reached { forget(model.remove(from: reached, keeping: waitingIDs)) }
        return .failed(back.problem ?? "\(agentName) did not go back to this message.")
    }

    /// nil once the files are as they were before the message.
    private func undoFiles(from messageID: UUID, confirmed: UndoPlan?) async -> EditResult? {
        guard !filesToUndo(from: messageID).isEmpty, let first = turnIndex(of: messageID) else { return nil }
        let anchor = model.turns[first]
        let plan = await planUndo(turnID: anchor.id, anchor: anchor, messageID: messageID,
                                  covering: first...(model.turns.count - 1), turnCount: model.turns.count)
        if let error = plan.error { return .failed(error) }
        if plan.mustAsk, confirmed?.stillHolds(against: plan) != true { return .mustConfirm(plan) }
        guard model.turns.count == plan.turnCount, !model.isTurnRunning else {
            return .failed("\(agentName) started another reply meanwhile. Send again.")
        }
        let earlier = model.lastError
        guard await restoreFiles(plan, before: messageID) == .restored else {
            defer { model.lastError = earlier }
            return .failed(model.lastError ?? "The files could not be restored.")
        }
        return nil
    }

    /// The message is sent from here, before any that waits for this edit to finish.
    private func sendEdited(_ messageID: UUID, text: String, attachments: [Attachment]) async {
        let input = UserInput(text: text, attachments: attachments)
        let message = UserMessage(id: input.id, text: text, attachments: attachments, isCommand: isCommand(text),
                                  sentAt: now())
        forget(model.remove(from: messageID, keeping: waitingIDs, replacedBy: message))
        await deliverEdited(input)
    }

    /// Newest first; those still waiting for this edit were never sent.
    private func messages(after messageID: UUID) -> [UUID] {
        let waiting = waitingIDs
        return model.items.drop { $0.id != messageID.uuidString }.dropFirst().reversed().compactMap { item in
            switch item {
            case .user(let message): waiting.contains(message.id) ? nil : message.id
            case .session(let line): line.isIncoming ? UUID(uuidString: line.id) : nil
            default: nil
            }
        }
    }

    /// Also stops the replies to messages that were waiting behind it.
    private func stopReply() async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(20)
        var stopped: (turnID: String?, at: ContinuousClock.Instant)?
        while isAnswering {
            guard clock.now < deadline, let session = liveSession else { return false }
            if model.isTurnRunning,
               stopped.map({ $0.turnID != model.openTurnID || clock.now - $0.at > .seconds(3) }) ?? true {
                stopped = (model.openTurnID, clock.now)
                do { try await session.perform(.interrupt) } catch { return false }
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
        flushHeldEvents()
        return liveSession != nil
    }
}
