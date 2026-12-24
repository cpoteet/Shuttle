import Foundation
import Testing
@testable import ShuttleCore

@MainActor
final class WorkspaceOrderTests {
    private let storage = FileManager.default.temporaryDirectory
        .appending(path: "ShuttleWorkspaceOrderTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    private let none = Project.noFolderID

    deinit {
        try? FileManager.default.removeItem(at: storage)
    }

    private func makeWorkspace() -> Workspace { Workspace(engines: [], storage: storage) }

    private func add(_ names: String..., to workspace: Workspace) -> [UUID] {
        names.map { workspace.addProject(URL(fileURLWithPath: "/tmp/shuttle-order/\($0)", isDirectory: true)).id }
    }

    private func order(_ workspace: Workspace) -> [UUID] { workspace.sections.map(\.id) }

    @Test func aFolderMovesBeforeAnotherOrToTheEnd() {
        let workspace = makeWorkspace()
        let ids = add("a", "b", "c", to: workspace)
        let (a, b, c) = (ids[0], ids[1], ids[2])

        workspace.moveSection(c, before: none)
        #expect(order(workspace) == [c, none, a, b])
        workspace.moveSection(c, before: b)
        #expect(order(workspace) == [none, a, c, b])
        workspace.moveSection(a, before: nil)
        #expect(order(workspace) == [none, c, b, a])
        #expect(workspace.projects.map(\.id) == [c, b, a])
    }

    @Test func noFolderMovesLikeTheOthersAndTheOrderIsSaved() {
        let workspace = makeWorkspace()
        let ids = add("a", "b", to: workspace)
        let (a, b) = (ids[0], ids[1])

        workspace.moveSection(none, before: b)
        #expect(order(workspace) == [a, none, b])
        #expect(order(makeWorkspace()) == [a, none, b])
        workspace.moveSection(none, before: nil)
        #expect(order(workspace) == [a, b, none])
        #expect(order(makeWorkspace()) == [a, b, none])
        #expect(WorkspaceStore(storage: storage).load().projects.map(\.id) == [a, b])
    }

    @Test func aMoveToWhereItIsOrToAFolderThatIsGoneChangesNothing() {
        let workspace = makeWorkspace()
        let a = add("a", "b", to: workspace)[0]
        let before = order(workspace)

        workspace.moveSection(none, before: a)
        workspace.moveSection(a, before: a)
        workspace.moveSection(a, before: UUID())
        workspace.moveSection(UUID(), before: a)
        #expect(order(workspace) == before)
    }

    @Test func aNewProjectGoesToTheBottomAndRemovingOneKeepsTheRest() async throws {
        let workspace = makeWorkspace()
        let first = add("a", "b", to: workspace)
        workspace.moveSection(none, before: nil)
        let c = add("c", to: workspace)[0]
        #expect(order(workspace) == [first[0], first[1], none, c])

        try await workspace.removeProject(first[0])
        #expect(order(workspace) == [first[1], none, c])
        #expect(order(makeWorkspace()) == [first[1], none, c])
        try await workspace.removeProject(c)
        #expect(order(workspace) == [first[1], none])
    }

    @Test(arguments: ["", #", "noFolderIndex": "x""#, #", "noFolderIndex": -4"#])
    func withoutAUsablePlaceNoFolderIsFirst(field: String) throws {
        let id = UUID()
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        let json = #"{"projects": [{"id": "\#(id)", "folder": "file:///tmp/shuttle-order/a/", "name": "a"}]\#(field)}"#
        try Data(json.utf8).write(to: storage.appending(path: "workspace.json"))
        #expect(order(makeWorkspace()) == [none, id])
    }

    @Test func aPlacePastTheEndIsTheEnd() {
        var state = WorkspaceState()
        let project = Project(folder: URL(fileURLWithPath: "/tmp/shuttle-order/a"), name: "a")
        state.projects = [project]
        state.noFolderIndex = 9
        WorkspaceStore(storage: storage).save(state)
        #expect(order(makeWorkspace()) == [project.id, none])
    }
}
