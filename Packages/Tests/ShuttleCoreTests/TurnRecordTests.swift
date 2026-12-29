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
              result: ToolResult(toolCallID: id, isError: false, text: nil, fileChange: change))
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
        let files = ChangedFiles.collect(items, in: [])
        #expect(files == [
            FileChange(path: "/p/a.swift", isNewFile: false, hunks: [a1, a2]),
            FileChange(path: "/p/b.swift", isNewFile: true, hunks: [b]),
        ])
        #expect(files.map(\.added) == [4, 2])
        #expect(files.map(\.removed) == [1, 0])
    }

    @Test func noChangesCollectNothing() {
        #expect(ChangedFiles.collect([.assistant(id: "m#0", text: "hi"), editItem("e1", nil)], in: []).isEmpty)
    }

    private func command(_ id: String, _ changes: [FileChange]) -> ThreadItem {
        .tool(call: ToolCall(id: id, name: "Bash", kind: .command, summary: id),
              result: ToolResult(toolCallID: id, isError: false, commandChanges: changes))
    }

    private func change(_ path: String, isNew: Bool = false, isDeleted: Bool = false,
                        _ count: FileChange.LineCount) -> FileChange {
        FileChange(path: path, isNewFile: isNew, isDeleted: isDeleted, isFromCommand: true, hunks: [], lineCount: count)
    }

    @Test func shownFilesIncludeWhatCommandsChanged() {
        let edit = FileChange(path: "/p/a", isNewFile: false, hunks: [])
        let items = [
            editItem("e", edit),
            command("c1", [change("/p/a", .totals(added: 2, removed: 1)), change("/p/b", .totals(added: 1, removed: 0)),
                           change("/p/scratch", isNew: true, .totals(added: 9, removed: 0))]),
            command("c2", [change("/p/b", .totals(added: 3, removed: 4)), change("/p/c", .unknown),
                           change("/p/scratch", isDeleted: true, .totals(added: 0, removed: 9))]),
        ]
        let shown = ChangedFiles.shown(items, in: [])
        #expect(shown.map(\.path) == ["/p/a", "/p/b", "/p/c"])
        #expect(shown.map(\.isFromCommand) == [false, true, true])
        #expect(shown.map(\.added) == [2, 4, 0] && shown.map(\.removed) == [1, 4, 0])
        #expect(shown[2].lineCount == .unknown)
        #expect(ChangedFiles.collect(items, in: []) == [edit])
    }

    @Test(arguments: [
        ("/private/tmp/claude-502/-p/id/scratchpad/main.swift", "/Users/me/p", true),
        ("/tmp/x.sh", "/Users/me/p", true),
        ("/var/folders/ab/T/x", "/Users/me/p", true),
        ("/private/var/folders/ab/T/x", "/Users/me/p", true),
        ("/Users/me/p/tmp/x", "/Users/me/p", false),
        ("/Users/me/Desktop/notes.md", "/Users/me/p", false),
        ("/tmp/rig/x.sh", "/tmp/rig", false),
        ("/private/tmp/rig/x.sh", "/tmp/rig", false),
        ("/tmp/rig/x.sh", "/private/tmp/rig/", false),
        ("/tmp/rig2/x.sh", "/tmp/rig", true),
    ])
    func scratchIsATemporaryFolderOutsideTheSessions(_ path: String, _ folder: String, _ isScratch: Bool) {
        #expect(ChangedFiles.isScratch(path, outside: [URL(fileURLWithPath: folder)]) == isScratch)
    }

    @Test func scratchFilesAreNotShown() {
        let edit = FileChange(path: "/p/a", isNewFile: false, hunks: [])
        let scratch = FileChange(path: "/private/tmp/s/spike.swift", isNewFile: true, hunks: [])
        let items = [editItem("e", edit), editItem("s", scratch),
                     command("c", [change("/tmp/out.txt", .totals(added: 2, removed: 0))])]
        #expect(ChangedFiles.shown(items, in: [URL(fileURLWithPath: "/p")]) == [edit])
        #expect(ChangedFiles.shown(Array(items.dropFirst()), in: [URL(fileURLWithPath: "/p")]).isEmpty)
        #expect(ChangedFiles.collect(items, in: [URL(fileURLWithPath: "/p")]) == [edit])
    }
}
