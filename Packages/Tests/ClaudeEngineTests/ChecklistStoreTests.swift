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
}
