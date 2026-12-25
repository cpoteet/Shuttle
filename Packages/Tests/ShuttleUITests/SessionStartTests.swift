import Foundation
import Testing
@testable import ShuttleUI

@Suite struct SessionStartTests {
    private let home = URL(fileURLWithPath: "/Users/chris")
    private let folder = URL(fileURLWithPath: "/Users/chris/Code/Shuttle")

    @Test func aFolderIsNamedWithItsPath() {
        #expect(SessionStart.title(.folder, folder: folder) == "What should we do in Shuttle?")
        #expect(SessionStart.detail(.folder, folder: folder, agentName: "Claude", home: home) == "~/Code/Shuttle")
    }

    @Test func withoutAFolderItSaysTheAgentAsks() {
        #expect(SessionStart.title(.noFolder, folder: folder) == "What do you want to work on?")
        #expect(SessionStart.detail(.noFolder, folder: folder, agentName: "Codex", home: home)
            == "No folder. Codex asks where before it saves a file.")
    }

    @Test func untilAFolderIsChosenItAsksForOne() {
        #expect(SessionStart.title(.unchosen, folder: folder) == "Where do you want to work?")
        #expect(SessionStart.detail(.unchosen, folder: folder, agentName: "Claude", home: home)
            == "Choose a folder, or start without one.")
    }
}
