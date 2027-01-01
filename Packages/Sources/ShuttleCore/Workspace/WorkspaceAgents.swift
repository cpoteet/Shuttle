import Foundation

// See docs/notes/implementation-notes.md#agent-states-and-setup
extension Workspace {
    public enum SetupStage: Equatable, Sendable {
        /// The launch still waits for the agents' first answers.
        case checking
        /// No agent is shown.
        case needed
        case done
    }

    static let launchWait: Duration = .seconds(1)
    static let secondLookWait: Duration = .seconds(60)
    static let setupCheckInterval: Duration = .seconds(3)

    public var setupStage: SetupStage {
        if isAwaitingAgents { return .checking }
        return engineOrder.isEmpty || engineOrder.contains(where: isShown) ? .done : .needed
    }

    /// In registration order.
    public var shownEngines: [EngineDescriptor] { engineDescriptors.filter { isShown($0.id) } }

    /// A message stays in the box, and a Send brings the checklist.
    /// Not in a session with messages: one whose process still runs goes on, and the checklist has no place there.
    public func waitsForSetup(_ ref: SessionRef) -> Bool { setupStage == .needed && !hasSavedHistory(ref) }

    /// Whose models a session of `engine` offers.
    public func menuEngines(for engine: EngineID) -> [EngineDescriptor] {
        engineDescriptors.filter { $0.id == engine || isShown($0.id) }
    }

    /// True for an engine with no answer yet.
    public func isShown(_ engine: EngineID) -> Bool {
        isAwaitingAgents || agentStates[engine]?.isShown ?? true
    }

    // MARK: - The launch

    /// The first check of every agent. Nothing waits for it when one worked at the last launch.
    public func beginLaunch() {
        guard !hasLaunched else { return }
        hasLaunched = true
        isCheckingLaunch = true
        let checks = Task { await checkAgents() }
        Task {
            await checks.value
            isCheckingLaunch = false
            endLaunchWait()
        }
        if !engineOrder.isEmpty, !agentStates.values.contains(where: \.isShown) { awaitAgents() }
    }

    private func awaitAgents() {
        isAwaitingAgents = true
        Task { [sleep] in
            try? await sleep(Self.launchWait)
            endLaunchWait()
        }
    }

    private func hasAnswered(_ id: EngineID) -> Bool { stateChecks[id]?.shown ?? 0 > 0 }

    func launchWaitEnded() async {
        guard isAwaitingAgents else { return }
        await withCheckedContinuation { launchWaiters.append($0) }
    }

    private func endLaunchWait() {
        guard isAwaitingAgents else { return }
        for id in engineOrder where !hasAnswered(id) { agentStates[id] = .unknown }
        isAwaitingAgents = false
        // The page was empty until now, so even a saved draft has no box that the checklist would take away.
        beginSetup()
        save()
        settleBlankSessions()
        let waiters = launchWaiters
        launchWaiters = []
        for waiter in waiters { waiter.resume() }
    }

    // MARK: - Checking

    /// Returns once each of them has answered.
    public func checkAgents(_ engines: [EngineID]? = nil) async {
        let checks = (engines ?? engineOrder).compactMap { beginCheck(of: $0) }
        for check in checks { await check.value }
    }

    /// While the checklist is on screen, until the caller is cancelled.
    public func watchAgents() async {
        while !Task.isCancelled {
            do { try await sleep(Self.setupCheckInterval) } catch { return }
            guard !Task.isCancelled else { return }
            if isInFront { await checkAgents(engineOrder.filter { agentStates[$0] != .ready }) }
        }
    }

    /// Those that can change without Shuttle hearing of it. The launch asks each one itself.
    func checkUnreadyAgents() async {
        guard hasLaunched, !isCheckingLaunch else { return }
        await checkAgents(engineOrder.filter { agentStates[$0].map { $0 != .ready } ?? false })
    }

    private func beginCheck(of id: EngineID, isSecondLook: Bool = false) -> Task<Void, Never>? {
        guard let engine = engines[id] else { return nil }
        let number = (stateChecks[id]?.started ?? 0) + 1
        stateChecks[id, default: (0, 0)].started = number
        return Task { [weak self] in
            let answer = await engine.state()
            let hasCopyElsewhere = answer == .notInstalled ? await engine.hasCopyElsewhere() : false
            guard let self, !isTerminating, number > stateChecks[id]?.shown ?? 0 else { return }
            let isFirst = !hasAnswered(id)
            stateChecks[id]?.shown = number
            note(answer, of: id, isFirst: isFirst, isSecondLook: isSecondLook, hasCopyElsewhere: hasCopyElsewhere)
        }
    }

    private func note(_ answer: AgentState, of id: EngineID, isFirst: Bool, isSecondLook: Bool, hasCopyElsewhere: Bool) {
        if answer == .notInstalled, !isSecondLook, agentStates[id]?.isShown == true { return lookAgain(for: id) }
        secondLooks.removeValue(forKey: id)?.cancel()
        // A launch that went on without an answer also says unknown, which is no state of the agent's.
        let startsToWork = answer == .ready && agentStates[id] == .unknown && !isFirst
        if answer == .ready || answer == .notInstalled { agentsUsedAnyway.remove(id) }
        if hasCopyElsewhere { copiesElsewhere.insert(id) } else if copiesElsewhere.contains(id) { copiesElsewhere.remove(id) }
        show(agentsUsedAnyway.contains(id) ? .unknown : answer, of: id, startsToWork: startsToWork)
    }

    /// Homebrew removes the old copy for a moment while it upgrades.
    private func lookAgain(for id: EngineID) {
        guard secondLooks[id] == nil else { return }
        secondLooks[id] = Task { [weak self, sleep] in
            do { try await sleep(Self.secondLookWait) } catch { return }
            guard let self, !Task.isCancelled else { return }
            secondLooks[id] = nil
            await beginCheck(of: id, isSecondLook: true)?.value
        }
    }

    /// `startsToWork`: it was shown before, but not because it said it was ready.
    private func show(_ state: AgentState, of id: EngineID, startsToWork: Bool = false) {
        let wasHidden = agentStates[id].map { !$0.isShown } ?? false
        let isInstalledNow = agentStates[id] == .notInstalled && state != .notInstalled
        if agentStates[id] != state { agentStates[id] = state }
        if state != .signedOut, agentSignIns[id] == .failed { agentSignIns[id] = nil }
        if isInstalledNow { Task { await refresh(engine: id) } }
        if isAwaitingAgents {
            if wasHidden, state.isShown { forgetToolServerAge(of: id) }
            return
        }
        // What is saved of the others is as old as what just turned out wrong.
        if isCheckingLaunch, setupStage == .needed, !engineOrder.allSatisfy(hasAnswered) { return awaitAgents() }
        save()
        guard wasHidden && state.isShown || startsToWork else { return settleBlankSessions() }
        // Before any new process starts, which would count as an old one.
        noteOutdatedSessions(of: id)
        settleBlankSessions(nowShown: id)
        Task { await readAgain(id) }
    }

    /// As after a CLI update: what the agent told, or what runs for it, is from before it worked.
    private func readAgain(_ id: EngineID) async {
        await finishMoveToInstalledCLI(id)
        await refreshDefaultsInEffect(of: id)
        forgetToolServerAge(of: id)
        await refreshToolServers(of: id, in: nil)
    }

    // MARK: - The checklist

    public func beginSetup() {
        if setupStage == .needed, !isSettingUp { isSettingUp = true }
    }

    public func finishSetup() {
        guard isSettingUp, setupStage == .done else { return }
        isSettingUp = false
        setupsFinished += 1
    }

    /// For a sign-in the check can't see; it counts until the agent says it is ready or is gone.
    public func useAnyway(_ engine: EngineID) {
        guard agentStates[engine] == .signedOut else { return }
        cancelSignIn(toAgent: engine)
        agentsUsedAnyway.insert(engine)
        show(.unknown, of: engine)
    }
}
