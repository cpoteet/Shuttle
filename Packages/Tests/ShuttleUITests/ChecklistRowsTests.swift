import AppKit
import Foundation
import ShuttleCore
import SwiftUI
import Testing
@testable import ShuttleUI

@Suite struct ChecklistRowsTests {
    private static func item(_ id: Int, _ status: ChecklistStatus) -> ChecklistItem {
        ChecklistItem(id: "\(id)", title: "Step \(id)", activeTitle: "Doing step \(id)", status: status, owner: nil,
                      blockedBy: [])
    }

    private static func rows(_ statuses: [ChecklistStatus], isWorking: Bool) -> ChecklistRows {
        let items = statuses.enumerated().map { item($0.offset + 1, $0.element) }
        return ChecklistRows(Checklist(items: items, updatedAt: nil), isWorking: isWorking)
    }

    private static let halfway: [ChecklistStatus] = [.done, .done, .active, .pending, .pending]

    @Test func workingListShowsTheRunningStep() {
        let list = Self.rows(Self.halfway, isWorking: true)
        #expect(list.rows.map(\.mark) == [.done, .done, .running, .pending, .pending])
        #expect(list.rows.map(\.id) == ["1", "2", "3", "4", "5"])
        #expect(list.rows.map(\.title) == ["Step 1", "Step 2", "Doing step 3", "Step 4", "Step 5"])
        #expect(list.progress == "2 of 5")
        #expect(list.closingLine == nil)
    }

    @Test func aRunningStepWithoutItsOwnWordingKeepsItsTitle() {
        let item = ChecklistItem(id: "1", title: "Step 1", activeTitle: nil, status: .active, owner: nil, blockedBy: [])
        let list = ChecklistRows(Checklist(items: [item], updatedAt: nil), isWorking: true)
        #expect(list.rows == [ChecklistRows.Row(id: "1", title: "Step 1", mark: .running)])
    }

    @Test func stoppedListSaysWhatWasNotUpdated() {
        let list = Self.rows(Self.halfway, isWorking: false)
        #expect(list.rows.map(\.mark) == [.done, .done, .stalled, .pending, .pending])
        #expect(list.rows.dropFirst(2).first?.title == "Step 3")
        #expect(list.progress == "2 of 5")
        #expect(list.closingLine == "3 steps not updated")
    }

    @Test func oneOpenStepReadsAsSingular() {
        #expect(Self.rows([.done, .active], isWorking: false).closingLine == "1 step not updated")
    }

    @Test func stepsNeverStartedCountAsNotUpdated() {
        #expect(Self.rows([.pending, .pending], isWorking: false).closingLine == "2 steps not updated")
    }

    @Test func finishedListHasNoClosingLine() {
        let list = Self.rows([.done, .done], isWorking: false)
        #expect(list.progress == "2 of 2")
        #expect(list.closingLine == nil)
    }

    @Test func unknownStatusKeepsItsWordAndStaysOpen() {
        let list = Self.rows([.done, .other("parked")], isWorking: false)
        #expect(list.rows.last?.mark == .other("parked"))
        #expect(list.progress == "1 of 2")
        #expect(list.closingLine == "1 step not updated")
    }

    @Test(arguments: [true, false])
    func noOpenStepIsEverMarkedDone(isWorking: Bool) {
        let statuses: [ChecklistStatus] = [.pending, .active, .done, .other("done"), .other("completed")]
        let marks = Self.rows(statuses, isWorking: isWorking).rows.map(\.mark)
        #expect(marks.map { $0 == .done } == [false, false, true, false, false])
    }

    @Test func voiceOverNamesEachMark() {
        let marks: [ChecklistRows.Mark] = [.done, .running, .pending, .stalled, .other("parked")]
        #expect(marks.map(\.spoken) == ["Done", "In progress", "Not started", "Not updated", "parked"])
        #expect(ChecklistRows.Mark.other("").spoken == "Not started")
    }

    @MainActor @Test func voiceOverSaysAnUnknownStateOnce() async throws {
        let checklist = Checklist(items: [Self.item(1, .other("parked"))], updatedAt: nil)
        let host = NSHostingView(rootView: ChecklistSection(checklist: checklist, isWorking: true,
                                                            isCollapsed: .constant(false)).frame(width: 300))
        host.frame = CGRect(x: 0, y: 0, width: 300, height: 200)
        host.layoutSubtreeIfNeeded()
        let texts = try await AccessibilityText.read(in: host) { $0.contains("parked") }
        #expect(texts.contains("Step 1"), "\(texts)")
        #expect(texts.filter { $0.contains("parked") } == ["parked"], "\(texts)")
    }
}
