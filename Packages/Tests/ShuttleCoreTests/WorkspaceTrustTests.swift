import Foundation
import Testing
@testable import ShuttleCore

// See docs/notes/implementation-notes.md#folders-nobody-trusted-yet
@MainActor
@Suite struct WorkspaceTrustTests {
    private let bench = FamilyBench()
    private var workspace: Workspace { bench.workspace }

    @Test func aFolderWithSettingsOfItsOwnIsAskedAboutOnce() async throws {
        let folder = bench.project.folder
        let ref = workspace.newSession(in: bench.project.id, engine: .fake)
        workspace.selection = ref
        await workspace.considerTrust()
        #expect(workspace.trustQuestion == nil)

        bench.engine.setUntrusted(folder)
        await workspace.considerTrust()
        let question = try #require(workspace.trustQuestion)
        #expect(question.folder == folder && question.engine == .fake)
        #expect(question.agentName == bench.engine.descriptor.displayName)

        await workspace.answerTrust(false)
        #expect(workspace.trustQuestion == nil)
        #expect(bench.engine.trustAnswers == [folder: false])
        await workspace.considerTrust()
        #expect(workspace.trustQuestion == nil)
        workspace.terminateAllNow()
    }

    @Test func aYesIsPassedOnAndASessionWithoutAFolderIsNeverAskedAbout() async throws {
        bench.engine.setUntrusted(bench.project.folder)
        bench.engine.setUntrusted(workspace.noFolder.folder)
        workspace.selection = workspace.newSession(in: Project.noFolderID, engine: .fake)
        await workspace.considerTrust()
        #expect(workspace.trustQuestion == nil)

        workspace.selection = workspace.newSession(in: bench.project.id, engine: .fake)
        await workspace.considerTrust()
        #expect(workspace.trustQuestion != nil)
        await workspace.answerTrust(true)
        #expect(bench.engine.trustAnswers == [bench.project.folder: true])
        #expect(workspace.trustQuestion == nil)
        workspace.terminateAllNow()
    }
}
