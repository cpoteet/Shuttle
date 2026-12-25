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
    private func value<Value>(_ what: String, _ read: () -> Value?) async throws -> Value {
        let deadline = ContinuousClock.now + .seconds(90)
        while ContinuousClock.now < deadline {
            if let value = read() { return value }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw NotSeen(description: "\(what) didn't come in 90 s")
    }

    /// What Shuttle sends for another session is a message to the CLI too, so its edits can be undone.
    @Test(.enabled(if: LiveClaudeTests.enabled), .timeLimit(.minutes(3)))
    func editsAfterABriefCanBeUndone() async throws {
        try await withWorkspace("undo") { workspace, project in
            let session = try await session(in: workspace, project)
            await session.controller.setPermissionMode("acceptEdits")
            #expect(await session.controller.deliver(brief: "Create the file note.txt here with the Write tool, holding the "
                + "word plum. Then reply with the single word done.", from: "none", titled: "Parent"))
            try await value("the edit") { settled(session.controller) ? true : nil }
            let turn = try #require(session.controller.model.turns.last)
            #expect(session.controller.undoAvailability(turnID: turn.id) == .available)
            let plan = await session.controller.planUndo(turnID: turn.id)
            #expect(plan.error == nil && plan.files.count == 1, "\(plan)")
            print("LIVE family: a brief is an undo point")
        }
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
        let engine = ClaudeEngine(executableOverride: LiveClaudeTests.executable,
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
