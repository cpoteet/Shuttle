import Foundation
import Testing
@testable import ShuttleCore

@MainActor
final class WorkspaceLinksTests {
    private let storage = FileManager.default.temporaryDirectory
        .appending(path: "ShuttleWorkspaceLinksTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    private let folder = URL(fileURLWithPath: "/tmp/shuttle-links/a", isDirectory: true)
    private let otherFolder = URL(fileURLWithPath: "/tmp/shuttle-links/b", isDirectory: true)
    private let engine = AgentsFakeEngine(id: .fake, assignsSessionIDs: false)
    private let otherEngine = AgentsFakeEngine(id: .otherFake)

    deinit {
        try? FileManager.default.removeItem(at: storage)
    }

    private func makeWorkspace() -> Workspace {
        Workspace(engines: [engine, otherEngine], storage: storage, sleep: { _ in })
    }

    private var saved: WorkspaceState { WorkspaceStore(storage: storage).load() }

    private func refresh(_ workspace: Workspace) async {
        await workspace.refresh()
        await workspace.companionRecordsRead()
    }

    private func parents(_ workspace: Workspace, _ project: Project) -> [String: String] {
        Dictionary(uniqueKeysWithValues: (workspace.sessions[project.id] ?? []).compactMap { session in
            session.parent.map { (session.ref.sessionID, $0.sessionID) }
        })
    }

    private func ids(_ workspace: Workspace, _ project: Project) -> [String] {
        (workspace.sessions[project.id] ?? []).map(\.ref.sessionID)
    }

    private func ref(_ id: String, _ project: Project) -> SessionRef {
        SessionRef(engine: .fake, sessionID: id, projectID: project.id)
    }

    private func link(_ parent: String, isSideChat: Bool = false) -> SessionLink {
        SessionLink(parentID: parent, isSideChat: isSideChat)
    }

    // MARK: - Parents

    @Test func aSessionGetsTheTopOfItsChain() async {
        for (index, id) in ["top", "sub", "subsub", "alone"].enumerated() {
            engine.list(id, at: Double(index), in: folder)
        }
        engine.setRecords(CompanionRecords(links: ["sub": link("top"), "subsub": link("sub")]))
        let workspace = makeWorkspace()
        let project = workspace.addProject(folder)
        await refresh(workspace)
        #expect(parents(workspace, project) == ["sub": "top", "subsub": "top"])
        #expect(ids(workspace, project) == ["alone", "subsub", "sub", "top"])
        #expect(workspace.parent(of: ref("subsub", project)) == ref("sub", project))
        #expect(workspace.children(of: ref("top", project)) == [ref("sub", project)])
    }

    @Test func everySessionShowsOnceWhateverTheLinks() async {
        let all = ["a", "b", "c", "d", "e", "f"]
        for id in all { engine.list(id, in: folder) }
        engine.setRecords(CompanionRecords(links: [
            "a": link("b"), "b": link("a"), "c": link("a"), "d": link("d"), "e": link("gone"),
        ]))
        let workspace = makeWorkspace()
        let project = workspace.addProject(folder)
        await refresh(workspace)
        #expect(ids(workspace, project).sorted() == all)
        #expect(parents(workspace, project).isEmpty)
        for id in all { #expect(workspace.parent(of: ref(id, project)) == nil) }
    }

    @Test func aParentInAnotherFolderOrOfAnotherAgentCountsAsNone() async {
        engine.list("child", in: folder)
        engine.list("elsewhere", in: otherFolder)
        otherEngine.list("other", in: folder)
        engine.setRecords(CompanionRecords(links: ["child": link("elsewhere")]))
        let workspace = makeWorkspace()
        let project = workspace.addProject(folder)
        _ = workspace.addProject(otherFolder)
        await refresh(workspace)
        #expect(parents(workspace, project).isEmpty)
        workspace.links["child"] = link("other")
        #expect(parents(workspace, project).isEmpty)
    }

    @Test func aSideChatIsUnderItsParentButNoChild() async {
        engine.list("p", in: folder)
        engine.list("chat", in: folder)
        engine.setRecords(CompanionRecords(links: ["chat": link("p", isSideChat: true)]))
        let workspace = makeWorkspace()
        let project = workspace.addProject(folder)
        await refresh(workspace)
        #expect(parents(workspace, project) == ["chat": "p"])
        #expect(workspace.isSideChat(ref("chat", project)))
        #expect(!workspace.isSideChat(ref("p", project)))
        #expect(workspace.children(of: ref("p", project)).isEmpty)
    }

    // MARK: - Shuttle's own links

    @Test func shuttlesLinkWinsAndOutlivesARelaunch() async {
        for id in ["p", "q", "c"] { engine.list(id, in: folder) }
        engine.setRecords(CompanionRecords(links: ["c": link("p", isSideChat: true)]))
        let earlier = makeWorkspace()
        let project = earlier.addProject(folder)
        await refresh(earlier)
        earlier.links["c"] = link("q")
        #expect(parents(earlier, project) == ["c": "q"])
        #expect(!earlier.isSideChat(ref("c", project)))
        earlier.save()

        let workspace = makeWorkspace()
        await refresh(workspace)
        #expect(parents(workspace, project) == ["c": "q"])
    }

    @Test func aSessionJustStartedIsUnderItsParent() async {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folder)
        let parent = workspace.newSession(in: project.id, engine: .fake)
        let child = workspace.newSession(in: project.id, engine: .fake)
        workspace.links[child.sessionID] = link(parent.sessionID)
        #expect(parents(workspace, project) == [child.sessionID: parent.sessionID])
        workspace.terminateAllNow()
    }

    /// The records name sessions by the agent's ids, the sidebar by Shuttle's.
    @Test func linksFollowTheIDsAnAgentAssigned() async {
        engine.assignIDs(["agent-parent", "agent-child"])
        engine.setRecords(CompanionRecords(links: ["agent-child": link("agent-parent")]))
        let workspace = makeWorkspace()
        let project = workspace.addProject(folder)
        let parent = workspace.newSession(in: project.id, engine: .fake)
        await until { workspace.agentSessionID(of: parent) == "agent-parent" }
        let child = workspace.newSession(in: project.id, engine: .fake)
        await until { workspace.agentSessionID(of: child) == "agent-child" }
        await refresh(workspace)
        #expect(parents(workspace, project) == [child.sessionID: parent.sessionID])
        workspace.terminateAllNow()
    }

    @Test func deletingAParentLeavesItsSubSessions() async throws {
        for id in ["p", "c"] { engine.list(id, in: folder) }
        let workspace = makeWorkspace()
        let project = workspace.addProject(folder)
        await refresh(workspace)
        workspace.links["c"] = link("p")
        try await workspace.delete(ref("p", project))
        #expect(ids(workspace, project) == ["c"])
        #expect(parents(workspace, project).isEmpty)
        #expect(workspace.links.isEmpty && saved.links.isEmpty)
    }

    // MARK: - Reading the records

    @Test func aSlowReadingHoldsUpNoListing() async {
        engine.list("p", in: folder)
        engine.list("c", in: folder)
        engine.setRecords(CompanionRecords(links: ["c": link("p")], seenAt: ["p": Date(timeIntervalSince1970: 5)]))
        engine.recordsGate.hold()
        let workspace = makeWorkspace()
        let project = workspace.addProject(folder)
        await workspace.refresh()
        #expect(ids(workspace, project).count == 2)
        #expect(parents(workspace, project).isEmpty)
        engine.recordsGate.release()
        await workspace.companionRecordsRead()
        #expect(parents(workspace, project) == ["c": "p"])
        #expect(workspace.records[.fake]?.seenAt["p"] == Date(timeIntervalSince1970: 5))
    }

    /// The one that runs may have started before the file it would need was written.
    @Test func askingDuringAReadingGivesOneMore() async {
        engine.list("p", in: folder)
        engine.list("c", in: folder)
        engine.recordsGate.hold()
        let workspace = makeWorkspace()
        let project = workspace.addProject(folder)
        await workspace.refresh()
        await until { engine.recordReadings == 1 }
        engine.setRecords(CompanionRecords(links: ["c": link("p")]))
        for _ in 0..<3 { await workspace.refresh() }
        #expect(engine.recordReadings == 1)
        engine.recordsGate.release()
        await workspace.companionRecordsRead()
        #expect(engine.recordReadings == 2)
        #expect(parents(workspace, project) == ["c": "p"])
    }

    // MARK: - Status

    private func play(_ events: [EngineEvent], in ref: SessionRef, of workspace: Workspace) async {
        let controller = await workspace.controller(for: ref)
        for event in events { controller.receive(event) }
    }

    @Test func theMostUrgentStatusInsideShowsOnAClosedParent() async {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folder)
        let refs = (0..<5).map { _ in workspace.newSession(in: project.id, engine: .fake) }
        let (parent, working, failed, asking, finished) = (refs[0], refs[1], refs[2], refs[3], refs[4])
        let usage = { TurnUsage(inputTokens: 0, outputTokens: 0, cacheCreationTokens: 0, cacheReadTokens: 0,
                                durationMs: nil, outcome: $0) }
        await play([.turnStarted(.user)], in: working, of: workspace)
        await play([.turnStarted(.user), .turnFinished(usage(.failed(message: "Overloaded")))], in: failed,
                   of: workspace)
        await play([.approvalRequested(ApprovalRequest(id: "r", toolCallID: nil, kind: .tool(
            name: "Run", summary: "ls", detail: nil, sessionRule: nil, switchMode: nil)))], in: asking, of: workspace)
        await play([.turnStarted(.user), .turnFinished(usage(.completed))], in: finished, of: workspace)

        #expect(workspace.status(of: parent, hiding: refs) == .approval)
        #expect(workspace.status(of: parent, hiding: [working, failed, finished]) == .failed)
        #expect(workspace.status(of: parent, hiding: [working, finished]) == .working)
        #expect(workspace.status(of: parent, hiding: [finished]) == .idle)
        #expect(workspace.status(of: finished, hiding: []) == .finished)
        #expect(workspace.status(of: finished, hiding: [working]) == .working)
        workspace.terminateAllNow()
    }

    private func until(_ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(2)
        while !condition() && ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(5)) }
    }
}
