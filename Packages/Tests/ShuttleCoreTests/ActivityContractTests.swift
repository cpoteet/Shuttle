import Foundation
import Testing
import ShuttleCore

struct ActivityContractTests {
    private static let earlier = Date(timeIntervalSince1970: 1_000)
    private static let later = Date(timeIntervalSince1970: 2_000)

    private static func window(_ key: String, _ fraction: Double) -> UsageWindow {
        UsageWindow(key: key, title: key, fraction: fraction, resetsAt: nil, severity: .normal)
    }

    private static let older = PlanUsage(
        planName: "Max",
        windows: [window("session", 0.1), window("weekly_all", 0.2), window("weekly_scoped:fable", 0.3)],
        readAt: earlier, isComplete: true)

    @Test func partialPlanUsageKeepsMissingWindows() {
        let partial = PlanUsage(planName: nil, windows: [Self.window("session", 0.8), Self.window("weekly_all", 0.25)],
                                readAt: Self.later, isComplete: false)
        let merged = partial.merged(onto: Self.older)
        #expect(merged.windows.map(\.key) == ["session", "weekly_all", "weekly_scoped:fable"])
        #expect(merged.windows.map(\.fraction) == [0.8, 0.25, 0.3])
        #expect(merged.planName == "Max")
        #expect(merged.readAt == Self.later)
    }

    @Test func partialPlanUsageAppendsNewKeys() {
        let partial = PlanUsage(planName: "Pro", windows: [Self.window("extra", 0.5)], readAt: Self.later,
                                isComplete: false)
        let merged = partial.merged(onto: Self.older)
        #expect(merged.windows.map(\.key) == ["session", "weekly_all", "weekly_scoped:fable", "extra"])
        #expect(merged.planName == "Pro")
    }

    @Test func partialPlanUsageWithoutWindowsKeepsOlderReadAt() {
        let nameOnly = PlanUsage(planName: "Pro", windows: [], readAt: Self.later, isComplete: false)
        let merged = nameOnly.merged(onto: Self.older)
        #expect(merged.windows == Self.older.windows)
        #expect(merged.planName == "Pro")
        #expect(merged.readAt == Self.earlier)
    }

    @Test func completePlanUsageReplaces() {
        let complete = PlanUsage(planName: nil, windows: [Self.window("session", 0.8), Self.window("weekly_all", 0.25)],
                                 readAt: Self.later, isComplete: true)
        #expect(complete.merged(onto: Self.older) == complete)
        let partial = PlanUsage(planName: nil, windows: [Self.window("session", 0.8)], readAt: Self.later,
                                isComplete: false)
        #expect(partial.merged(onto: nil) == partial)
    }

    @Test func taskItemRoundTripsThroughJSON() throws {
        let log = URL(fileURLWithPath: "/tmp/task.output")
        let transcript = URL(fileURLWithPath: "/tmp/agent.jsonl")
        let statuses: [TaskStatus] = [.running, .completed, .failed, .stopped, .ended]
        let tasks = statuses.enumerated().map { index, status in
            TaskItem(id: "t\(index)", kind: index.isMultiple(of: 2) ? .command : .subagent,
                     description: "task \(index)", status: status, toolCallID: "call-\(index)",
                     startedAt: Self.earlier, endedAt: status == .running ? nil : Self.later,
                     outputFile: "/tmp/out\(index)", summary: "done", isBackground: index != 1,
                     activity: index == 1 ? "Reading a.swift" : nil,
                     output: index.isMultiple(of: 2) ? .log(log) : .transcript(transcript))
        } + [TaskItem(id: "bare", kind: .other, description: "", status: .running)]
        let data = try JSONEncoder().encode(tasks)
        #expect(try JSONDecoder().decode([TaskItem].self, from: data) == tasks)
    }

    @MainActor @Test func aRowKeepsWhetherItsTaskCanBeStopped() throws {
        let model = SessionModel()
        model.apply(.taskStarted(TaskSnapshot(id: "t1", kind: .subagent, description: "", toolCallID: nil,
                                              startedAt: nil, canStop: false)))
        model.apply(.taskStarted(TaskSnapshot(id: "t2", kind: .command, description: "", toolCallID: nil,
                                              startedAt: nil)))
        #expect(model.tasks.map(\.canStop) == [false, true])
        let saved = try JSONDecoder().decode([TaskItem].self, from: JSONEncoder().encode(model.tasks))
        #expect(saved == model.tasks)
        let older = try JSONDecoder().decode(TaskItem.self, from: Data(#"{"id": "t3"}"#.utf8))
        #expect(older.canStop)
        model.apply(.taskStarted(TaskSnapshot(id: "t1", kind: .subagent, description: "", toolCallID: nil,
                                              startedAt: nil)))
        #expect(model.tasks[0].canStop)
    }

    @Test @MainActor func aSubagentsModelComesWithTheStartOrLater() throws {
        let model = SessionModel()
        model.apply(.taskStarted(TaskSnapshot(id: "t1", kind: .subagent, description: "", toolCallID: nil,
                                              startedAt: nil, model: "one")))
        model.apply(.runningTasks([TaskSnapshot(id: "t1", kind: .subagent, description: "", toolCallID: nil,
                                                startedAt: nil)]))
        model.apply(.taskProgress(TaskProgress(id: "t1", activity: "Reading", output: nil)))
        #expect(model.tasks[0].model == "one")
        model.apply(.taskProgress(TaskProgress(id: "t1", activity: nil, output: nil, model: "two")))
        #expect(model.tasks[0].model == "two" && model.tasks[0].activity == "Reading")
        #expect(try JSONDecoder().decode([TaskItem].self, from: JSONEncoder().encode(model.tasks)) == model.tasks)
    }

    @Test func taskItemDecodesTheSavedFormat() throws {
        let json = #"""
        [
          {"id": "t1", "kind": "command", "description": "npm test", "status": "running", "toolCallID": "call-1",
           "startedAt": 1000, "endedAt": 2000, "outputFile": "/tmp/out1", "summary": "done", "isBackground": true,
           "activity": "Reading a.swift", "output": {"log": {"_0": "file:///tmp/task.output"}}},
          {"id": "t2", "kind": "subagent", "description": "review", "status": "completed", "isBackground": false,
           "output": {"transcript": {"_0": "file:///tmp/agent.jsonl"}}},
          {"id": "t3", "kind": "other", "description": "", "status": "failed"},
          {"id": "t4", "kind": "command", "description": "", "status": "stopped"},
          {"id": "t5", "kind": "command", "description": "", "status": "ended"}
        ]
        """#
        let tasks = try JSONDecoder().decode([TaskItem].self, from: Data(json.utf8))
        #expect(tasks[0] == TaskItem(
            id: "t1", kind: .command, description: "npm test", status: .running, toolCallID: "call-1",
            startedAt: Date(timeIntervalSinceReferenceDate: 1000), endedAt: Date(timeIntervalSinceReferenceDate: 2000),
            outputFile: "/tmp/out1", summary: "done", isBackground: true, activity: "Reading a.swift",
            output: .log(URL(fileURLWithPath: "/tmp/task.output"))))
        #expect(tasks[1] == TaskItem(id: "t2", kind: .subagent, description: "review", status: .completed,
                                     isBackground: false, output: .transcript(URL(fileURLWithPath: "/tmp/agent.jsonl"))))
        #expect(tasks.map(\.status) == [.running, .completed, .failed, .stopped, .ended])
        #expect(tasks.map(\.kind) == [.command, .subagent, .other, .command, .command])

        let encoded = try JSONEncoder().encode(tasks[0])
        let object = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(object["kind"] as? String == "command")
        #expect(object["status"] as? String == "running")
        let output = try #require(object["output"] as? [String: Any])
        let log = try #require(output["log"] as? [String: Any])
        #expect(log["_0"] as? String == "file:///tmp/task.output")
    }

    @Test func taskItemDecodesOlderAndOddObjects() throws {
        let json = #"""
        [
          {"id": "old", "kind": "command", "description": "sleep 5", "status": "completed", "outputFile": "/tmp/o"},
          {"id": "odd", "kind": "daemon", "status": "paused", "output": {"socket": {"_0": "x"}}},
          {"id": "bare"}
        ]
        """#
        let tasks = try JSONDecoder().decode([TaskItem].self, from: Data(json.utf8))
        #expect(tasks[0] == TaskItem(id: "old", kind: .command, description: "sleep 5", status: .completed,
                                     outputFile: "/tmp/o"))
        #expect(tasks[1] == TaskItem(id: "odd", kind: .other, description: "", status: .ended))
        #expect(tasks[2] == TaskItem(id: "bare", kind: .other, description: "", status: .ended))
    }
}
