import Foundation

/// A sign-in to an agent that hasn't worked yet.
public enum AgentSignInState: Equatable, Sendable {
    case waiting
    case failed
}

// See docs/notes/implementation-notes.md#agent-states-and-setup
/// One run of a sign-in command. What it prints holds the sign-in address, so it goes nowhere.
final class AgentSignInRun: Sendable {
    private let tree: ProcessTree
    private let ending: AsyncStream<Void>
    private let end: AsyncStream<Void>.Continuation

    init(_ command: CLICommand) throws {
        let (ending, end) = AsyncStream.makeStream(of: Void.self)
        let process = Process()
        process.executableURL = command.executable
        process.arguments = command.arguments
        process.environment = command.environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { _ in end.finish() }
        try process.run()
        tree = ProcessTree(process)
        self.ending = ending
        self.end = end
    }

    /// Returns when the command ended, at `limit`, or once the caller is cancelled. Only one caller may wait.
    func wait(limit: Duration) async {
        let timer = Task { [end] in
            try? await Task.sleep(for: limit)
            if !Task.isCancelled { end.finish() }
        }
        for await _ in ending {}
        timer.cancel()
    }

    /// Ends the command and what it started; returns once they are gone.
    func stop() async {
        tree.signal(SIGTERM)
        if await isGone(within: .seconds(2)) { return }
        tree.signal(SIGKILL)
        _ = await isGone(within: .seconds(1))
    }

    /// For quitting the app.
    func terminateNow() { tree.signal(SIGTERM) }

    private func isGone(within limit: Duration) async -> Bool {
        let deadline = ContinuousClock.now + limit
        while !tree.isGone {
            guard ContinuousClock.now < deadline else { return false }
            // Detached, since a cancelled task doesn't sleep.
            await Task.detached { try? await Task.sleep(for: .milliseconds(20)) }.value
        }
        return true
    }
}

extension Workspace {
    private static let signInGrace: Duration = .seconds(5)

    /// Runs the agent's own command, which opens the browser.
    public func signIn(toAgent engine: EngineID) {
        guard agentSignIns[engine] != .waiting, !isTerminating, let agent = engines[engine] else { return }
        agentSignIns[engine] = .waiting
        let earlier = agentSignInStops[engine]
        agentSignInTasks[engine] = Task { [weak self] in
            await earlier?.value
            let command = await agent.signInCommand()
            guard !Task.isCancelled else { return }
            await self?.runSignIn(command, toAgent: engine)
        }
    }

    public func cancelSignIn(toAgent engine: EngineID) {
        guard agentSignIns[engine] == .waiting else { return }
        agentSignIns[engine] = nil
        agentSignInTasks.removeValue(forKey: engine)?.cancel()
        if let run = agentSignInRuns[engine] { stop(run, of: engine) }
    }

    private func runSignIn(_ command: CLICommand?, toAgent engine: EngineID) async {
        guard let command, !isTerminating, let run = try? AgentSignInRun(command) else {
            return signInEnded(toAgent: engine)
        }
        agentSignInRuns[engine] = run
        let watch = Task { await watchSignIn(toAgent: engine) }
        await run.wait(limit: agentSignInLimit)
        watch.cancel()
        // Canceled, or done before the command was.
        guard agentSignInRuns[engine] === run, agentSignInStops[engine] == nil else { return }
        await stop(run, of: engine).value
        guard !Task.isCancelled else { return }
        await checkAgents([engine])
        if !Task.isCancelled { signInEnded(toAgent: engine) }
    }

    /// Whether Shuttle is in front doesn't matter: the browser is, meanwhile.
    private func watchSignIn(toAgent engine: EngineID) async {
        while !Task.isCancelled {
            do { try await sleep(Self.setupCheckInterval) } catch { return }
            guard !Task.isCancelled else { return }
            await checkAgents([engine])
            guard agentStates[engine] == .ready, !Task.isCancelled else { continue }
            signInEnded(toAgent: engine)
            try? await sleep(Self.signInGrace)
            if !Task.isCancelled, let run = agentSignInRuns[engine] { stop(run, of: engine) }
            return
        }
    }

    private func signInEnded(toAgent engine: EngineID) {
        agentSignIns[engine] = agentStates[engine]?.isShown == true ? nil : .failed
    }

    @discardableResult
    private func stop(_ run: AgentSignInRun, of engine: EngineID) -> Task<Void, Never> {
        let stopping = Task {
            await run.stop()
            if agentSignInRuns[engine] === run { agentSignInRuns[engine] = nil }
            agentSignInStops[engine] = nil
        }
        agentSignInStops[engine] = stopping
        return stopping
    }
}
