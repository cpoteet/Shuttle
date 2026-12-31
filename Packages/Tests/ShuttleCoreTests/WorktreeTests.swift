import Foundation
import Testing
@testable import ShuttleCore

@MainActor
final class WorktreeTests {
    private let root = FileManager.default.temporaryDirectory
        .appending(path: "ShuttleWorktreeTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        .resolvingSymlinksInPath()
    private let engine = AgentsFakeEngine(id: .fake, assignsSessionIDs: false)
    private var storage: URL { root.appending(path: "storage", directoryHint: .isDirectory) }
    private var main: URL { root.appending(path: "Shuttle", directoryHint: .isDirectory) }
    private var inside: URL { main.appending(path: ".claude/worktrees/fix-login", directoryHint: .isDirectory) }
    private var beside: URL { root.appending(path: "beside", directoryHint: .isDirectory) }

    init() throws {
        for folder in [main.appending(path: ".git"), main.appending(path: "sub")] { try Self.make(folder) }
        try Self.add(inside, named: "fix-login", to: main)
        try Self.add(beside, named: "beside", to: main)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    private static func make(_ folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private static func add(_ worktree: URL, named name: String, to main: URL, relative: String? = nil) throws {
        let own = main.appending(path: ".git/worktrees/\(name)")
        try make(own)
        try make(worktree.appending(path: "sub"))
        try Data("gitdir: \(relative ?? own.path)\n".utf8).write(to: worktree.appending(path: ".git"))
    }

    private func same(_ found: URL?, _ expected: URL) -> Bool { found.map(FolderPath.key) == FolderPath.key(expected) }

    // MARK: - Checkouts

    @Test func aWorktreeIsToldFromTheMainFolder() throws {
        let own = try #require(GitCheckout(containing: main.appending(path: "sub")))
        #expect(!own.isWorktree && same(own.folder, main))
        for worktree in [inside, beside] {
            let found = try #require(GitCheckout(containing: worktree.appending(path: "sub")))
            #expect(found.isWorktree && same(found.folder, worktree) && same(found.main, main))
            // Without it a relative link would be looked for one folder up.
            #expect(found.folder.hasDirectoryPath && found.main?.hasDirectoryPath == true)
        }
        #expect(GitCheckout(containing: root) == nil)
    }

    @Test func aRelativeLinkIsFollowed() throws {
        let worktree = root.appending(path: "relative", directoryHint: .isDirectory)
        try Self.add(worktree, named: "relative", to: main, relative: "../Shuttle/.git/worktrees/relative")
        #expect(same(GitCheckout(containing: worktree)?.main, main))
    }

    @Test func aSubmoduleIsPartOfItsCheckout() throws {
        for checkout in [main, inside] {
            let module = checkout.appending(path: "module")
            try Self.make(module)
            try Data("gitdir: ../.git/modules/module\n".utf8).write(to: module.appending(path: ".git"))
            #expect(same(GitCheckout(containing: module)?.folder, checkout))
        }
    }

    @Test func onlyAnotherWorktreeOfTheProjectCounts() throws {
        #expect(same(GitCheckout.worktree(at: inside, for: main), inside))
        #expect(same(GitCheckout.worktree(at: inside.appending(path: "sub"), for: beside), inside))
        #expect(GitCheckout.worktree(at: main.appending(path: "sub"), for: main) == nil)
        #expect(GitCheckout.worktree(at: beside.appending(path: "sub"), for: beside) == nil)
        let stranger = root.appending(path: "stranger", directoryHint: .isDirectory)
        try Self.make(stranger.appending(path: ".git"))
        #expect(GitCheckout.worktree(at: inside, for: stranger) == nil)
        try FileManager.default.removeItem(at: inside)
        #expect(GitCheckout.worktree(at: inside, for: main) == nil)
    }

    // MARK: - Sessions

    private func makeWorkspace() -> Workspace { Workspace(engines: [engine], storage: storage, sleep: { _ in }) }

    private func savedSession(in folder: URL, _ workspace: Workspace) async throws -> (SessionRef, SessionController) {
        let project = workspace.addProject(folder)
        engine.list("s1", in: folder)
        await workspace.refresh()
        let ref = try #require(workspace.sessions[project.id]?.first?.ref)
        return (ref, await workspace.controller(for: ref))
    }

    @Test func aSessionFollowsItsAgentIntoAWorktreeAndBack() async throws {
        let workspace = makeWorkspace()
        let (ref, controller) = try await savedSession(in: main, workspace)
        #expect(controller.workFolder == controller.request.folder && workspace.folderLabel(of: ref) == nil)
        controller.model.apply(.worktreeChanged(inside))
        #expect(controller.workFolder == inside)
        #expect(workspace.folderLabel(of: ref) == "Shuttle · fix-login")
        controller.model.apply(.worktreeChanged(nil))
        #expect(controller.workFolder == controller.request.folder && workspace.folderLabel(of: ref) == nil)
    }

    @Test func aProjectInAWorktreeSaysWhoseItIs() async throws {
        let workspace = makeWorkspace()
        let (ref, _) = try await savedSession(in: beside, workspace)
        #expect(workspace.projects.map(\.label) == ["Shuttle · beside"])
        #expect(workspace.folderLabel(of: ref) == "Shuttle · beside")
        #expect(workspace.addProject(main).label == "Shuttle")
    }

    @Test func aChosenNameReplacesAllOfAWorktreeProjects() async throws {
        let workspace = makeWorkspace()
        let (ref, _) = try await savedSession(in: beside, workspace)
        workspace.renameProject(ref.projectID, to: "Shuttle · beside")
        #expect(workspace.projects.first?.chosenName == nil)
        workspace.renameProject(ref.projectID, to: "Login")
        #expect(workspace.projects.map(\.label) == ["Login"])
        #expect(workspace.folderLabel(of: ref) == "Login")
        workspace.renameProject(ref.projectID, to: "beside")
        #expect(workspace.folderLabel(of: ref) == "beside")
        #expect(makeWorkspace().projects.map(\.label) == ["beside"])
        workspace.renameProject(ref.projectID, to: "")
        #expect(workspace.projects.map(\.label) == ["Shuttle · beside"])
    }

    @Test func aRenamedProjectsSessionInAWorktreeSaysTheChosenName() async throws {
        let workspace = makeWorkspace()
        let (ref, controller) = try await savedSession(in: main, workspace)
        workspace.renameProject(ref.projectID, to: "My app")
        #expect(workspace.folderLabel(of: ref) == "My app")
        controller.model.apply(.worktreeChanged(inside))
        #expect(workspace.folderLabel(of: ref) == "My app · fix-login")
    }

    @Test func projectsSavedEarlierAreToldApartAndRememberedOnceGone() async throws {
        WorkspaceStore(storage: storage).save({
            var state = WorkspaceState()
            state.projects = [Project(folder: beside, name: "beside"), Project(folder: main, name: "Shuttle", mainFolder: root)]
            return state
        }())
        let workspace = makeWorkspace()
        await workspace.noteWorktrees()
        #expect(workspace.projects.map(\.label) == ["Shuttle · beside", "Shuttle"])
        try FileManager.default.removeItem(at: beside)
        let later = makeWorkspace()
        await later.noteWorktrees()
        #expect(later.projects.map(\.label) == ["Shuttle · beside", "Shuttle"])
    }

    @Test func aSessionWhoseWorktreeIsGoneGoesOnInTheMainFolder() async throws {
        let workspace = makeWorkspace()
        let (ref, controller) = try await savedSession(in: beside, workspace)
        try FileManager.default.removeItem(at: beside)
        await controller.loadHistory()
        #expect(same(controller.workFolder, main) && workspace.folderLabel(of: ref) == nil)
        await controller.send("hi")
        let request = try #require(engine.requests.last)
        #expect(same(request.runFolder, main) && same(request.folder, beside))
        #expect(controller.model.lastError == nil)
        await controller.close()
    }

    @Test func aWorktreeRemovedWhileTheSessionRestedIsForgotten() async throws {
        let workspace = makeWorkspace()
        let (_, controller) = try await savedSession(in: main, workspace)
        controller.model.apply(.worktreeChanged(inside))
        try FileManager.default.removeItem(at: inside)
        await controller.start()
        #expect(controller.workFolder == controller.request.folder)
        await controller.close()
    }

    /// Another branch may not have the folder, and the worktree is still where the session belongs.
    @Test func aFolderMissingFromItsWorktreeHasNoStandIn() async throws {
        let workspace = makeWorkspace()
        let (_, controller) = try await savedSession(in: beside.appending(path: "sub"), workspace)
        #expect(workspace.projects.map(\.label) == ["sub"])
        try FileManager.default.removeItem(at: beside.appending(path: "sub"))
        await workspace.noteWorktrees()
        await controller.send("hi")
        #expect(engine.requests.last?.standInFolder == nil)
        await controller.close()
    }

    @Test func theModeIsAskedForWhereTheSessionWouldOpen() async throws {
        let workspace = makeWorkspace()
        let (_, controller) = try await savedSession(in: beside, workspace)
        try FileManager.default.removeItem(at: beside)
        await controller.loadHistory()
        #expect(same(engine.resumeFolders.last, main))
    }

    @Test func theFoldersASessionWasInAreRemembered() {
        let model = SessionModel(folder: main)
        for place in [inside, beside, nil] as [URL?] { model.apply(.worktreeChanged(place)) }
        #expect(model.folders == [main, beside, inside])
        #expect(SessionModel().folders.isEmpty)
    }

    @Test func editsInAWorktreeAmongTemporaryFilesCount() {
        let worktree = URL(fileURLWithPath: "/private/tmp/fix")
        let model = SessionModel(folder: URL(fileURLWithPath: "/Users/me/p"))
        func edit(_ id: String, _ path: String) {
            model.apply(.toolCall(ToolCall(id: id, name: "Edit", kind: .edit, summary: path)))
            model.apply(.toolResult(ToolResult(toolCallID: id, isError: false, fileChange: FileChange(
                path: path, isNewFile: false, hunks: [], lineCount: .totals(added: 2, removed: 1)))))
        }
        model.apply(.worktreeChanged(worktree))
        edit("a", "/tmp/fix/a.swift")
        edit("b", "/tmp/other/b.swift")
        model.apply(.worktreeChanged(nil))
        #expect(model.stats.linesAdded == 2)
        #expect(ChangedFiles.shown(model.items, in: model.folders).map(\.path) == ["/tmp/fix/a.swift"])
    }

    @Test func aFolderThatIsThereOrANewSessionHasNoStandIn() async throws {
        let workspace = makeWorkspace()
        let (ref, controller) = try await savedSession(in: beside, workspace)
        await controller.send("hi")
        #expect(engine.requests.last?.standInFolder == nil)
        try FileManager.default.removeItem(at: beside)
        let new = await workspace.controller(for: workspace.newSession(in: ref.projectID, engine: .fake))
        await new.send("hi")
        #expect(engine.requests.last?.standInFolder == nil)
        await controller.close()
        await new.close()
    }
}
