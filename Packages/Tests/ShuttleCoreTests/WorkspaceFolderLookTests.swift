import Foundation
import Testing
@testable import ShuttleCore

@MainActor
final class WorkspaceFolderLookTests {
    private let storage = FileManager.default.temporaryDirectory
        .appending(path: "ShuttleWorkspaceFolderLookTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    private let folder = URL(fileURLWithPath: "/tmp/shuttle-look/app", isDirectory: true)

    deinit {
        try? FileManager.default.removeItem(at: storage)
    }

    private func makeWorkspace() -> Workspace { Workspace(engines: [], storage: storage) }

    @Test func aChosenNameIsSavedAndLeavesTheFolderAlone() throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folder)
        #expect(project.chosenName == nil && workspace.chosenName(of: folder) == nil)

        workspace.renameProject(project.id, to: "  My app ")
        for each in [workspace, makeWorkspace()] {
            let renamed = try #require(each.projects.first)
            #expect(renamed.label == "My app" && renamed.chosenName == "My app")
            #expect(renamed.id == project.id && renamed.folder == project.folder)
            #expect(each.chosenName(of: folder) == "My app")
        }
    }

    @Test(arguments: ["", "  \n", "app"])
    func anEmptyOrItsOwnNameBringsBackTheFolders(_ name: String) {
        let workspace = makeWorkspace()
        let id = workspace.addProject(folder).id
        workspace.renameProject(id, to: "My app")
        workspace.renameProject(id, to: name)
        #expect(workspace.projects.first?.label == "app")
        #expect(workspace.chosenName(of: folder) == nil)
    }

    @Test func aChosenColorIsSavedAndStaysThroughAMove() {
        let workspace = makeWorkspace()
        let id = workspace.addProject(folder).id
        _ = workspace.addProject(folder.deletingLastPathComponent().appending(path: "other"))
        workspace.setThread(.red, of: id)
        workspace.moveSection(id, before: nil)
        for each in [workspace, makeWorkspace()] {
            #expect(each.projects.first { $0.id == id }?.thread == .red)
            #expect(each.thread(of: folder) == .red)
        }
    }

    @Test func addingTheFolderAgainKeepsItsNameAndColor() {
        let workspace = makeWorkspace()
        let id = workspace.addProject(folder).id
        workspace.renameProject(id, to: "My app")
        workspace.setThread(.gold, of: id)
        let again = workspace.addProject(folder)
        #expect(again.id == id && again.label == "My app" && again.thread == .gold)
    }

    @Test func noFolderKeepsItsNameAndColor() {
        let workspace = makeWorkspace()
        let before = workspace.sections
        workspace.renameProject(Project.noFolderID, to: "Loose ends")
        workspace.setThread(.red, of: Project.noFolderID)
        #expect(workspace.sections == before)
    }
}
