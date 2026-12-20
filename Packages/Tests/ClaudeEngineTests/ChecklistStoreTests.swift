import Foundation
import ShuttleCore
import Testing
@testable import ClaudeEngine

@Suite struct ChecklistStoreTests {
    private static let sessionID = "e394f11e-2986-470d-b1a0-f1ee960ceabd"
    private static let base = Date(timeIntervalSince1970: 1_797_000_000)

    /// A temp tasks root holding a copy of the captured store.
    private static func copiedStore(into root: URL) throws -> URL {
        let source = try #require(Bundle.module.url(forResource: "claude-p5-task-store", withExtension: nil,
                                                    subdirectory: "Fixtures"))
            .appendingPathComponent(sessionID, isDirectory: true)
        let store = root.appendingPathComponent(sessionID, isDirectory: true)
        try FileManager.default.copyItem(at: source, to: store)
        return store
    }

    private static func setModified(_ file: URL, _ date: Date) throws {
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
    }

    private static func write(_ text: String, to file: URL) throws {
        try Data(text.utf8).write(to: file)
    }

    @Test func checklistFromStore() async throws {
        try await withTempFolder { root in
            let store = try Self.copiedStore(into: root)
            #expect(FileManager.default.fileExists(atPath: store.appendingPathComponent(".lock").path))
            #expect(FileManager.default.fileExists(atPath: store.appendingPathComponent(".highwatermark").path))
            for (name, offset) in [("1.json", 0.0), ("2.json", 10), ("4.json", 20), ("5.json", 30),
                                   (".highwatermark", 5), (".lock", 100)] {
                try Self.setModified(store.appendingPathComponent(name), Self.base.addingTimeInterval(offset))
            }

            let checklist = try #require(ClaudeChecklistStore.read(sessionID: Self.sessionID, root: root))
            #expect(checklist.items.map(\.id) == ["1", "2", "4", "5"])
            #expect(checklist.items.map(\.status) == [.done, .done, .pending, .pending])
            #expect(checklist.items.map(\.title) == ["Create a.txt", "Create b.txt", "List all files with ls -la",
                                                     "Subagent task"])
            let fourth = checklist.items[2]
            #expect(fourth.activeTitle == "Listing files")
            #expect(fourth.owner == "main")
            #expect(fourth.blockedBy == ["1"])
            #expect(checklist.items[0].activeTitle == nil)
            #expect(checklist.items[0].owner == nil)
            #expect(checklist.updatedAt == Self.base.addingTimeInterval(30))

            try Self.setModified(store.appendingPathComponent(".highwatermark"), Self.base.addingTimeInterval(50))
            #expect(ClaudeChecklistStore.read(sessionID: Self.sessionID, root: root)?.updatedAt
                == Self.base.addingTimeInterval(50))
        }
    }

    @Test func missingStoreReadsNil() async throws {
        try await withTempFolder { root in
            #expect(ClaudeChecklistStore.read(sessionID: Self.sessionID, root: root) == nil)
            #expect(ClaudeChecklistStore.read(sessionID: "../outside", root: root) == nil)
        }
    }

    @Test func twoActiveStepsBothActive() async throws {
        try await withTempFolder { root in
            let store = root.appendingPathComponent(Self.sessionID, isDirectory: true)
            try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
            try Self.write(#"{"id":"10","subject":"Ten","status":"in_progress","activeForm":"Doing ten"}"#,
                           to: store.appendingPathComponent("10.json"))
            try Self.write(#"{"id":"9","subject":"Nine","status":"in_progress"}"#,
                           to: store.appendingPathComponent("9.json"))
            try Self.write(#"{"id":"11","subject":"Eleven","status":"paused","blockedBy":["9", 3]}"#,
                           to: store.appendingPathComponent("11.json"))
            try Self.write("not json", to: store.appendingPathComponent("12.json"))

            let checklist = try #require(ClaudeChecklistStore.read(sessionID: Self.sessionID, root: root))
            #expect(checklist.items.map(\.id) == ["9", "10", "11"])
            #expect(checklist.items.map(\.status) == [.active, .active, .other("paused")])
            #expect(checklist.items[1].activeTitle == "Doing ten")
            #expect(checklist.items[2].blockedBy == ["9"])
        }
    }

    @Test func storeWithNoTaskFilesIsAnEmptyList() async throws {
        try await withTempFolder { root in
            let store = root.appendingPathComponent(Self.sessionID, isDirectory: true)
            try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
            try Self.write("3", to: store.appendingPathComponent(".highwatermark"))
            try Self.setModified(store.appendingPathComponent(".highwatermark"), Self.base)
            let checklist = try #require(ClaudeChecklistStore.read(sessionID: Self.sessionID, root: root))
            #expect(checklist.items.isEmpty)
            #expect(checklist.updatedAt == Self.base)
        }
    }

    @Test func checklistToolsAreChecklistKind() {
        for name in ["TaskCreate", "TaskUpdate", "TaskGet", "TaskList"] {
            #expect(ClaudeTools.call(id: "t", name: name, input: nil).kind == .checklist, "\(name)")
        }
        let create = ClaudeTools.call(id: "t", name: "TaskCreate", input: ["subject": "Create a.txt"])
        #expect(create.summary == "Create a.txt")
    }

    /// Which lines mark the checklist as possibly changed: Task tool results (main thread or subagent) and results.
    @Test func taskToolResultsAndResultsMarkTheChecklist() throws {
        var mapper = ClaudeEventMapper()
        _ = mapper.userMessageSent(id: UUID().uuidString.lowercased())
        var marked: [String] = []
        for line in try FixtureLine.lines("claude-p5-checklist") {
            let events = mapper.map(line: line)
            guard mapper.takeChecklistChange() else { continue }
            let object = try #require(try JSONSerialization.jsonObject(with: line) as? [String: Any])
            let isSubagent = object["parent_tool_use_id"].map { !($0 is NSNull) } ?? false
            let type = object["type"] as? String ?? "?"
            marked.append(isSubagent ? "subagent \(type)" : type)
            if isSubagent { #expect(events.isEmpty) }
        }
        // Main thread: 4 TaskCreate and 7 TaskUpdate result lines and 5 results; subagent: 1 TaskCreate result.
        #expect(marked.filter { $0 == "result" }.count == 5)
        #expect(marked.filter { $0 == "user" }.count == 11)
        #expect(marked.filter { $0 == "subagent user" }.count == 1)
        #expect(marked.count == 17)
    }

    @Test(.timeLimit(.minutes(1)))
    func liveSessionEmitsChecklistAfterTaskTools() async throws {
        let script = try #require(Bundle.module.url(forResource: "fake-claude", withExtension: "sh",
                                                    subdirectory: "Fixtures"))
        let fixture = try #require(Bundle.module.url(forResource: "claude-p5-checklist", withExtension: "ndjson",
                                                     subdirectory: "Fixtures"))
        try await withTempFolder { root in
            let tasksRoot = root.appendingPathComponent("tasks", isDirectory: true)
            try FileManager.default.createDirectory(at: tasksRoot, withIntermediateDirectories: true)
            _ = try Self.copiedStore(into: tasksRoot)
            let folder = root.appendingPathComponent("work", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let engine = ClaudeEngine(locator: CLILocator(shell: NoLoginShell()), executableOverride: script,
                                      extraEnvironment: ["FAKE_FIXTURE": fixture.path],
                                      projectsRoot: root.appendingPathComponent("projects", isDirectory: true),
                                      tasksRoot: tasksRoot)
            let session = try await engine.open(SessionRequest(folder: folder))
            let log = EventLog(session.events)
            try await session.send(UserInput(text: "go"))
            let read = await log.wait { events in
                events.turnFinishedCount == 5 && events.contains { if case .checklist = $0 { true } else { false } }
            }
            #expect(read, "\(log.events.map(EventLog.summary))")
            try await Task.sleep(for: .milliseconds(300))
            await session.close()

            let events = log.events
            let checklists = events.enumerated().compactMap { index, event in
                if case let .checklist(checklist) = event { (index, checklist) } else { nil }
            }
            #expect(checklists.count == 1)
            #expect(checklists.first?.1.items.map(\.id) == ["1", "2", "4", "5"])
            let firstCreate = try #require(events.firstIndex {
                if case let .toolCall(call) = $0 { call.name == "TaskCreate" } else { false }
            })
            guard case let .toolCall(call) = events[firstCreate] else { return }
            let createResult = try #require(events.firstIndex {
                if case let .toolResult(result) = $0 { result.toolCallID == call.id } else { false }
            })
            #expect(try #require(checklists.first).0 > createResult)
        }
    }
}
