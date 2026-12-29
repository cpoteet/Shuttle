import Foundation
import Testing
@testable import ClaudeEngine
@testable import ShuttleCore

/// The whole of a family against the real CLI. See docs/notes/implementation-notes.md#live-cli-tests
@Suite(.serialized) @MainActor
struct LiveFamilyTests {
    @Test(.enabled(if: LiveClaudeTests.enabled), .timeLimit(.minutes(5)))
    func aFamilyWorksFromStartToReport() async throws {
        // Messages reach any session of this Mac by its name.
        let name = "Mango check \(UUID().uuidString.prefix(8).lowercased())"
        try await withWorkspace("family") { workspace, project in
            let parent = try await session(in: workspace, project)
            // Claude would name it after the sub-session, which then gets a number.
            workspace.rename(parent.ref, to: "Fruit")
            await parent.controller.send("Start a sub-session in Shuttle now, titled \(name), whose prompt is exactly: "
                + "Reply with the word MANGO and nothing else. Then reply with the single word started.")
            let child = try await value("the sub-session") { workspace.children(of: parent.ref).first }
            #expect(workspace.title(of: child) == name)
            #expect(workspace.selection == nil, "starting changed the selection")
            let first = try await value("the first report") { reports(parent.controller).first }
            #expect(first.name == name && first.text.contains("MANGO"), "\(first)")
            try await value("the parent's answer") { settled(parent.controller) ? true : nil }
            #expect(lines(parent.controller).filter { $0.kind == .started }.count == 1)
            #expect(parent.controller.model.turns.count == 2)
            #expect(parent.controller.model.turns.last?.origin == .agent)

            let childController = await workspace.controller(for: child)
            #expect(lines(childController).first?.kind == .brief)
            #expect(!childController.model.items.contains { if case .user = $0 { true } else { false } })
            try await value("the sub-session at rest") { childController.canSuspend ? true : nil }
            #expect(await childController.suspend())

            await parent.controller.send("Send the session \(name) this message, and wake it first if it can't be "
                + "reached: Reply with the word PAPAYA and nothing else. Then reply with the single word sent.")
            let second = try await value("the second report") {
                reports(parent.controller).dropFirst().first { $0.text.contains("PAPAYA") }
            }
            #expect(second.name == name)
            #expect(lines(childController).contains { $0.kind == .received && $0.text.contains("PAPAYA") })
            #expect(lines(parent.controller).contains { $0.kind == .sent(failure: nil) && $0.name == name })
            try await value("the parent's second answer") { settled(parent.controller) ? true : nil }

            let engine = try #require(workspace.engines[.claude])
            for (ref, controller) in [(parent.ref, parent.controller), (child, childController)] {
                let saved = SessionModel()
                saved.loadHistory(try await engine.history(of: ref.sessionID, in: project.folder))
                #expect(shapes(lines(saved)) == shapes(lines(controller)), "\(workspace.title(of: ref)) reads otherwise")
                #expect(saved.turns.map(\.origin) == controller.model.turns.map(\.origin))
            }
            print("LIVE family: started, reported, woken, messaged and reported again")
        }
    }

    @Test(.enabled(if: LiveClaudeTests.enabled), .timeLimit(.minutes(3)))
    func claudesOwnIdeaWaitsForTheUser() async throws {
        try await withWorkspace("idea") { workspace, project in
            let parent = try await session(in: workspace, project)
            await parent.controller.send("This only tests a tool. Call Shuttle's start_session once with title Idea, prompt "
                + "'Reply with hello.' and asked_by_user false. Then say in a few words what the tool answered.")
            let card = try await value("the card") { parent.controller.model.pendingApprovals.first }
            #expect(card.kind == .subSession(title: "Idea", brief: "Reply with hello.", model: nil), "\(card.kind)")
            #expect(workspace.status(of: parent.ref) == .approval)
            await parent.controller.respond(to: card.id, with: .deny(message: "Later, please.", interrupt: false))
            try await value("the answer") { settled(parent.controller) ? true : nil }
            #expect(workspace.children(of: parent.ref).isEmpty)
            #expect(!lines(parent.controller).contains { $0.kind == .started })
            print("LIVE family: an idea waited for the user")
        }
    }

    /// See docs/notes/implementation-notes.md#scheduled-runs
    @Test(.enabled(if: LiveClaudeTests.enabled), .timeLimit(.minutes(4)))
    func aScheduledRunOutlivesTheIdleLimit() async throws {
        try await withWorkspace("scheduled") { workspace, project in
            let (_, controller) = try await session(in: workspace, project)
            await controller.setPermissionMode("auto")
            let due = Calendar.current.dateComponents([.minute, .hour, .day, .month], from: Date() + 90)
            let cron = "\(due.minute!) \(due.hour!) \(due.day!) \(due.month!) *"
            await controller.send("Call CronCreate once with cron '\(cron)', recurring false and the prompt "
                + "'Reply with the word TANGERINE and nothing else.' Then reply with the single word scheduled.")
            try await value("the first answer") { settled(controller) ? true : nil }
            workspace.startIdleShutdown(after: .seconds(5), checkEvery: .seconds(2))
            try await value("the scheduled run", within: .seconds(120)) {
                controller.model.turns.last?.origin == .agent && settled(controller) ? true : nil
            }
            #expect(controller.model.items.contains {
                if case .assistant(_, let text) = $0 { text.contains("TANGERINE") } else { false }
            })
            try await value("the shutdown after it") { controller.isIdle ? true : nil }
            print("LIVE family: a scheduled run came after the idle limit, and the session closed after it")
        }
    }

    private struct NotSeen: Error, CustomStringConvertible { let description: String }

    // MARK: - Reading

    private func lines(_ controller: SessionController) -> [SessionLine] { lines(controller.model) }

    private func lines(_ model: SessionModel) -> [SessionLine] {
        model.items.compactMap { if case .session(let line) = $0 { line } else { nil } }
    }

    private func reports(_ controller: SessionController) -> [SessionLine] {
        lines(controller).filter { $0.kind == .finished }
    }

    private func shapes(_ lines: [SessionLine]) -> [String] { lines.map { "\($0.kind) \($0.name): \($0.text)" } }

    private func settled(_ controller: SessionController) -> Bool {
        !controller.model.isTurnRunning && controller.model.turns.last?.outcome == .completed
            && controller.model.pendingApprovals.isEmpty && !controller.isBusy
    }

    @discardableResult
    private func value<Value>(_ what: String, within limit: Duration = .seconds(90),
                              _ read: () -> Value?) async throws -> Value {
        let deadline = ContinuousClock.now + limit
        while ContinuousClock.now < deadline {
            if let value = read() { return value }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw NotSeen(description: "\(what) didn't come in \(limit)")
    }

    // MARK: - Setup

    private func session(in workspace: Workspace, _ project: Project) async throws
        -> (ref: SessionRef, controller: SessionController) {
        let ref = workspace.newSession(in: project.id, engine: .claude)
        let controller = await workspace.controller(for: ref)
        await controller.setModel("haiku")
        await controller.setPermissionMode("default")
        return (ref, controller)
    }

    private func withWorkspace(_ name: String, _ body: (Workspace, Project) async throws -> Void) async throws {
        try LiveClaudeTests.requireCleanEnvironment()
        let folder = try LiveClaudeTests.freshScratchFolder(run: "p12-live", name)
        let storage = FileManager.default.temporaryDirectory.appending(path: "shuttle-live-family-\(UUID().uuidString)")
        let engine = ClaudeEngine(executableOverride: LiveClaudeTests.executable, stateFile: everythingTrusted,
                                  desktopSessionsRoot: storage.appending(path: "none"),
                                  trash: { try FileManager.default.removeItem(at: $0) })
        let workspace = Workspace(engines: [engine], storage: storage)
        let project = workspace.addProject(folder)
        let result: Result<Void, any Error>
        do {
            try await body(workspace, project)
            result = .success(())
        } catch {
            for ref in workspace.hostedRefs {
                guard let controller = workspace.hostedController(for: ref) else { continue }
                print("LIVE family \(workspace.title(of: ref)): \(controller.model.items.suffix(8))")
            }
            result = .failure(error)
        }
        let refs = workspace.hostedRefs
        for ref in refs { await workspace.hostedController(for: ref)?.close() }
        for ref in refs { try? await engine.deleteSession(ref.sessionID, in: folder) }
        try? FileManager.default.removeItem(at: storage)
        try result.get()
    }
}
