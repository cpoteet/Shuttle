import AppKit
import Foundation
import ShuttleCore
import SwiftUI
import Testing
@testable import ClaudeEngine
@testable import ShuttleUI

@MainActor
@Suite struct ActivityPanelSmokeTests {
    nonisolated private static let start = Date(timeIntervalSince1970: 1_800_000_000)
    private static let codexID = EngineID(rawValue: "codex")

    private static func started(_ id: String, _ kind: TaskKind, _ description: String, minutes: Double,
                                isBackground: Bool = true) -> EngineEvent {
        .taskStarted(TaskSnapshot(id: id, kind: kind, description: description, toolCallID: nil,
                                  startedAt: start.addingTimeInterval(minutes * 60), isBackground: isBackground))
    }

    private static func fullModel() -> SessionModel {
        let model = SessionModel(now: { start.addingTimeInterval(3_600) })
        model.apply(.sessionStarted(id: "s", model: nil))
        model.apply(.checklist(Checklist(items: [
            ChecklistItem(id: "1", title: "Read the spec", activeTitle: nil, status: .done, owner: nil, blockedBy: []),
            ChecklistItem(id: "2", title: "Write tests", activeTitle: "Writing tests", status: .active, owner: nil,
                          blockedBy: []),
            ChecklistItem(id: "3", title: "Build views", activeTitle: "Building views", status: .active, owner: nil,
                          blockedBy: []),
            ChecklistItem(id: "4", title: "Report", activeTitle: nil, status: .pending, owner: nil, blockedBy: ["3"]),
            ChecklistItem(id: "5", title: "Archive", activeTitle: nil, status: .other("parked"), owner: nil,
                          blockedBy: []),
        ], updatedAt: start)))
        for (id, kind, title, minutes) in [("f1", TaskKind.command, "swiftlint --strict", 1.0),
                                           ("f2", .subagent, "Explore: find stream decoder", 2),
                                           ("f3", .command, "scripts/build.sh", 3)] {
            model.apply(started(id, kind, title, minutes: minutes))
        }
        model.apply(.taskFinished(id: "f1", status: .failed, outputFile: nil, summary: nil))
        model.apply(.taskUpdated(id: "f2", status: .completed, endedAt: start.addingTimeInterval(10 * 60)))
        model.apply(.taskUpdated(id: "f3", status: .stopped, endedAt: start.addingTimeInterval(5 * 60)))
        model.apply(started("r1", .subagent, "Code reviewer", minutes: 4))
        model.apply(started("r2", .command, "swift test", minutes: 6))
        model.apply(.taskProgress(TaskProgress(id: "r1", activity: "reading FileDiffView.swift",
                                               output: .transcript(URL(fileURLWithPath: "/tmp/agent.jsonl")))))
        model.apply(.taskProgress(TaskProgress(id: "r2", activity: nil,
                                               output: .log(URL(fileURLWithPath: "/nonexistent/task.output")))))
        return model
    }

    private static let usage = AgentUsage(
        id: .claude, agentName: "Claude",
        usage: PlanUsage(planName: "Max", windows: [
            UsageWindow(key: "five_hour", title: "5-hour limit", fraction: 0.04,
                        resetsAt: start.addingTimeInterval(3_600), severity: .normal),
            UsageWindow(key: "seven_day", title: "Weekly · all models", fraction: 0.81,
                        resetsAt: start.addingTimeInterval(5 * 86_400), severity: .warning),
            UsageWindow(key: "seven_day_model", title: "Weekly · Fable", fraction: 0.97, resetsAt: nil,
                        severity: .critical),
        ], readAt: start, isComplete: true),
        pageURL: URL(string: "https://example.com/usage"))

    private static func host(_ model: SessionModel, usage: [AgentUsage], focused: String? = nil,
                             canStop: Bool = true, reportsTasks: Bool = true) -> NSHostingView<some View> {
        let panel = ActivityPanel(model: model, usage: usage, reportsBackgroundTasks: reportsTasks,
                                  canStop: canStop, focusedTaskID: .constant(focused),
                                  onStop: { _ in }, onOpen: { _ in }, onClose: {})
        let host = NSHostingView(rootView: panel.frame(height: 900))
        host.frame = CGRect(x: 0, y: 0, width: 312, height: 900)
        host.layoutSubtreeIfNeeded()
        #expect(host.fittingSize.width > 0)
        return host
    }

    @Test func planNameWithoutLimitsReadsAsNoReading() throws {
        var mapper = ClaudeEventMapper()
        let events = mapper.initialized(["account": ["subscriptionType": "max"]])
        let named = try #require(events.compactMap { event -> PlanUsage? in
            if case .planUsage(let usage) = event { usage } else { nil }
        }.first)
        let kept = named.merged(onto: nil)
        #expect(kept.planName == "Max")

        #expect(AgentUsageGroup.caption(for: kept, now: kept.readAt) == "No usage reading yet")
        #expect(AgentUsageGroup.caption(for: kept, now: kept.readAt.addingTimeInterval(3_600))
            == "No usage reading yet")
        #expect(AgentUsageGroup.caption(for: nil, now: Self.start) == "No usage reading yet")
        let read = try #require(Self.usage.usage)
        #expect(AgentUsageGroup.caption(for: read, now: read.readAt) == nil)
        _ = Self.host(SessionModel(), usage: [AgentUsage(id: .claude, agentName: "Claude", usage: kept, pageURL: nil)])
    }

    @Test func toolbarChipIsCalledActivity() {
        #expect(ActivityToolbarChip.accessibilityText(running: 0) == "Activity")
        #expect(ActivityToolbarChip.accessibilityText(running: 2) == "Activity, 2 running")
    }

    @Test func fullModelHosts() {
        let model = Self.fullModel()
        _ = Self.host(model, usage: [Self.usage])
        _ = Self.host(model, usage: [Self.usage, AgentUsage(id: Self.codexID, agentName: "Codex", usage: nil,
                                                            pageURL: nil)], focused: "f2")
    }

    @Test func panelWithoutStopHosts() {
        _ = Self.host(Self.fullModel(), usage: [Self.usage], canStop: false)
    }

    @Test func emptyModelHosts() {
        _ = Self.host(SessionModel(), usage: [])
        _ = Self.host(SessionModel(), usage: [AgentUsage(id: .claude, agentName: "Claude", usage: nil, pageURL: nil)])
    }

    @Test func emptyModelShowsNoTasksAndNoChecklist() {
        let model = SessionModel()
        let groups = ActivityTaskGroups(tasks: model.tasks)
        #expect(groups.running.isEmpty && groups.finished.isEmpty)
        #expect(!ChecklistSection.isShown(model.checklist))
        #expect(!ChecklistSection.isShown(Checklist(items: [], updatedAt: nil)))
        #expect(TaskSections.emptyMessage(groups, reportsTasks: true) == "Nothing running right now.")
        _ = Self.host(model, usage: [])
    }

    @Test func theRestingThreadsRunOutOneAfterAnother() {
        let rect = CGRect(x: 0, y: 0, width: 200, height: RestingThreads.height)
        func widths(out: Double, awaited: Double) -> [CGFloat] {
            let path = ThreadsLeft(out: out, awaited: awaited).path(in: rect)
            return (0..<5).map { thread in
                let top = CGFloat(thread) * (RestingThreads.line + RestingThreads.gap)
                let edges = [top + 0.1, top + RestingThreads.line - 0.1].map { y in
                    stride(from: 0.5, to: 200, by: 1).filter { path.contains(CGPoint(x: $0, y: y)) }.count
                }
                #expect(edges[0] == edges[1], "a thread is never cut lengthwise")
                return CGFloat(edges[0])
            }
        }
        #expect(widths(out: 0, awaited: 0) == [200, 200, 200, 200, 200])
        #expect(widths(out: 1, awaited: 0) == [0, 0, 0, 0, 0])
        #expect(widths(out: 0, awaited: 1) == [0, 0, 0, 0, 0])
        let leaving = widths(out: 0.4, awaited: 0)
        #expect(leaving == leaving.sorted() && leaving[0] < leaving[4], "\(leaving)")
    }

    @Test func fullModelShowsItsChecklistAndTasks() {
        let model = Self.fullModel()
        #expect(ChecklistSection.isShown(model.checklist))
        let groups = ActivityTaskGroups(tasks: model.tasks)
        #expect(groups.running.count == 2 && groups.finished.count == 3)
        #expect(TaskSections.emptyMessage(groups, reportsTasks: true) == nil)
    }

    @Test(arguments: [(TaskStatus.running, "In progress"), (.completed, "Not updated")])
    func aBackgroundTaskKeepsTheChecklistWorkingAfterTheTurn(task: TaskStatus, state: String) async throws {
        let model = SessionModel(now: { Self.start })
        let step = ChecklistItem(id: "1", title: "Build", activeTitle: "Building", status: .active, owner: nil,
                                 blockedBy: [])
        model.apply(.turnStarted(.user))
        model.apply(.checklist(Checklist(items: [step], updatedAt: Self.start)))
        model.apply(Self.started("t", .command, "make", minutes: 0))
        model.apply(.turnFinished(TurnUsage(inputTokens: 0, outputTokens: 0, cacheCreationTokens: 0,
                                            cacheReadTokens: 0, durationMs: nil, outcome: .completed)))
        if task != .running { model.apply(.taskFinished(id: "t", status: task, outputFile: nil, summary: nil)) }
        #expect(!model.isTurnRunning)
        let texts = try await AccessibilityText.read(in: Self.host(model, usage: [])) { $0.contains(state) }
        #expect(texts.contains(state), "\(texts)")
    }

    @Test func noBackgroundTasksLineWhenEngineDoesNotReport() {
        let empty = ActivityTaskGroups(tasks: [])
        #expect(TaskSections.emptyMessage(empty, reportsTasks: false)
            == "This agent doesn't report background tasks.")
        #expect(TaskSections.emptyMessage(ActivityTaskGroups(tasks: Self.fullModel().tasks), reportsTasks: false)
            == nil)
        _ = Self.host(SessionModel(), usage: [], reportsTasks: false)
    }

    private static func descriptor(_ id: String, reportsPlanUsage: Bool) -> EngineDescriptor {
        EngineDescriptor(
            id: EngineID(rawValue: id), displayName: id.capitalized, cliName: id,
            capabilities: EngineCapabilities(acceptsInputMidTurn: false, canInterrupt: false, canStopTasks: false,
                                             changesModelInPlace: false, changesEffortInPlace: false,
                                             canUndoFiles: false, permissionModes: [], supportsFastMode: false,
                                             attachmentKinds: [], addsFoldersInPlace: false,
                                             reportsPlanUsage: reportsPlanUsage),
            bundledCatalog: .empty, usagePageURL: URL(string: "https://example.com/\(id)"))
    }

    @Test func usageGroupHiddenWhenEngineDoesNotReport() throws {
        let reading = try #require(Self.usage.usage)
        let groups = AgentUsage.groups(
            for: [Self.descriptor("one", reportsPlanUsage: true), Self.descriptor("two", reportsPlanUsage: false),
                  Self.descriptor("three", reportsPlanUsage: true)],
            planUsage: [EngineID(rawValue: "one"): reading, EngineID(rawValue: "two"): reading])
        #expect(groups == [
            AgentUsage(id: EngineID(rawValue: "one"), agentName: "One", usage: reading,
                       pageURL: URL(string: "https://example.com/one")),
            AgentUsage(id: EngineID(rawValue: "three"), agentName: "Three", usage: nil,
                       pageURL: URL(string: "https://example.com/three")),
        ])
    }

    @Test func stopIsOfferedOnlyForTasksThatCanBeStopped() {
        let stoppable = TaskItem(id: "a", kind: .command, description: "", status: .running)
        let other = TaskItem(id: "b", kind: .subagent, description: "", status: .running, canStop: false)
        #expect(TaskSections.offersStop(stoppable, canStop: true))
        #expect(!TaskSections.offersStop(other, canStop: true))
        #expect(!TaskSections.offersStop(stoppable, canStop: false))
    }

    @Test func groupsAreNewestFirst() {
        let groups = ActivityTaskGroups(tasks: Self.fullModel().tasks)
        #expect(groups.running.map(\.id) == ["r2", "r1"])
        #expect(groups.finished.map(\.id) == ["f1", "f2", "f3"])
    }

    @Test func rowsWithoutDatesKeepTheirOrderNewestFirst() {
        let tasks = [TaskItem(id: "a", kind: .other, description: "", status: .running),
                     TaskItem(id: "b", kind: .other, description: "", status: .running),
                     TaskItem(id: "c", kind: .other, description: "", status: .ended),
                     TaskItem(id: "d", kind: .other, description: "", status: .ended)]
        let groups = ActivityTaskGroups(tasks: tasks)
        #expect(groups.running.map(\.id) == ["b", "a"])
        #expect(groups.finished.map(\.id) == ["d", "c"])
    }

    @Test func untitledTaskGetsANeutralTitle() {
        #expect(TaskTitle.of(TaskItem(id: "x", kind: .other, description: "", status: .running)) == "Task")
        #expect(TaskTitle.of(TaskItem(id: "y", kind: .command, description: "make", status: .running)) == "make")
    }
}
