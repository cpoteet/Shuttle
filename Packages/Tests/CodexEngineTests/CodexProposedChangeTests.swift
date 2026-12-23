import Foundation
import ShuttleCore
import Testing
@testable import CodexEngine

// See docs/notes/implementation-notes.md#edit-cards
@Suite struct CodexProposedChangeTests {
    private static func request(_ changes: JSONValue) throws -> ApprovalRequest {
        var mapper = CodexEventMapper(threadID: "t")
        _ = mapper.threadOpened(["cwd": "/tmp/work"])
        _ = mapper.map(.notification(method: "turn/started", params: ["threadId": "t", "turn": ["id": "turn-1"]]))
        _ = mapper.map(.notification(method: "item/started", params: ["threadId": "t", "turnId": "turn-1", "item": [
            "type": "fileChange", "id": "exec-1", "changes": changes,
        ]]))
        let events = mapper.map(.serverRequest(id: 3, method: "item/fileChange/requestApproval",
                                               params: ["threadId": "t", "itemId": "exec-1"]))
        return try #require(events.compactMap(\.approval).first)
    }

    private static func line(_ kind: DiffLine.Kind, _ text: String) -> DiffLine { DiffLine(kind: kind, text: text) }

    @Test func everyFileCarriesItsChange() throws {
        let request = try Self.request([
            ["path": "/tmp/work/new.md", "kind": ["type": "add"], "diff": "hello\n"],
            ["path": "/tmp/old.md", "kind": ["type": "delete"], "diff": "bye\n"],
            ["path": "/tmp/work/a.md", "kind": ["type": "update", "move_path": "/tmp/work/b.md"],
             "diff": "@@ -1,2 +1,2 @@\n same\n-old\n+new\n@@ -9 +9 @@\n-x\n+y\n"],
        ])
        #expect(request.changes == [
            ProposedChange(path: "/tmp/work/new.md", effect: .create, places: [[Self.line(.added, "hello")]]),
            ProposedChange(path: "/tmp/old.md", effect: .delete, places: [[Self.line(.removed, "bye")]]),
            ProposedChange(path: "/tmp/work/a.md", effect: .move(to: "/tmp/work/b.md"), places: [
                [Self.line(.context, "same"), Self.line(.removed, "old"), Self.line(.added, "new")],
                [Self.line(.removed, "x"), Self.line(.added, "y")],
            ]),
        ])
        guard case .tool("Edit 3 files", _, _, _, _) = request.kind else {
            Issue.record("another card: \(request.kind)")
            return
        }
    }

    /// Codex writes over a file that is there for both, without a word.
    @Test func writingOverAFileIsSaid() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("shuttle-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let (a, b) = (folder.appendingPathComponent("a.md"), folder.appendingPathComponent("b.md"))
        for file in [a, b] { try Data("old\n".utf8).write(to: file) }
        let diff: JSONValue = "@@ -1 +1 @@\n-old\n+new\n"
        func move(to target: String) -> JSONValue {
            ["path": .string(a.path), "kind": ["type": "update", "move_path": .string(target)], "diff": diff]
        }
        let other = folder.appendingPathComponent("c.md").path
        let changes = try Self.request([["path": .string(a.path), "kind": ["type": "add"], "diff": "new\n"],
                                        move(to: b.path), move(to: a.path), move(to: other)]).changes
        #expect(changes.map(\.effect) == [.overwrite, .move(to: b.path), .move(to: a.path), .move(to: other)])
        #expect(changes.map(\.note) == [nil, "Replaces the file there", nil, nil])
    }

    @Test func aMissingFinalLineBreakIsSaid() throws {
        let request = try Self.request([["path": "/a", "kind": ["type": "update"], "diff":
            "@@ -1,2 +1,2 @@\n one\n-two\n\\ No newline at end of file\n+two\n"]])
        #expect(request.changes.first?.places == [[
            Self.line(.context, "one"), Self.line(.removed, "two"), Self.line(.context, "(no line break at the end)"),
            Self.line(.added, "two"),
        ]])
    }

    @Test func aDiffThatCantBeReadIsShownAsSent() throws {
        let request = try Self.request([["path": "/a", "kind": ["type": "update"], "diff": "odd\ntext"]])
        #expect(request.changes == [ProposedChange(path: "/a", effect: .edit, places: [
            [Self.line(.context, "odd"), Self.line(.context, "text")],
        ])])
    }
}
