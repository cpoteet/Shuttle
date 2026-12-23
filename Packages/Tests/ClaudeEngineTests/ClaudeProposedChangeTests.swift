import Foundation
import ShuttleCore
import Testing
@testable import ClaudeEngine

// See docs/notes/implementation-notes.md#edit-cards
@Suite struct ClaudeProposedChangeTests {
    private static func request(_ tool: String, _ input: JSONValue, description: String? = nil) throws -> ApprovalRequest {
        var body: [String: JSONValue] = ["subtype": "can_use_tool", "tool_name": .string(tool), "input": input]
        body["description"] = description.map(JSONValue.string)
        let line = try JSONEncoder().encode(JSONValue.object([
            "type": "control_request", "request_id": "p1", "request": .object(body),
        ]))
        var mapper = ClaudeEventMapper()
        return try #require(mapper.map(line: line).compactMap {
            if case .approvalRequested(let request) = $0 { request } else { nil }
        }.first)
    }

    private static func text(_ change: ProposedChange) -> [[String]] {
        change.places.map { $0.map { line in
            (line.kind == .added ? "+" : line.kind == .removed ? "-" : " ") + line.text
        } }
    }

    @Test func anEditShowsWhatChangesAmongWhatStays() throws {
        let request = try Self.request("Edit", ["file_path": "/tmp/a.md", "old_string": "one\ntwo\nthree",
                                                "new_string": "one\n2\n2b\nthree"])
        #expect(request.changes.map(\.path) == ["/tmp/a.md"])
        #expect(request.changes.map(\.effect) == [.edit])
        #expect(request.changes.map(\.note) == [nil])
        #expect(request.changes.map(Self.text) == [[[" one", "-two", "+2", "+2b", " three"]]])
    }

    @Test func onlyTheLastLineBreakStillShows() throws {
        let request = try Self.request("Edit", ["file_path": "/a", "old_string": "one\n", "new_string": "one"])
        #expect(request.changes.map(Self.text) == [[[" one", "-"]]])
    }

    @Test func editsOfOneFileAreSeparatePlaces() throws {
        let request = try Self.request("MultiEdit", ["file_path": "/a", "edits": [
            ["old_string": "a", "new_string": "b"], ["old_string": "c", "new_string": "", "replace_all": true],
        ]])
        #expect(request.changes.map(Self.text) == [[["-a", "+b"], ["-c"]]])
        #expect(request.changes.map(\.note) == ["Changes every match"])
    }

    @Test func everyMatchIsSaid() throws {
        let request = try Self.request("Edit", ["file_path": "/a", "old_string": "a", "new_string": "b",
                                                "replace_all": true])
        #expect(request.changes.map(\.note) == ["Changes every match"])
    }

    @Test func aWriteIsNewOnlyWhenNothingIsThere() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("shuttle-\(UUID().uuidString).txt")
        let input: JSONValue = ["file_path": .string(file.path), "content": "a\n\nb\n"]
        let new = try Self.request("Write", input)
        #expect(new.changes.map(\.effect) == [.create])
        #expect(new.changes.map(Self.text) == [[["+a", "+", "+b"]]])
        try Data("old".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(try Self.request("Write", input).changes.map(\.effect) == [.overwrite])
        // Only root may look in there.
        for path in ["a.txt", "/private/var/root/shuttle-no-such-file"] {
            let input: JSONValue = ["file_path": .string(path), "content": "a"]
            #expect(try Self.request("Write", input).changes.map(\.effect) == [.overwrite])
        }
    }

    @Test(arguments: [("replace", "Replaces a cell"), ("insert", "Adds a cell"), ("delete", "Deletes a cell")])
    func aNotebookCellIsNamed(mode: String, note: String) throws {
        let request = try Self.request("NotebookEdit", ["notebook_path": "/a.ipynb", "new_source": "x = 1",
                                                        "edit_mode": .string(mode)])
        #expect(request.changes.map(\.note) == [note])
        #expect(request.changes.map(Self.text) == [mode == "delete" ? [] : [["+x = 1"]]])
    }

    @Test func anythingElseCarriesNoChange() throws {
        #expect(try Self.request("Bash", ["command": "ls"]).changes.isEmpty)
        #expect(try Self.request("Edit", ["file_path": "/a"]).changes.isEmpty)
        #expect(try Self.request("Write", ["content": "a"]).changes.isEmpty)
    }

    @Test(arguments: ["a.md", "/tmp/notes/a.md", " notes/a.md "])
    func aPathIsNotSaidTwice(description: String) throws {
        let request = try Self.request("Write", ["file_path": "/tmp/notes/a.md", "content": "a"], description: description)
        guard case .tool(_, "/tmp/notes/a.md", nil, _, _) = request.kind else {
            Issue.record("another card: \(request.kind)")
            return
        }
    }
}
