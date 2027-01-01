import Foundation
import ShuttleCore
import Testing
@testable import ShuttleUI

@MainActor
@Suite struct SetupPlaceTests {
    private func place(_ stage: Workspace.SetupStage, settingUp: Bool = false, blank: Bool = true, shown: Bool = false,
                       process: Bool = false, empty: Bool = true) -> SetupPlace {
        SetupPlace.of(stage: stage, isSettingUp: settingUp, isBlank: blank, isAgentShown: shown, hasProcess: process,
                      draftIsEmpty: empty)
    }

    @Test func aSessionWithoutAMessage() {
        #expect(place(.checking, shown: true) == .blank)
        #expect(place(.needed) == .checklist)
        #expect(place(.needed, empty: false) == .none)
        #expect(place(.needed, settingUp: true, empty: false) == .checklist)
        #expect(place(.done, settingUp: true, shown: true) == .checklist)
        #expect(place(.done, shown: true) == .none)
    }

    @Test func aSessionWithMessages() {
        #expect(place(.needed, blank: false) == .threadRow)
        #expect(place(.done, settingUp: true, blank: false) == .threadRow)
        #expect(place(.done, blank: false, process: true) == .none)
        #expect(place(.done, blank: false, shown: true) == .none)
    }

    /// Typing would else redraw the window with every letter.
    @Test func theDraftIsReadOnlyWhenItMatters() {
        var reads = 0
        func isEmpty() -> Bool { reads += 1; return true }
        for (stage, settingUp, blank) in [(Workspace.SetupStage.done, false, true), (.needed, true, true), (.needed, false, false)] {
            _ = SetupPlace.of(stage: stage, isSettingUp: settingUp, isBlank: blank, isAgentShown: true, hasProcess: false,
                              draftIsEmpty: isEmpty())
        }
        #expect(reads == 0)
    }

    @Test(arguments: [true, false])
    func whatWasTypedMovesWithItsSession(theOtherIsSetUpLater: Bool) async throws {
        let setup = await SetupWorkspace(.ready, theOtherIsSetUpLater ? .signedOut : .ready)
        let workspace = setup.workspace
        let drafts = ComposerDrafts()
        workspace.onMoved = { drafts.move(from: $0.sessionID, to: $1.sessionID) }
        workspace.openStart()
        let start = try #require(workspace.selection)
        drafts.draft(for: start.sessionID).text = "Fix the import"

        setup.one.set(.signedOut)
        await workspace.checkAgents()
        if theOtherIsSetUpLater {
            #expect(workspace.selection == start && workspace.setupStage == .needed)
            workspace.beginSetup()
            setup.two.set(.ready)
            await workspace.checkAgents()
        }
        let moved = try #require(workspace.selection)
        #expect(moved.engine.rawValue == "two" && moved != start)
        #expect(drafts.draft(for: moved.sessionID).text == "Fix the import")
        workspace.terminateAllNow()
    }
}
