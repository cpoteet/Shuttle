import Foundation
import ShuttleCore
import Testing
@testable import ClaudeEngine

/// Which task work becomes an Activity panel row, and the activity and output each row gets.
@MainActor @Suite struct TaskEventTests {
    private static let projectsRoot = URL(fileURLWithPath: "/nonexistent/shuttle-tests/projects", isDirectory: true)
    private static let folder = URL(fileURLWithPath: "/nonexistent/shuttle-tests/p5-agent-fg", isDirectory: true)

    private func replay(_ lines: [Data], mapper: ClaudeEventMapper = ClaudeEventMapper()) -> [EngineEvent] {
        var mapper = mapper
        var events = mapper.userMessageSent(id: UUID().uuidString.lowercased())
        for line in lines { events += mapper.map(line: line) }
        return events
    }

    private func replay(_ fixture: String, mapper: ClaudeEventMapper = ClaudeEventMapper()) throws -> [EngineEvent] {
        replay(try FixtureLine.lines(fixture), mapper: mapper)
    }

    private func mapperWithProjects() -> ClaudeEventMapper {
        ClaudeEventMapper(projectDirectory: ClaudeProjectDirectory.projectDirectory(for: Self.folder,
                                                                                    root: Self.projectsRoot))
    }

    /// Every task event that names `id`, including list entries.
    private func mentions(_ id: String, in events: [EngineEvent]) -> [EngineEvent] {
        events.filter { event in
            switch event {
            case let .taskStarted(task): task.id == id
            case let .taskUpdated(taskID, _, _): taskID == id
            case let .taskFinished(taskID, _, _, _): taskID == id
            case let .taskProgress(progress): progress.id == id
            case let .runningTasks(tasks): tasks.contains { $0.id == id }
            default: false
            }
        }
    }

    private func started(_ id: String, in events: [EngineEvent]) -> (index: Int, task: TaskSnapshot)? {
        for (index, event) in events.enumerated() {
            if case let .taskStarted(task) = event, task.id == id { return (index, task) }
        }
        return nil
    }

    private func progress(_ id: String, in events: [EngineEvent]) -> [(index: Int, progress: TaskProgress)] {
        events.enumerated().compactMap { index, event in
            if case let .taskProgress(progress) = event, progress.id == id { (index, progress) } else { nil }
        }
    }

    private func rows(after events: [EngineEvent]) -> [TaskItem] {
        let model = SessionModel(now: { Date(timeIntervalSince1970: 0) })
        events.forEach(model.apply)
        return model.tasks
    }

    /// The fixture really has task lines for `id`, so an empty result means they were dropped.
    private func expectTaskLines(_ fixture: String, _ id: String) throws {
        let count = try FixtureLine.lines(fixture).filter { line in
            let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any]
            return object?["type"] as? String == "system" && object?["task_id"] as? String == id
        }.count
        #expect(count > 0, "\(fixture) has no task lines for \(id)")
    }

    // MARK: - Models

    @Test(arguments: ["claude-background-subagent", "claude-foreground-subagent", "claude-stop-task-agent",
                      "claude-p5-stop-foreground-agent", "claude-p5-subagent-nested-background-bash"])
    func aSubagentsModelIsReportedOnce(_ fixture: String) throws {
        let events = try replay(fixture)
        let models = events.compactMap { if case .taskProgress(let progress) = $0 { progress.model } else { nil } }
        #expect(models == ["claude-haiku-5-5"])
        #expect(rows(after: events).filter { $0.kind == .subagent }.map(\.model) == ["claude-haiku-5-5"])
    }

    @Test func aBackgroundSubagentsModelComesWithItsLaunch() throws {
        let lines = try FixtureLine.lines("claude-background-subagent")
        #expect(rows(after: replay(Array(lines.prefix(9)))).map(\.model) == ["claude-haiku-5-5"])
    }

    @Test func theModelThatRunsWinsAndAStandInDoesNot() throws {
        func said(by model: String) -> Data {
            Data((#"{"type":"assistant","parent_tool_use_id":"t1","message":{"id":"m","model":"\#(model)","#
                + #""content":[{"type":"text","text":"Hi"}]}}"#).utf8)
        }
        let start = Data((#"{"type":"system","subtype":"task_started","task_id":"a1","tool_use_id":"t1","#
            + #""description":"Look","task_type":"local_agent","is_backgrounded":true}"#).utf8)
        let events = replay([start, said(by: "claude-opus-5-6"), said(by: "<synthetic>"), said(by: "claude-opus-5-6"),
                             said(by: "claude-sonnet-5-6")])
        #expect(progress("a1", in: events).compactMap(\.progress.model) == ["claude-opus-5-6", "claude-sonnet-5-6"])
        #expect(rows(after: events).first?.model == "claude-sonnet-5-6")
    }

    // MARK: - Rows

    @Test func foregroundCommandEventsEmitNothing() throws {
        let fixture = "claude-p5-stop-foreground-bash"
        let events = try replay(fixture)
        for id in ["bw97hxekm", "blbj2wz7g"] {
            try expectTaskLines(fixture, id)
            #expect(mentions(id, in: events).isEmpty, "\(id): \(mentions(id, in: events))")
        }
        #expect(rows(after: events).isEmpty)
    }

    @Test func subagentOwnedTaskEventsEmitNothing() throws {
        let cases: [(fixture: String, agent: String, nested: String)] = [
            ("claude-background-subagent", "a3073974658e1f7fb", "blrnvbw1g"),
            ("claude-p5-subagent-nested-background-bash", "a350087996c260dab", "bisa0bz9l"),
            ("claude-p5-foreground-subagent-activity", "a0d9d6c3bbaff3237", "bv2lako15"),
            ("claude-p5-background-subagent-activity", "aca4cb144cfdd510a", "buxiv0yos"),
            ("claude-p5-stop-foreground-agent", "af4fbcf86cbc3cb8f", "bn95rgdki"),
            ("claude-foreground-subagent-with-background-bash", "ab7839a84dfee6b61", "b1m60lj8l"),
        ]
        for (fixture, agent, nested) in cases {
            try expectTaskLines(fixture, nested)
            let events = try replay(fixture)
            #expect(mentions(nested, in: events).isEmpty, "\(fixture): \(mentions(nested, in: events))")
            #expect(started(agent, in: events) != nil, "\(fixture): the agent lost its row")
            #expect(!rows(after: events).contains { $0.id == nested }, "\(fixture)")
        }
    }

    @Test func nestedBackgroundCommandIsLeftOutOfEveryList() throws {
        let events = try replay("claude-p5-subagent-nested-background-bash")
        let lists = events.compactMap { if case let .runningTasks(tasks) = $0 { tasks.map(\.id) } else { nil } }
        #expect(lists == [[], []])
        #expect(rows(after: events).map(\.id) == ["a350087996c260dab"])
        #expect(rows(after: events).first?.status == .completed)
    }

    @Test func backgroundWorkIsBackgroundAndMissingFlagCountsAsBackground() throws {
        let events = try replay("claude-p5-background-bash-output")
        #expect(started("biqpdrf29", in: events)?.task.isBackground == true)

        var line = try FixtureLine.object(type: "system", subtype: "task_started",
                                          fixture: "claude-p5-background-bash-output")
        line.removeValue(forKey: "is_backgrounded")
        line["task_type"] = "local_bash"
        let unflagged = replay([try FixtureLine.data(line)])
        #expect(started("biqpdrf29", in: unflagged)?.task.isBackground == true)
    }

    @Test func foregroundSubagentIsAForegroundRow() throws {
        let agent = "a0d9d6c3bbaff3237"
        let sessionID = "3d611856-b559-426d-b857-252788176ef5"
        let events = try replay("claude-p5-foreground-subagent-activity", mapper: mapperWithProjects())
        let start = try #require(started(agent, in: events))
        #expect(start.task.isBackground == false)
        #expect(start.task.kind == .subagent)

        let updates = progress(agent, in: events)
        #expect(updates.allSatisfy { $0.index > start.index })
        #expect(updates.compactMap(\.progress.activity) == [
            "Reading Sources/FileDiffView.swift",
            "Reading Sources/ActivityPanel.swift",
            "Running Wait 4 seconds then list Sources directory",
            "Searching for TODO",
            "Running Search Swift files for TODO comments",
        ])
        let expected = Self.projectsRoot
            .appendingPathComponent(ClaudeProjectDirectory.candidateName(for: Self.folder), isDirectory: true)
            .appendingPathComponent(sessionID, isDirectory: true)
            .appendingPathComponent("subagents", isDirectory: true)
            .appendingPathComponent("agent-\(agent).jsonl")
        #expect(updates.compactMap(\.progress.output).first == .transcript(expected))
        #expect(expected.path.hasPrefix(Self.projectsRoot.path))
        #expect(expected.path.hasSuffix("/\(sessionID)/subagents/agent-\(agent).jsonl"))

        let row = try #require(rows(after: events).first { $0.id == agent })
        #expect(row.isBackground == false)
        #expect(row.activity == "Running Search Swift files for TODO comments")
    }

    @Test func progressBeforeTaskStartedWaitsForIt() throws {
        let fixture = "claude-p5-background-subagent-activity"
        let agent = "aca4cb144cfdd510a"
        let startLine = try FixtureLine.object(type: "system", subtype: "task_started", fixture: fixture)
        let firstProgress = try FixtureLine.object(type: "system", subtype: "task_progress", fixture: fixture)
        let secondProgress = try FixtureLine.object(type: "system", subtype: "task_progress", nth: 1, fixture: fixture)
        let events = replay(try [firstProgress, secondProgress, startLine].map(FixtureLine.data))
        let start = try #require(started(agent, in: events))
        let updates = progress(agent, in: events)
        #expect(updates.allSatisfy { $0.index > start.index })
        #expect(updates.last?.progress.activity == "Reading Sources/ActivityPanel.swift")
        #expect(rows(after: events).first?.activity == "Reading Sources/ActivityPanel.swift")
    }

    // MARK: - Output

    @Test func backgroundCommandGetsLogOutput() throws {
        let fixture = "claude-p5-background-bash-output"
        let task = "biqpdrf29"
        let path = "/private/tmp/claude-502/-Users-me-Documents-Claude-Shuttle--superpowers-spikes-runs-p5-bgbash/"
            + "27bdafcf-dfe1-429c-9e5c-d363d0274415/tasks/biqpdrf29.output"
        let events = try replay(fixture)
        let start = try #require(started(task, in: events))
        let outputs = progress(task, in: events).filter { $0.progress.output != nil }
        #expect(outputs.map(\.progress.output) == [.log(URL(fileURLWithPath: path))])
        #expect(outputs.allSatisfy { $0.index > start.index })
        #expect(rows(after: events).first { $0.id == task }?.output == .log(URL(fileURLWithPath: path)))
    }

    @Test func outputPathBeforeTaskStartedWaitsForIt() throws {
        let fixture = "claude-p5-background-bash-output"
        var lines = try FixtureLine.lines(fixture)
        func index(_ marker: String) -> Int? {
            lines.firstIndex { String(decoding: $0, as: UTF8.self).contains(marker) }
        }
        let startLine = lines.remove(at: try #require(index(#""subtype":"task_started""#)))
        lines.insert(startLine, at: try #require(index("backgroundOutputPath")) + 1)

        let events = replay(lines)
        let start = try #require(started("biqpdrf29", in: events))
        let outputs = progress("biqpdrf29", in: events).filter { $0.progress.output != nil }
        #expect(outputs.count == 1)
        #expect(outputs.allSatisfy { $0.index > start.index })
    }

    @Test func notificationOutputFileFillsAMissingOutput() throws {
        let agent = "a0d9d6c3bbaff3237"
        let path = "/private/tmp/claude-502/-Users-me-Documents-Claude-Shuttle--superpowers-spikes-runs-p5-agent-fg/"
            + "3d611856-b559-426d-b857-252788176ef5/tasks/a0d9d6c3bbaff3237.output"
        let events = try replay("claude-p5-foreground-subagent-activity")
        let outputs = progress(agent, in: events).filter { $0.progress.output != nil }
        #expect(outputs.map(\.progress.output) == [.transcript(URL(fileURLWithPath: path))])
        let finished = try #require(events.firstIndex {
            if case .taskFinished(agent, _, _, _) = $0 { true } else { false }
        })
        #expect(outputs.allSatisfy { $0.index < finished })
    }

    @Test func knownLogIsNotReplacedByTheNotification() throws {
        let bash = try replay("claude-p5-background-bash-output")
        #expect(progress("biqpdrf29", in: bash).filter { $0.progress.output != nil }.count == 1)
    }

    @Test func notificationOutputFileReplacesAComputedTranscript() throws {
        let agent = "a0d9d6c3bbaff3237"
        let computed = ClaudeProjectDirectory.projectDirectory(for: Self.folder, root: Self.projectsRoot)
            .appendingPathComponent("3d611856-b559-426d-b857-252788176ef5/subagents/agent-\(agent).jsonl")
        let file = "/private/tmp/claude-502/-Users-me-Documents-Claude-Shuttle--superpowers-spikes-runs-p5-agent-fg/"
            + "3d611856-b559-426d-b857-252788176ef5/tasks/a0d9d6c3bbaff3237.output"
        let events = try replay("claude-p5-foreground-subagent-activity", mapper: mapperWithProjects())
        let outputs = progress(agent, in: events).filter { $0.progress.output != nil }
        #expect(outputs.map(\.progress.output) == [.transcript(computed), .transcript(URL(fileURLWithPath: file))])
        let finished = try #require(events.firstIndex {
            if case .taskFinished(agent, _, _, _) = $0 { true } else { false }
        })
        #expect(outputs.allSatisfy { $0.index < finished })
        #expect(rows(after: events).first { $0.id == agent }?.output == .transcript(URL(fileURLWithPath: file)))
    }

    @Test func notificationLinkIsFollowedToTheTranscript() throws {
        let agent = "a0d9d6c3bbaff3237"
        let sessionID = "3d611856-b559-426d-b857-252788176ef5"
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("shuttle-link-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let projects = root.appendingPathComponent("projects", isDirectory: true)
        let candidate = ClaudeProjectDirectory.candidateName(for: Self.folder)
        func transcript(in folderName: String) throws -> URL {
            let subagents = projects.appendingPathComponent("\(folderName)/\(sessionID)/subagents", isDirectory: true)
            try FileManager.default.createDirectory(at: subagents, withIntermediateDirectories: true)
            let file = subagents.appendingPathComponent("agent-\(agent).jsonl")
            try Data("{}\n".utf8).write(to: file)
            return file
        }
        let suffixed = try transcript(in: candidate + ".2")
        let computed = try transcript(in: candidate)
        let tasks = root.appendingPathComponent("tasks", isDirectory: true)
        try FileManager.default.createDirectory(at: tasks, withIntermediateDirectories: true)

        func replayLinked(to target: URL) throws -> [EngineEvent] {
            let link = tasks.appendingPathComponent("\(UUID().uuidString).output")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
            let lines = try FixtureLine.lines("claude-p5-foreground-subagent-activity").map { line -> Data in
                guard var object = try JSONSerialization.jsonObject(with: line) as? [String: Any],
                      object["subtype"] as? String == "task_notification", object["task_id"] as? String == agent
                else { return line }
                object["output_file"] = link.path
                return try FixtureLine.data(object)
            }
            return replay(lines, mapper: ClaudeEventMapper(projectDirectory: projects
                .appendingPathComponent(candidate, isDirectory: true)))
        }

        let moved = try replayLinked(to: suffixed)
        #expect(progress(agent, in: moved).compactMap(\.progress.output)
            == [.transcript(computed), .transcript(suffixed)])
        #expect(rows(after: moved).first { $0.id == agent }?.output == .transcript(suffixed))

        let same = try replayLinked(to: computed)
        #expect(progress(agent, in: same).compactMap(\.progress.output) == [.transcript(computed)])
    }
}
