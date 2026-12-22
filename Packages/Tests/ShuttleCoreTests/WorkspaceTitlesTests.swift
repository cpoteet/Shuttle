import Foundation
import Testing
@testable import ShuttleCore

@MainActor
final class WorkspaceTitlesTests {
    private let storage = FileManager.default.temporaryDirectory
        .appending(path: "ShuttleWorkspaceTitlesTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    private let folder = URL(fileURLWithPath: "/tmp/shuttle-titles/a", isDirectory: true)
    /// Assigns its own ids, so a lookup by the wrong one shows.
    private let engine = AgentsFakeEngine(id: .fake, assignedIDs: ["agent-1", "agent-2", "agent-3"])

    deinit {
        try? FileManager.default.removeItem(at: storage)
    }

    private struct Open {
        let ref: SessionRef
        let controller: SessionController
        let live: AgentsFakeSession
    }

    private func makeWorkspace() -> Workspace { Workspace(engines: [engine], storage: storage) }

    private var saved: WorkspaceState { WorkspaceStore(storage: storage).load() }

    private func waitUntil(_ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(2)
        while !condition() && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    /// A new session that was sent `text`; its reply has not begun.
    private func newSession(_ text: String = "Fix the login page", attachments: [ShuttleCore.Attachment] = [],
                            in workspace: Workspace) async throws -> Open {
        let ref = workspace.newSession(in: workspace.addProject(folder).id, engine: .fake)
        let controller = await workspace.controller(for: ref)
        await controller.send(text, attachments: attachments)
        await waitUntil { engine.opened.last?.sent == [text] && workspace.agentSessionID(of: ref) != ref.sessionID }
        return Open(ref: ref, controller: controller, live: try #require(engine.opened.last))
    }

    /// A saved session, opened from history and sent `next`; its reply has not begun.
    private func savedSession(_ id: String = "old", history: [String] = ["Old question"], next: String = "next",
                              in workspace: Workspace) async throws -> Open {
        engine.assignIDs([])
        engine.setHistory(history.map { .userMessage(UserMessage(text: $0)) }, of: id)
        let ref = SessionRef(engine: .fake, sessionID: id, projectID: workspace.addProject(folder).id)
        await workspace.refresh()
        workspace.selection = ref
        let controller = await workspace.controller(for: ref)
        await controller.send(next)
        await waitUntil { engine.opened.last?.sent == [next] }
        return Open(ref: ref, controller: controller, live: try #require(engine.opened.last))
    }

    /// Returns once the thread shows the reply's first tool call.
    private func startReply(_ open: Open) async {
        let call = ToolCall(id: UUID().uuidString, name: "Read", kind: .other, summary: "a.txt", filePath: nil)
        await startReply(open, with: .toolCall(call))
    }

    private func startReply(_ open: Open, with event: EngineEvent) async {
        let count = open.controller.model.items.count
        open.live.emit(.turnStarted(.user))
        open.live.emit(event)
        await waitUntil { open.controller.model.items.count == count + 1 }
        #expect(open.controller.model.items.count == count + 1)
    }

    private func endReply(_ open: Open) async {
        open.live.emit(.turnFinished(TurnUsage(inputTokens: 0, outputTokens: 0, cacheCreationTokens: 0,
                                               cacheReadTokens: 0, durationMs: nil, outcome: .completed)))
        await waitUntil { !open.controller.model.isTurnRunning }
        #expect(!open.controller.model.isTurnRunning)
    }

    /// Returns once no title is being asked for, a second try included.
    private func titlesSettled(_ open: Open) async {
        while let task = open.controller.titleTask {
            await task.value
            if open.controller.titleTask == task { return }
        }
    }

    private func title(of open: Open, in workspace: Workspace) -> String? {
        workspace.sessions[open.ref.projectID]?.first { $0.ref == open.ref }?.title
    }

    // MARK: - When a title is asked for

    private nonisolated static let firstEvents: [EngineEvent] = [
        .assistantText(messageID: "m1", text: "Sure"), .thinking(id: "t1", text: "Hm", durationMs: nil),
        .toolCall(ToolCall(id: "c1", name: "Read", kind: .other, summary: "a.txt", filePath: nil)),
    ]

    @Test(arguments: firstEvents) func aNewSessionAsksWhenItsFirstReplyStarts(_ first: EngineEvent) async throws {
        engine.titles.answer(.success("Login page fix"))
        let workspace = makeWorkspace()
        let file = ShuttleCore.Attachment(kind: .file, name: "notes.txt", mediaType: nil, fileURL: folder, data: nil)
        let open = try await newSession("Fix the login page", attachments: [file], in: workspace)
        open.live.emit(.turnStarted(.user))
        await waitUntil { open.controller.model.isTurnRunning }
        #expect(open.controller.titleTask == nil)

        await startReply(open, with: first)
        await titlesSettled(open)
        #expect(engine.titles.asked == ["Fix the login page"])
        #expect(open.controller.model.isTurnRunning)
        #expect(title(of: open, in: workspace) == "Login page fix")

        await endReply(open)
        await open.controller.send("And the logout page")
        await startReply(open)
        await titlesSettled(open)
        #expect(engine.titles.asked.count == 1)
        workspace.terminateAllNow()
    }

    @Test func theFirstWordsShowUntilTheTitleArrives() async throws {
        engine.titles.answer(.success("Login page fix"))
        engine.titles.gate.hold()
        let workspace = makeWorkspace()
        let open = try await newSession(in: workspace)
        engine.list("agent-1", title: "Fix the login page", in: folder)
        await startReply(open)
        await waitUntil { engine.titles.gate.waiting == 1 }
        #expect(title(of: open, in: workspace) == "Fix the login page")
        engine.titles.gate.release()
        await titlesSettled(open)
        #expect(title(of: open, in: workspace) == "Login page fix")
        workspace.terminateAllNow()
    }

    @Test func aReplyNobodyAskedForNamesNothing() async throws {
        let workspace = makeWorkspace()
        engine.list("old", in: folder)
        engine.setHistory([.userMessage(UserMessage(text: "Old question"))], of: "old")
        let ref = SessionRef(engine: .fake, sessionID: "old", projectID: workspace.addProject(folder).id)
        workspace.selection = ref
        let controller = await workspace.controller(for: ref)
        await controller.start()
        let open = Open(ref: ref, controller: controller, live: try #require(engine.opened.last))
        await startReply(open)
        #expect(controller.titleTask == nil)
        workspace.terminateAllNow()
    }

    @Test func aMessageWithoutTextNamesNothing() async throws {
        engine.titles.answer(.success("Login page fix"))
        let workspace = makeWorkspace()
        let image = ShuttleCore.Attachment(kind: .image, name: "Image 1", mediaType: "image/png", fileURL: nil,
                                           data: Data([1]))
        let open = try await newSession("", attachments: [image], in: workspace)
        await startReply(open)
        await endReply(open)
        #expect(open.controller.titleTask == nil)

        await open.controller.send("Fix the login page")
        await startReply(open)
        await titlesSettled(open)
        #expect(engine.titles.asked == ["Fix the login page"])
        #expect(title(of: open, in: workspace) == "Login page fix")
        workspace.terminateAllNow()
    }

    @Test func anOlderSessionAsksWithItsNextMessage() async throws {
        engine.titles.answer(.success("An old matter"))
        engine.list("old", title: "Old question", in: folder)
        let workspace = makeWorkspace()
        let open = try await savedSession(history: ["", "Old question", "Second question"], in: workspace)
        #expect(open.controller.titleTask == nil)
        await startReply(open)
        await titlesSettled(open)
        #expect(engine.titles.asked == ["Old question"])
        #expect(title(of: open, in: workspace) == "An old matter")
        workspace.terminateAllNow()
    }

    // MARK: - Failures

    @Test func aFailedTitleIsSilent() async throws {
        engine.titles.answer(.failure(TitleRefused()), .success(nil))
        engine.titles.gate.hold()
        let workspace = makeWorkspace()
        let open = try await newSession(in: workspace)
        engine.list("agent-1", title: "Fix the login page", in: folder)
        await startReply(open)
        await waitUntil { engine.titles.gate.waiting == 1 }

        let sending = Task { await open.controller.send("And the logout page") }
        await waitUntil { open.live.sent.count == 2 }
        #expect(open.live.sent == ["Fix the login page", "And the logout page"])
        #expect(engine.titles.gate.waiting == 1)

        let shown = open.controller.model.items.count
        engine.titles.gate.release()
        await sending.value
        await titlesSettled(open)
        #expect(engine.titles.asked.count == 1)
        await endReply(open)
        await titlesSettled(open)
        #expect(engine.titles.asked.count == 2)
        #expect(open.controller.model.lastError == nil)
        #expect(open.controller.model.items.count == shown)
        #expect(title(of: open, in: workspace) == "Fix the login page")
        workspace.terminateAllNow()
    }

    @Test func aFailureAfterTheReplyIsRetriedAtOnce() async throws {
        engine.titles.answer(.failure(TitleRefused()), .success("Login page fix"))
        engine.titles.gate.hold()
        let workspace = makeWorkspace()
        let open = try await newSession(in: workspace)
        await startReply(open)
        await waitUntil { engine.titles.gate.waiting == 1 }
        await endReply(open)
        #expect(engine.titles.asked.count == 1)
        engine.titles.gate.release()
        await titlesSettled(open)
        #expect(engine.titles.asked.count == 2)
        #expect(title(of: open, in: workspace) == "Login page fix")
        workspace.terminateAllNow()
    }

    /// Without a listing nothing says whether the agent has a name of its own.
    @Test func aFailedListingAsksForNothing() async throws {
        engine.titles.answer(.success("Login page fix"))
        let workspace = makeWorkspace()
        let open = try await newSession(in: workspace)
        engine.failListings(true)
        await startReply(open)
        await titlesSettled(open)
        #expect(engine.titles.asked == [])
        #expect(open.controller.model.lastError == nil)
        engine.failListings(false)
        await endReply(open)
        await titlesSettled(open)
        #expect(title(of: open, in: workspace) == "Login page fix")
        workspace.terminateAllNow()
    }

    @Test func failedListingsAreNoFailedTitles() async throws {
        engine.titles.answer(.success("Login page fix"))
        let workspace = makeWorkspace()
        let open = try await newSession(in: workspace)
        engine.failListings(true)
        await startReply(open)
        await titlesSettled(open)
        await endReply(open)
        await titlesSettled(open)
        #expect(engine.titles.asked == [])
        #expect(saved.titlesGivenUp == [])

        engine.failListings(false)
        await open.controller.send("And the logout page")
        await startReply(open)
        await titlesSettled(open)
        #expect(engine.titles.asked == ["Fix the login page"])
        #expect(title(of: open, in: workspace) == "Login page fix")
        workspace.terminateAllNow()
    }

    @Test func aFailedListingAfterARefusalIsTheSecondFailure() async throws {
        engine.titles.answer(.failure(TitleRefused()))
        engine.list("old", title: "First words", in: folder)
        let workspace = makeWorkspace()
        let open = try await savedSession(in: workspace)
        await startReply(open)
        await titlesSettled(open)
        #expect(engine.titles.asked.count == 1)
        engine.failListings(true)
        await endReply(open)
        await titlesSettled(open)
        #expect(saved.titlesGivenUp == ["old"])
        workspace.terminateAllNow()
    }

    // MARK: - Names that are there already

    @Test func aNameKnownBeforeTheReplyNeedsNoListing() async throws {
        engine.list("old", title: "The agent's own", hasTitle: true, in: folder)
        let workspace = makeWorkspace()
        let named = try await savedSession(in: workspace)
        await startReply(named)
        #expect(named.controller.titleTask == nil)

        engine.assignIDs(["agent-1"])
        let typed = try await newSession(in: workspace)
        workspace.rename(typed.ref, to: "Mine")
        await startReply(typed)
        #expect(typed.controller.titleTask == nil)

        engine.assignIDs(["agent-2"])
        let assigned = try await newSession(in: workspace)
        engine.list("agent-2", title: "The agent's own", hasTitle: true, in: folder)
        await workspace.refresh()
        await startReply(assigned)
        #expect(assigned.controller.titleTask == nil)
        workspace.terminateAllNow()
    }

    @Test(arguments: [true, false])
    func aNameTypedBeforeTheRetryNeedsNoListing(replyEndsFirst: Bool) async throws {
        engine.titles.answer(.failure(TitleRefused()), .success("Late"))
        engine.titles.gate.hold()
        let workspace = makeWorkspace()
        let open = try await newSession(in: workspace)
        await startReply(open)
        await waitUntil { engine.titles.gate.waiting == 1 }
        let asking = try #require(open.controller.titleTask)
        if replyEndsFirst { await endReply(open) }
        workspace.rename(open.ref, to: "Mine")
        engine.titles.gate.release()
        await asking.value
        if !replyEndsFirst { await endReply(open) }
        #expect(open.controller.titleTask == asking)
        #expect(engine.titles.asked.count == 1)
        #expect(saved.titlesGivenUp == [])
        workspace.terminateAllNow()
    }

    @Test func aTypedNameMeansNoRequest() async throws {
        let workspace = makeWorkspace()
        let open = try await newSession(in: workspace)
        workspace.rename(open.ref, to: "Mine")
        await startReply(open)
        await titlesSettled(open)
        #expect(engine.titles.asked == [])

        let second = try await newSession(in: workspace)
        engine.holdListings()
        await startReply(second)
        await waitUntil { engine.heldListings > 0 }
        workspace.rename(second.ref, to: "Mine too")
        engine.releaseListings()
        await titlesSettled(second)
        #expect(engine.titles.asked == [])
        #expect(title(of: second, in: workspace) == "Mine too")
        workspace.terminateAllNow()
    }

    @Test func anAgentsOwnTitleMeansNoRequest() async throws {
        engine.list("old", title: "Old question", in: folder)
        let workspace = makeWorkspace()
        let open = try await savedSession(in: workspace)
        engine.unlistAll()
        engine.list("old", title: "The agent's own", hasTitle: true, in: folder)
        await startReply(open)
        await titlesSettled(open)
        #expect(engine.titles.asked == [])
        #expect(title(of: open, in: workspace) == "The agent's own")

        await endReply(open)
        await titlesSettled(open)
        #expect(engine.titles.asked == [])
        workspace.terminateAllNow()
    }

    @Test func aNewSessionsOwnTitleIsFoundByTheAgentsID() async throws {
        let workspace = makeWorkspace()
        let open = try await newSession(in: workspace)
        engine.list("agent-1", title: "The agent's own", hasTitle: true, in: folder)
        await startReply(open)
        await titlesSettled(open)
        #expect(engine.titles.asked == [])
        #expect(title(of: open, in: workspace) == "The agent's own")
        workspace.terminateAllNow()
    }

    @Test func aNewerListingUnderWayDoesNotHideTheAgentsTitle() async throws {
        engine.list("old", title: "Old question", in: folder)
        let workspace = makeWorkspace()
        let open = try await savedSession(in: workspace)
        engine.unlistAll()
        engine.list("old", title: "The agent's own", hasTitle: true, in: folder)
        engine.holdListings()
        await startReply(open)
        await waitUntil { engine.heldListings == 1 }
        let newer = Task { await workspace.refresh() }
        await waitUntil { engine.heldListings == 2 }
        engine.releaseOldestListing()
        await titlesSettled(open)
        #expect(title(of: open, in: workspace) == "Old question")
        #expect(engine.titles.asked == [])
        engine.releaseListings()
        await newer.value
        workspace.terminateAllNow()
    }

    @Test func theOrderOfNames() async throws {
        engine.titles.answer(.success("Generated"))
        engine.list("old", title: "First words", in: folder)
        let workspace = makeWorkspace()
        let open = try await savedSession(in: workspace)
        #expect(title(of: open, in: workspace) == "First words")

        await startReply(open)
        await titlesSettled(open)
        #expect(title(of: open, in: workspace) == "Generated")

        engine.unlistAll()
        engine.list("old", title: "The agent's", hasTitle: true, in: folder)
        await workspace.refresh()
        #expect(title(of: open, in: workspace) == "The agent's")

        workspace.rename(open.ref, to: "Typed")
        #expect(title(of: open, in: workspace) == "Typed")
        workspace.terminateAllNow()
    }

    // MARK: - Late titles

    @Test func aTypedNameWinsOverALateTitle() async throws {
        engine.titles.answer(.success("Late"))
        engine.titles.gate.hold()
        let workspace = makeWorkspace()
        let open = try await newSession(in: workspace)
        await startReply(open)
        await waitUntil { engine.titles.gate.waiting == 1 }
        workspace.rename(open.ref, to: "Typed")
        engine.titles.gate.release()
        await titlesSettled(open)
        #expect(title(of: open, in: workspace) == "Typed")

        workspace.rename(open.ref, to: "")
        #expect(title(of: open, in: workspace) == "Late")
        workspace.terminateAllNow()
    }

    @Test(arguments: [Result<String?, TitleRefused>.success("Late"), .failure(TitleRefused())])
    func aLateTitleOfADeletedSessionIsDropped(_ answer: Result<String?, TitleRefused>) async throws {
        engine.titles.answer(answer, answer)
        engine.titles.gate.hold()
        let workspace = makeWorkspace()
        let open = try await newSession(in: workspace)
        engine.list("agent-1", in: folder)
        await startReply(open)
        await waitUntil { engine.titles.gate.waiting == 1 }
        await endReply(open)
        let asking = try #require(open.controller.titleTask)

        try await workspace.delete(open.ref)
        #expect(engine.deletions == ["agent-1"])
        engine.titles.gate.release()
        await asking.value
        await titlesSettled(open)
        #expect(workspace.sessions[open.ref.projectID] == [])
        #expect(saved.generatedTitles == [:])
        #expect(saved.titlesGivenUp == [])
        #expect(engine.titles.asked.count == 1)
    }

    @Test func aTitleThatArrivesDuringTheDeleteIsDropped() async throws {
        engine.titles.answer(.success("Late"))
        engine.titles.gate.hold()
        let workspace = makeWorkspace()
        let open = try await newSession(in: workspace)
        engine.list("agent-1", title: "First words", in: folder)
        await startReply(open)
        await waitUntil { engine.titles.gate.waiting == 1 }
        await endReply(open)
        await waitUntil { title(of: open, in: workspace) == "First words" }
        engine.holdListings()
        let deleting = Task { try await workspace.delete(open.ref) }
        await waitUntil { engine.heldListings > 0 && workspace.isDeleting(open.ref) }
        engine.titles.gate.release()
        await titlesSettled(open)
        #expect(title(of: open, in: workspace) == "First words")
        #expect(saved.generatedTitles == [:])
        engine.releaseListings()
        try await deleting.value
        #expect(saved.generatedTitles == [:])
    }

    // MARK: - The session's process

    @Test func aPendingTitleDoesNotHoldTheSessionAndIsAskedForAgain() async throws {
        engine.titles.answer(.failure(TitleRefused()), .success("Login page fix"))
        engine.titles.gate.hold()
        let workspace = makeWorkspace()
        let open = try await newSession(in: workspace)
        await startReply(open)
        await waitUntil { engine.titles.gate.waiting == 1 }
        await endReply(open)
        let asking = try #require(open.controller.titleTask)
        #expect(workspace.canDelete(open.ref))
        #expect(await open.controller.suspend())
        #expect(asking.isCancelled)
        engine.titles.gate.release()
        await asking.value
        #expect(saved.titlesGivenUp == [])

        await open.controller.send("And the logout page")
        await waitUntil { engine.opened.last?.sent == ["And the logout page"] }
        let reopened = Open(ref: open.ref, controller: open.controller, live: try #require(engine.opened.last))
        await startReply(reopened)
        await titlesSettled(reopened)
        #expect(engine.titles.asked == ["Fix the login page", "Fix the login page"])
        #expect(title(of: open, in: workspace) == "Login page fix")
        workspace.terminateAllNow()
    }

    @Test func aRequestCutOffDuringItsListingNeverReachesTheNextProcess() async throws {
        engine.titles.answer(.success("Login page fix"))
        let workspace = makeWorkspace()
        let open = try await newSession(in: workspace)
        engine.holdListings()
        await startReply(open)
        await waitUntil { engine.heldListings == 1 }
        await endReply(open)
        let asking = try #require(open.controller.titleTask)
        #expect(await open.controller.suspend())
        await open.controller.send("And the logout page")
        await waitUntil { engine.opened.count == 2 && open.controller.model.isLive }
        engine.releaseListings()
        await asking.value
        #expect(engine.titles.asked == [])

        let reopened = Open(ref: open.ref, controller: open.controller, live: try #require(engine.opened.last))
        await startReply(reopened)
        await titlesSettled(reopened)
        #expect(engine.titles.asked == ["Fix the login page"])
        #expect(title(of: open, in: workspace) == "Login page fix")
        workspace.terminateAllNow()
    }

    @Test func quittingIsNotAFailedTitle() async throws {
        engine.titles.gate.hold()
        let workspace = makeWorkspace()
        let open = try await newSession(in: workspace)
        await startReply(open)
        await waitUntil { engine.titles.gate.waiting == 1 }
        await endReply(open)
        let asking = try #require(open.controller.titleTask)
        workspace.terminateAllNow()
        engine.titles.gate.release()
        await asking.value
        await titlesSettled(open)
        #expect(engine.titles.asked.count == 1)
        #expect(saved.titlesGivenUp == [])
    }

    // MARK: - Saved state

    @Test func aGeneratedTitleSurvivesARelaunch() async throws {
        engine.titles.answer(.success("Generated"))
        engine.list("old", title: "First words", in: folder)
        let workspace = makeWorkspace()
        let open = try await savedSession(in: workspace)
        await startReply(open)
        await titlesSettled(open)
        workspace.terminateAllNow()

        let relaunched = makeWorkspace()
        let again = try await savedSession(in: relaunched)
        #expect(title(of: again, in: relaunched) == "Generated")
        await startReply(again)
        await titlesSettled(again)
        #expect(engine.titles.asked.count == 1)
        relaunched.terminateAllNow()
    }

    @Test func twoFailuresAreRememberedAcrossARelaunch() async throws {
        engine.list("old", title: "First words", in: folder)
        let workspace = makeWorkspace()
        let open = try await savedSession(in: workspace)
        await startReply(open)
        await endReply(open)
        await titlesSettled(open)
        #expect(engine.titles.asked.count == 2)
        #expect(saved.titlesGivenUp == ["old"])
        workspace.terminateAllNow()

        let relaunched = makeWorkspace()
        let again = try await savedSession(in: relaunched)
        await startReply(again)
        await endReply(again)
        #expect(again.controller.titleTask == nil)
        #expect(engine.titles.asked.count == 2)
        #expect(title(of: again, in: relaunched) == "First words")
        relaunched.terminateAllNow()
    }

    @Test func deletingASessionForgetsItsTitle() async throws {
        var state = WorkspaceState()
        let project = Project(folder: folder, name: "a")
        state.projects = [project]
        state.generatedTitles = ["old": "Generated", "other": "Kept"]
        state.titlesGivenUp = ["old", "other"]
        WorkspaceStore(storage: storage).save(state)
        engine.list("old", in: folder)
        let workspace = makeWorkspace()
        await workspace.refresh()
        try await workspace.delete(SessionRef(engine: .fake, sessionID: "old", projectID: project.id))
        #expect(saved.generatedTitles == ["other": "Kept"])
        #expect(saved.titlesGivenUp == ["other"])
    }

    @Test(arguments: [#"{"projects":[],"titles":{"s1":"Typed"}}"#,
                      #"{"projects":[],"titles":{"s1":"Typed"},"generatedTitles":3,"titlesGivenUp":"x"}"#])
    func stateWithoutTitleKeysLoads(_ json: String) throws {
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        try Data(json.utf8).write(to: storage.appending(path: "workspace.json"))
        let state = saved
        #expect(state.titles == ["s1": "Typed"])
        #expect(state.generatedTitles == [:])
        #expect(state.titlesGivenUp == [])
    }
}
