import Foundation
import ShuttleCore
import Testing
@testable import ShuttleUI

@MainActor
@Suite struct PanelDetailsTests {
    private static let transcript = PanelDetail.task(TaskItem(id: "a1", kind: .subagent, description: "Explore",
                                                              status: .running))
    private static let file = PanelDetail.file(FileChange(path: "/p/a.swift", isNewFile: false, hunks: []),
                                               folder: URL(fileURLWithPath: "/p"))

    @Test func backFromAFileInATranscriptGoesToTheTranscript() {
        let details = PanelDetails()
        #expect(details.current == nil)
        details.show(Self.transcript)
        details.push(Self.file)
        #expect(details.current == Self.file)
        details.back()
        #expect(details.stack == [Self.transcript])
        details.back()
        #expect(details.stack.isEmpty)
        details.back()
        #expect(details.current == nil)
    }

    @Test func showReplacesWhatIsThere() {
        let details = PanelDetails()
        details.show(Self.transcript)
        details.push(Self.file)
        details.show(Self.file)
        #expect(details.stack == [Self.file])
        details.closeAll()
        #expect(details.stack.isEmpty)
    }

    @Test(arguments: [true, false]) func theToolbarShowsActivityOverADetail(isShown: Bool) {
        let details = PanelDetails()
        details.show(Self.transcript)
        details.push(Self.file)
        #expect(details.toggleActivity(isShown: isShown))
        #expect(details.stack.isEmpty)
    }

    @Test func theToolbarTogglesWithoutADetail() {
        let details = PanelDetails()
        #expect(!details.toggleActivity(isShown: true))
        #expect(details.toggleActivity(isShown: false))
    }

    @Test(arguments: [1, 2], [true, false])
    func closingDetailsLeavesActivityAsItWas(count: Int, isActivityOn: Bool) {
        let details = PanelDetails()
        details.show(Self.transcript)
        if count == 2 { details.push(Self.file) }
        #expect(details.stack.count == count)
        #expect(details.close(isActivityOn: isActivityOn) == isActivityOn)
        #expect(details.stack.isEmpty)
    }

    @Test func closingActivityTurnsItOff() {
        #expect(!PanelDetails().close(isActivityOn: true))
    }

    /// The panel keys its views by entry, so the same task or file opened again starts afresh.
    @Test func everyOpenedDetailIsItsOwnEntry() {
        let details = PanelDetails()
        details.show(Self.file)
        let first = details.entries.map(\.id)
        details.show(Self.file)
        details.push(Self.file)
        #expect(Set(first + details.entries.map(\.id)).count == 3)
    }
}
