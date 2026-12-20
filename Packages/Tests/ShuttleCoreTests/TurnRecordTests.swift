import Foundation
import Testing
@testable import ShuttleCore

struct TurnRecordTests {
    private func hunk(added: Int, removed: Int, at start: Int) -> DiffHunk {
        let lines = Array(repeating: DiffLine(kind: .removed, text: "old"), count: removed)
            + Array(repeating: DiffLine(kind: .added, text: "new"), count: added)
        return DiffHunk(oldStart: start, oldLines: removed, newStart: start, newLines: added, lines: lines)
    }

    private func editItem(_ id: String, _ change: FileChange?) -> ThreadItem {
        .tool(call: ToolCall(id: id, name: "Edit", kind: .edit, summary: change?.path ?? "", filePath: change?.path,
                             input: nil),
              result: ToolResult(toolCallID: id, isError: false, text: nil, deniedByUser: false, fileChange: change))
    }

    @Test func changedFilesMergePerPath() {
        let a1 = hunk(added: 3, removed: 1, at: 1)
        let a2 = hunk(added: 1, removed: 0, at: 40)
        let b = hunk(added: 2, removed: 0, at: 1)
        let items: [ThreadItem] = [
            .assistant(id: "m#0", text: "editing"),
            editItem("e1", FileChange(path: "/p/a.swift", isNewFile: false, hunks: [a1])),
            editItem("e2", FileChange(path: "/p/b.swift", isNewFile: true, hunks: [b])),
            editItem("e3", nil),
            .tool(call: ToolCall(id: "r1", name: "Read", kind: .read, summary: "/p/a.swift", filePath: "/p/a.swift",
                                 input: nil), result: nil),
            editItem("e4", FileChange(path: "/p/a.swift", isNewFile: true, hunks: [a2])),
        ]
        let files = ChangedFiles.collect(items)
        #expect(files == [
            FileChange(path: "/p/a.swift", isNewFile: false, hunks: [a1, a2]),
            FileChange(path: "/p/b.swift", isNewFile: true, hunks: [b]),
        ])
        #expect(files.map(\.added) == [4, 2])
        #expect(files.map(\.removed) == [1, 0])
    }

    @Test func noChangesCollectNothing() {
        #expect(ChangedFiles.collect([.assistant(id: "m#0", text: "hi"), editItem("e1", nil)]).isEmpty)
    }
}
