import Foundation
import ShuttleCore
import Testing
@testable import ClaudeEngine

@Suite struct ClaudeChecklistToolTests {
    private static let three: JSONValue = ["items": [["title": "One", "status": "in_progress"],
                                                     ["title": "Two", "status": "pending"],
                                                     ["title": "Three", "status": "pending"]]]

    private static func used(_ input: JSONValue, id: String = "t", parent: String? = nil) throws -> Data {
        try line(["type": "assistant", "parent_tool_use_id": parent.map(JSONValue.string) ?? .null,
                  "message": ["id": .string("m-" + id), "role": "assistant", "content": [
                      ["type": "tool_use", "id": .string(id), "name": "mcp__shuttle__update_checklist", "input": input],
                  ]]])
    }

    private static func result(isError: Bool = false) throws -> Data {
        try line(["type": "result", "subtype": isError ? "error_during_execution" : "success",
                  "is_error": .bool(isError), "usage": [:]])
    }

    private static func line(_ value: JSONValue) throws -> Data { try JSONEncoder().encode(value) }

    private static func statuses(_ events: [EngineEvent]) -> [ChecklistStatus]? {
        events.compactMap { if case .checklist(let list) = $0 { list.items.map(\.status) } else { nil } }.last
    }

    // MARK: - Reading a call

    @Test func theWholeListIsRead() {
        let change = ClaudeChecklistTool.change(["items": [
            ["title": " One ", "status": "completed"], ["title": "", "status": "pending"], ["status": "pending"],
            ["title": "Two", "status": "in_progress"], ["title": "Three", "status": "later"], ["title": "Four"],
        ]])
        guard case .replace(let items)? = change else { return #expect(Bool(false), "\(String(describing: change))") }
        #expect(items.map(\.title) == ["One", "Two", "Three", "Four"])
        #expect(items.map(\.status) == [.done, .active, .pending, .pending])
        #expect(items.map(\.id) == ["1", "2", "3", "4"])
    }

    @Test(arguments: [nil, [:], ["items": "all"], ["start": "2"], ["start": 1.5]] as [JSONValue?])
    func anythingElseIsNoChange(arguments: JSONValue?) {
        #expect(ClaudeChecklistTool.change(arguments) == nil)
    }

    // MARK: - Live

    @Test func startingAStepCompletesTheOnesBefore() throws {
        var mapper = ClaudeEventMapper()
        #expect(Self.statuses(mapper.map(line: try Self.used(Self.three))) == [.active, .pending, .pending])
        #expect(Self.statuses(mapper.map(line: try Self.used(["start": 3]))) == [.done, .done, .active])
        #expect(Self.statuses(mapper.map(line: try Self.used(["start": 3]))) == nil)
        #expect(Self.statuses(mapper.map(line: try Self.used(["start": 5]))) == nil)
        #expect(Self.statuses(mapper.map(line: try Self.used(["start": 4]))) == [.done, .done, .done])
    }

    @Test func aCallIsNoRowOfItsOwn() throws {
        var mapper = ClaudeEventMapper()
        let call = mapper.map(line: try Self.used(Self.three)).compactMap {
            if case .toolCall(let call) = $0 { call } else { nil }
        }
        #expect(call.map(\.kind) == [.checklist])
    }

    @Test func aSubagentsCallChangesNothingAndIsTurnedDown() throws {
        var mapper = ClaudeEventMapper()
        _ = mapper.map(line: try Self.used(Self.three))
        #expect(mapper.map(line: try Self.used(["start": 2], id: "sub", parent: "agent")).isEmpty)
        #expect(mapper.checklistAnswer(to: ["start": 2], call: "sub").isError)
        #expect(!mapper.checklistAnswer(to: ["start": 2], call: "own").isError)
    }

    /// As after a reopen: the agent is told to send the list again.
    @Test func aStepOfNoListAsksForTheList() {
        let answer = ClaudeEventMapper().checklistAnswer(to: ["start": 2], call: "t")
        #expect(!answer.isError && answer.text.contains("whole list as items"))
    }

    @Test func aTurnThatEndsWellChecksOffTheLastStepFirst() throws {
        var mapper = ClaudeEventMapper()
        _ = mapper.map(line: try Self.used(Self.three))
        _ = mapper.map(line: try Self.used(["start": 3]))
        let events = mapper.map(line: try Self.result())
        let list = try #require(events.firstIndex { if case .checklist = $0 { true } else { false } })
        let end = try #require(events.firstIndex { if case .turnFinished = $0 { true } else { false } })
        #expect(list < end && Self.statuses(events) == [.done, .done, .done])
    }

    @Test func severalStepsInProgressAreCheckedOffTogether() throws {
        var mapper = ClaudeEventMapper()
        _ = mapper.map(line: try Self.used(["items": [["title": "One", "status": "in_progress"],
                                                      ["title": "Two", "status": "in_progress"]]]))
        #expect(Self.statuses(mapper.map(line: try Self.result())) == [.done, .done])
    }

    @Test func aTurnThatStopsShortLeavesTheListAsItIs() throws {
        var early = ClaudeEventMapper()
        _ = early.map(line: try Self.used(Self.three))
        #expect(Self.statuses(early.map(line: try Self.result())) == nil, "steps still wait")

        var failed = ClaudeEventMapper()
        _ = failed.map(line: try Self.used(Self.three))
        _ = failed.map(line: try Self.used(["start": 3]))
        #expect(Self.statuses(failed.map(line: try Self.result(isError: true))) == nil)
    }

    @Test func whatAStoppedTurnLeftIsNotCheckedOffByALaterOne() throws {
        var mapper = ClaudeEventMapper()
        _ = mapper.map(line: try Self.used(Self.three))
        _ = mapper.map(line: try Self.used(["start": 3]))
        _ = mapper.map(line: try Self.result(isError: true))
        #expect(Self.statuses(mapper.map(line: try Self.result())) == nil)
        #expect(Self.statuses(mapper.map(line: try Self.used(["start": 2]))) == [.done, .active, .pending])
        #expect(Self.statuses(mapper.map(line: try Self.used(["start": 3]))) == [.done, .done, .active])
        #expect(Self.statuses(mapper.map(line: try Self.result())) == [.done, .done, .done])
    }

    @Test func theLastStepWaitsForBackgroundWork() throws {
        var mapper = ClaudeEventMapper()
        _ = mapper.map(line: try Self.used(Self.three))
        _ = mapper.map(line: try Self.used(["start": 3]))
        func running(_ tasks: JSONValue) throws -> Data {
            try Self.line(["type": "system", "subtype": "background_tasks_changed", "tasks": tasks])
        }
        _ = mapper.map(line: try running([["task_id": "b1", "task_type": "local_bash", "description": "tests"]]))
        #expect(Self.statuses(mapper.map(line: try Self.result())) == nil)
        _ = mapper.map(line: try running([]))
        #expect(Self.statuses(mapper.map(line: try Self.result())) == [.done, .done, .done])
    }

    // MARK: - From history

    private static func saved(_ input: JSONValue, id: String, at time: String, name: String = "mcp__shuttle__update_checklist")
        throws -> Data {
        try line(["type": "assistant", "uuid": .string(UUID().uuidString.lowercased()), "isSidechain": false,
                  "timestamp": .string(time), "message": ["id": .string("m-" + id), "role": "assistant", "content": [
                      ["type": "tool_use", "id": .string(id), "name": .string(name), "input": input],
                  ]]])
    }

    private static func said(_ text: String, at time: String) throws -> Data {
        try line(["type": "user", "uuid": .string(UUID().uuidString.lowercased()), "isSidechain": false,
                  "timestamp": .string(time), "message": ["role": "user", "content": .string(text)]])
    }

    private static func replied(_ text: String, at time: String, model: String = "claude-opus-5-6") throws -> Data {
        try line(["type": "assistant", "uuid": .string(UUID().uuidString.lowercased()), "isSidechain": false,
                  "timestamp": .string(time), "message": [
                      "id": .string("r-" + time), "role": "assistant", "model": .string(model),
                      "stop_reason": .string(model == "<synthetic>" ? "stop_sequence" : "end_turn"),
                      "content": [["type": "text", "text": .string(text)]],
                  ]])
    }

    private static func list(_ lines: [Data], stored: Checklist? = nil) throws -> Checklist {
        let data = Data(lines.joined(separator: [0x0A]))
        let lists = ClaudeHistoryReader.entries(from: data, storedChecklist: stored).compactMap {
            if case .event(.checklist(let list)) = $0 { list } else { nil }
        }
        try #require(lists.count == 1)
        return lists[0]
    }

    @Test func historyEndsWithTheListAsItWasLeft() throws {
        let finished = try Self.list([
            Self.said("go", at: "2026-12-31T10:00:00.000Z"), Self.saved(Self.three, id: "a", at: "2026-12-31T10:00:01.000Z"),
            Self.saved(["start": 3], id: "b", at: "2026-12-31T10:00:02.000Z"),
            Self.replied("Done.", at: "2026-12-31T10:00:03.000Z"),
        ])
        #expect(finished.items.map(\.status) == [.done, .done, .done])
        let open = try Self.list([
            Self.said("go", at: "2026-12-31T10:00:00.000Z"), Self.saved(Self.three, id: "a", at: "2026-12-31T10:00:01.000Z"),
            Self.saved(["start": 2], id: "b", at: "2026-12-31T10:00:02.000Z"),
            Self.replied("Which one?", at: "2026-12-31T10:00:03.000Z"),
        ])
        #expect(open.items.map(\.status) == [.done, .active, .pending])
    }

    /// The app was quit during the last step, or the CLI wrote an error in place of the reply.
    @Test(arguments: [false, true])
    func aTurnWithoutAReplyLeavesItsLastStepOpen(hasError: Bool) throws {
        var lines = try [
            Self.said("go", at: "2026-12-31T10:00:00.000Z"), Self.saved(Self.three, id: "a", at: "2026-12-31T10:00:01.000Z"),
            Self.saved(["start": 3], id: "b", at: "2026-12-31T10:00:02.000Z"),
        ]
        if hasError {
            lines.append(try Self.replied("API Error", at: "2026-12-31T10:00:03.000Z", model: "<synthetic>"))
        }
        #expect(try Self.list(lines).items.map(\.status) == [.done, .done, .active])
        lines += try [Self.said("What time is it?", at: "2026-12-31T11:00:00.000Z"),
                      Self.replied("Eleven.", at: "2026-12-31T11:00:01.000Z")]
        #expect(try Self.list(lines).items.map(\.status) == [.done, .done, .active])
    }

    @Test func theLaterOfTwoListsWins() throws {
        let lines = [try Self.said("go", at: "2026-12-31T10:00:00.000Z"),
                     try Self.saved(Self.three, id: "a", at: "2026-12-31T10:00:01.000Z")]
        func stored(_ time: String) -> Checklist {
            Checklist(items: [ChecklistItem(id: "1", title: "Old", activeTitle: nil, status: .done, owner: nil,
                                            blockedBy: [])], updatedAt: WireTimestamp.parse(time))
        }
        #expect(try Self.list(lines, stored: stored("2026-12-20T10:00:00.000Z")).items.count == 3)
        #expect(try Self.list(lines, stored: stored("2027-01-02T10:00:00.000Z")).items.map(\.title) == ["Old"])
    }
}
