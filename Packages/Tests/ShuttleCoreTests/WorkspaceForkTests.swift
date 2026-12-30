import Foundation
import Testing
@testable import ShuttleCore

@MainActor
final class WorkspaceForkTests {
    private let storage = FileManager.default.temporaryDirectory
        .appending(path: "ShuttleWorkspaceForkTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    private let folder = URL(fileURLWithPath: "/tmp/shuttle-fork/a", isDirectory: true)
    private let engine = AgentsFakeEngine(id: .fake, assignsSessionIDs: false, hasSubSessions: true)
    private let ids = (1...3).map { UUID(uuidString: "00000000-0000-0000-0000-00000000000\($0)")! }

    deinit { try? FileManager.default.removeItem(at: storage) }

    private func waitUntil(_ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() && ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(condition())
    }

    private static let usage = TurnUsage(inputTokens: 0, outputTokens: 0, cacheCreationTokens: 0, cacheReadTokens: 0,
                                         durationMs: nil, outcome: .completed)

    private func turn(_ id: UUID, _ text: String) -> [HistoryEntry] {
        [.userMessage(UserMessage(id: id, text: text)), .event(.turnStarted(.user)),
         .event(.userMessage(id: id, delivery: .started)), .event(.assistantText(messageID: "r" + text, text: "Re " + text)),
         .event(.turnFinished(Self.usage))]
    }

    /// A saved session of three messages, named by the agent.
    private func original(in workspace: Workspace, title: String = "Add a parser") async throws -> SessionRef {
        engine.setHistory(turn(ids[0], "one") + turn(ids[1], "two") + turn(ids[2], "three"), of: "s1")
        engine.list("s1", title: title, hasTitle: true, in: folder)
        let project = workspace.addProject(folder)
        await workspace.refresh()
        let ref = try #require(workspace.sessions[project.id]?.first { $0.ref.sessionID == "s1" }?.ref)
        _ = await workspace.controller(for: ref)
        return ref
    }

    private func makeWorkspace() -> Workspace { Workspace(engines: [engine], storage: storage) }

    private func row(_ ref: SessionRef, in workspace: Workspace) -> SidebarSession? {
        workspace.sessions[ref.projectID]?.first { $0.ref == ref }
    }

    private static func texts(_ controller: SessionController) -> [String] {
        controller.model.items.compactMap { if case .user(let message) = $0 { message.text } else { nil } }
    }

    private func reply(to controller: SessionController, _ session: AgentsFakeSession, text: String = "Sure") async {
        guard let id = controller.model.items.compactMap({ item -> UUID? in
            if case .user(let message) = item { message.id } else { nil }
        }).last else { return }
        session.emit(.turnStarted(.user))
        session.emit(.userMessage(id: id, delivery: .started))
        session.emit(.assistantText(messageID: "live", text: text))
        await waitUntil { controller.model.turns.last?.userMessageID == id && controller.model.isTurnRunning }
    }

    // MARK: - What is copied

    @Test(.timeLimit(.minutes(1)))
    func aForkBeforeAMessageHasWhatCameBeforeIt() async throws {
        let workspace = makeWorkspace()
        let ref = try await original(in: workspace)
        let (fork, message) = workspace.fork(ref, before: ids[1])
        #expect(workspace.selection == fork && message?.text == "two")
        let controller = await workspace.controller(for: fork)
        await controller.startOrWaitForOpen()
        let request = try #require(engine.requests.last)
        #expect(request.copiedSessionID == "s1" && request.copyEndsBefore == ids[1])
        #expect(Self.texts(controller) == ["one"])
        #expect(Self.texts(await workspace.controller(for: ref)) == ["one", "two", "three"])
        #expect(workspace.origin(ofFork: fork)?.after == ids[0])
        workspace.terminateAllNow()
    }

    /// The agent has saved nothing of it until then, so its message goes back to a start page after a quit.
    @Test(.timeLimit(.minutes(1)))
    func aForkHasAStartPlaceUntilTheAgentHasItsFirstMessage() async throws {
        let workspace = makeWorkspace()
        let ref = try await original(in: workspace)
        let (fork, _) = workspace.fork(ref, before: ids[1])
        let controller = await workspace.controller(for: fork)
        #expect(workspace.startPlace(ofSession: fork.sessionID)
            == StartPlace(projectID: ref.projectID, engine: ref.engine))
        await controller.send("another way")
        await reply(to: controller, try #require(engine.opened.last))
        #expect(workspace.startPlace(ofSession: fork.sessionID) == nil)
        #expect(workspace.startPlace(ofSession: ref.sessionID) == nil)
        workspace.terminateAllNow()
    }

    @Test(.timeLimit(.minutes(1)))
    func aForkOfTheWholeSessionHasAll() async throws {
        let workspace = makeWorkspace()
        let ref = try await original(in: workspace)
        let (fork, message) = workspace.fork(ref)
        #expect(message == nil)
        #expect(Self.texts(await workspace.controller(for: fork)) == ["one", "two", "three"])
        #expect(workspace.origin(ofFork: fork)?.after == ids[2])
        workspace.terminateAllNow()
    }

    @Test(.timeLimit(.minutes(1)))
    func aForkBeforeTheFirstMessageCopiesNothing() async throws {
        let workspace = makeWorkspace()
        let ref = try await original(in: workspace)
        let (fork, message) = workspace.fork(ref, before: ids[0])
        let controller = await workspace.controller(for: fork)
        await controller.startOrWaitForOpen()
        #expect(message?.text == "one" && !controller.model.hasItems)
        #expect(engine.requests.last?.copiedSessionID == nil)
        #expect(workspace.origin(ofFork: fork)?.ref == ref && workspace.origin(ofFork: fork)?.after == nil)
        workspace.terminateAllNow()
    }

    @Test(.timeLimit(.minutes(1)))
    func aRunningOriginalIsForkedBeforeTheMessageItAnswersAndGoesOn() async throws {
        let workspace = makeWorkspace()
        let ref = try await original(in: workspace)
        let source = await workspace.controller(for: ref)
        await source.send("four")
        let session = try #require(engine.opened.last)
        await reply(to: source, session)
        let (fork, message) = workspace.fork(ref)
        #expect(message?.text == "four")
        #expect(Self.texts(await workspace.controller(for: fork)) == ["one", "two", "three"])
        #expect(source.model.isTurnRunning && session.controls.isEmpty)
        workspace.terminateAllNow()
    }

    @Test(.timeLimit(.minutes(1)))
    func anUnsentForkIsForkedFromItsOriginal() async throws {
        let workspace = makeWorkspace()
        let ref = try await original(in: workspace)
        let first = workspace.fork(ref, before: ids[2]).ref
        _ = await workspace.controller(for: first)
        let second = workspace.fork(first).ref
        let controller = await workspace.controller(for: second)
        await controller.startOrWaitForOpen()
        #expect(engine.requests.last?.copiedSessionID == "s1" && engine.requests.last?.copyEndsBefore == ids[2])
        #expect(Self.texts(controller) == ["one", "two"])
        workspace.terminateAllNow()
    }

    // MARK: - In the sidebar

    @Test(.timeLimit(.minutes(1)))
    func aForkGoesUnderTheOriginalAndOwesItNothing() async throws {
        let workspace = makeWorkspace()
        let ref = try await original(in: workspace)
        let fork = workspace.fork(ref, before: ids[1]).ref
        #expect(row(fork, in: workspace)?.parent == ref)
        #expect(workspace.starter(of: fork) == nil && workspace.children(of: ref).isEmpty)
        #expect(workspace.familyTop(of: fork) == fork)
        #expect(!workspace.owedReports.contains(fork.sessionID))
        workspace.terminateAllNow()
    }

    @Test(.timeLimit(.minutes(1)))
    func aForkHasTheOriginalsNameUntilItsOwnFirstReply() async throws {
        let workspace = makeWorkspace()
        let ref = try await original(in: workspace)
        let fork = workspace.fork(ref, before: ids[1]).ref
        #expect(row(fork, in: workspace)?.title == "Add a parser")
        // The agent gives the copy the original's title too.
        engine.list(fork.sessionID, title: "Add a parser", hasTitle: true, in: folder)
        engine.titles.answer(.success("Use the old parser"))
        let controller = await workspace.controller(for: fork)
        await controller.send("Use the parser we have")
        await reply(to: controller, try #require(engine.opened.last))
        await waitUntil { row(fork, in: workspace)?.title == "Use the old parser" }
        #expect(engine.titles.asked == ["Use the parser we have"])
        #expect(row(ref, in: workspace)?.title == "Add a parser")
        workspace.terminateAllNow()
    }

    @Test(.timeLimit(.minutes(1)))
    func anAgentThatOnlyRepeatsTheOldTitleLeavesTheMessagesFirstLine() async throws {
        let workspace = makeWorkspace()
        let ref = try await original(in: workspace)
        let fork = workspace.fork(ref).ref
        engine.titles.answer(.success("Add a parser"))
        let controller = await workspace.controller(for: fork)
        await controller.send("\n  Try it with a regex\nand nothing else")
        await reply(to: controller, try #require(engine.opened.last))
        await waitUntil { row(fork, in: workspace)?.title == "Try it with a regex" }
        workspace.terminateAllNow()
    }

    // MARK: - Kept

    @Test(.timeLimit(.minutes(1)))
    func theOriginAndTheNameSurviveARelaunch() async throws {
        let workspace = makeWorkspace()
        let ref = try await original(in: workspace)
        let fork = workspace.fork(ref, before: ids[2]).ref
        _ = await workspace.controller(for: fork)
        engine.list(fork.sessionID, title: "Add a parser", hasTitle: true, in: folder)

        let relaunched = makeWorkspace()
        await relaunched.refresh()
        let origin = try #require(relaunched.origin(ofFork: fork))
        #expect(origin.ref == ref && origin.title == "Add a parser" && origin.after == ids[1])
        #expect(row(fork, in: relaunched)?.parent == ref && row(fork, in: relaunched)?.title == "Add a parser")
        workspace.terminateAllNow()
    }

    @Test func aLinkSavedBeforeForksStillLoads() throws {
        let saved = Data(#"{"parentID":"p","isSideChat":false}"#.utf8)
        #expect(try JSONDecoder().decode(SessionLink.self, from: saved) == SessionLink(parentID: "p"))
    }

    @Test(.timeLimit(.minutes(1)))
    func anEditIntoTheCopiedPartMovesTheEndOfIt() async throws {
        let workspace = makeWorkspace()
        let ref = try await original(in: workspace)
        let fork = workspace.fork(ref).ref
        let controller = await workspace.controller(for: fork)
        controller.model.remove(from: ids[1])
        controller.onWentBack?()
        #expect(workspace.origin(ofFork: fork)?.after == ids[0])
        workspace.terminateAllNow()
    }

    @Test(.timeLimit(.minutes(1)))
    func aForkOfADeletedOriginalIsAnOrdinarySession() async throws {
        let workspace = makeWorkspace()
        let ref = try await original(in: workspace)
        let fork = workspace.fork(ref).ref
        try await workspace.delete(ref)
        #expect(workspace.origin(ofFork: fork) == nil && row(fork, in: workspace)?.parent == nil)
        workspace.terminateAllNow()
    }

    @Test(.timeLimit(.minutes(1)))
    func aForkKeepsItsNameWhenTheOriginalIsDeleted() async throws {
        let workspace = makeWorkspace()
        let ref = try await original(in: workspace)
        let fork = workspace.fork(ref).ref
        engine.list(fork.sessionID, title: "Add a parser", hasTitle: true, in: folder)
        engine.titles.answer(.success("Use the old parser"))
        let controller = await workspace.controller(for: fork)
        await controller.send("Use the parser we have")
        await reply(to: controller, try #require(engine.opened.last))
        await waitUntil { row(fork, in: workspace)?.title == "Use the old parser" }

        try await workspace.delete(ref)
        #expect(row(fork, in: workspace)?.title == "Use the old parser")
        let relaunched = makeWorkspace()
        await relaunched.refresh()
        #expect(row(fork, in: relaunched)?.title == "Use the old parser")
        #expect(row(fork, in: relaunched)?.parent == nil)
        workspace.terminateAllNow()
    }

    /// Codex saves a fork as it opens, so it is there at the next launch without a message.
    @Test(.timeLimit(.minutes(1)))
    func aForkSavedAtOpenHasItsPicturesAfterARelaunch() async throws {
        let saving = AgentsFakeEngine(id: .fake, savesCopiesAtOpen: true)
        let picture = storage.appending(path: "work/a.png")
        try FileManager.default.createDirectory(at: picture.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("one".utf8).write(to: picture)
        let history = turn(ids[0], "one") + [.event(.assistantText(messageID: "p", text: "![a](\(picture.path))"))]
        saving.setHistory(history, of: "s1")
        saving.list("s1", title: "Add a parser", hasTitle: true, in: folder)
        let workspace = Workspace(engines: [saving], storage: storage)
        let project = workspace.addProject(folder)
        await workspace.refresh()
        let ref = SessionRef(engine: .fake, sessionID: "s1", projectID: project.id)
        _ = await workspace.controller(for: ref)
        await workspace.activityWritten()
        try FileManager.default.removeItem(at: picture)

        saving.assignIDs(["fork"])
        let fork = workspace.fork(ref).ref
        let controller = await workspace.controller(for: fork)
        await waitUntil { saving.opened.last != nil }
        saving.opened.last?.emit(.sessionStarted(id: "fork", model: nil))
        await waitUntil { controller.model.sessionID == "fork" }
        workspace.terminateAllNow()

        saving.setHistory(history, of: "fork")
        saving.list("fork", title: "Add a parser", hasTitle: true, in: folder)
        let relaunched = Workspace(engines: [saving], storage: storage)
        await relaunched.refresh()
        let reopened = await relaunched.controller(for: fork)
        #expect(reopened.pictures.find(picture.path) != nil)
        relaunched.terminateAllNow()
    }

    // MARK: - After the fork was made

    @Test(.timeLimit(.minutes(1)))
    func anUnsentForkOpenedAgainLeavesOutWhatTheOriginalSaidSince() async throws {
        let workspace = makeWorkspace()
        let ref = try await original(in: workspace)
        let fork = workspace.fork(ref).ref
        let controller = await workspace.controller(for: fork)
        await controller.startOrWaitForOpen()
        let later = UUID()
        engine.setHistory(turn(ids[0], "one") + turn(ids[1], "two") + turn(ids[2], "three") + turn(later, "four"),
                          of: "s1")
        #expect(await controller.suspend())
        await controller.startOrWaitForOpen()
        #expect(engine.requests.last?.copiedSessionID == "s1" && engine.requests.last?.copyEndsBefore == later)
        #expect(Self.texts(controller) == ["one", "two", "three"])
        workspace.terminateAllNow()
    }

    @Test(.timeLimit(.minutes(1)))
    func aMessageThatHasNotBegunItsReplyIsLeftOutToo() async throws {
        let workspace = makeWorkspace()
        let ref = try await original(in: workspace)
        let source = await workspace.controller(for: ref)
        await source.send("four")
        try #require(engine.opened.last).emit(.turnStarted(.user))
        await waitUntil { source.model.isTurnRunning }
        #expect(source.model.messageBeingAnswered == nil)
        let (fork, message) = workspace.fork(ref)
        #expect(message?.text == "four")
        #expect(Self.texts(await workspace.controller(for: fork)) == ["one", "two", "three"])
        workspace.terminateAllNow()
    }

    /// The agent may have saved nothing of it yet.
    @Test(.timeLimit(.minutes(1)))
    func aNewSessionsFirstMessageIsForkedWithoutItsHistory() async throws {
        let workspace = makeWorkspace()
        let ref = workspace.newSession(in: workspace.addProject(folder).id, engine: .fake)
        let source = await workspace.controller(for: ref)
        await source.send("first")
        let asked = engine.historyRequests.count
        let (fork, message) = workspace.fork(ref)
        let controller = await workspace.controller(for: fork)
        await controller.startOrWaitForOpen()
        #expect(message?.text == "first" && controller.model.lastError == nil)
        #expect(engine.requests.last?.copiedSessionID == nil && engine.historyRequests.count == asked)
        workspace.terminateAllNow()
    }

    @Test(.timeLimit(.minutes(1)))
    func aForkThatCopiedNothingStaysOneAfterAnEdit() async throws {
        let workspace = makeWorkspace()
        let ref = try await original(in: workspace)
        let fork = workspace.fork(ref, before: ids[0]).ref
        let controller = await workspace.controller(for: fork)
        await controller.send("own")
        await reply(to: controller, try #require(engine.opened.last))
        controller.onWentBack?()
        #expect(workspace.origin(ofFork: fork)?.after == nil)
        workspace.terminateAllNow()
    }

    @Test(.timeLimit(.minutes(1)))
    func aForkOfAForkHasTheFirstOnesOwnMessages() async throws {
        let workspace = makeWorkspace()
        let ref = try await original(in: workspace)
        let first = workspace.fork(ref).ref
        let controller = await workspace.controller(for: first)
        await controller.send("own")
        let session = try #require(engine.opened.last)
        await reply(to: controller, session)
        session.emit(.turnFinished(Self.usage))
        await waitUntil { !controller.model.isTurnRunning }
        let own = try #require(controller.model.turns.last?.userMessageID)
        engine.setHistory(turn(ids[0], "one") + turn(ids[1], "two") + turn(ids[2], "three") + turn(own, "own"),
                          of: first.sessionID)
        let second = workspace.fork(first).ref
        #expect(Self.texts(await workspace.controller(for: second)) == ["one", "two", "three", "own"])
        workspace.terminateAllNow()
    }
}
