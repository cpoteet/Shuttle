import Foundation
import ShuttleCore
import Testing
@testable import CodexEngine

/// A temporary folder holding the capture's files as they were after its patch.
private final class UndoFolder {
    static let captureFolder = "/Users/user/Documents/Claude/Shuttle/.superpowers/spikes/runs/p6b-undo"

    let url: URL
    var path: String { url.path }

    init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("codex-undo-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    func write(_ name: String, _ text: String) throws { try Data(text.utf8).write(to: file(name)) }
    func file(_ name: String) -> URL { url.appendingPathComponent(name) }
    func read(_ name: String) -> String? { (try? Data(contentsOf: file(name))).map { String(decoding: $0, as: UTF8.self) } }

    /// The capture's item events, moved into this folder.
    func capturedItems() throws -> [(item: JSONValue, turnID: String, completed: Bool)] {
        try FixtureReplay.load("codex-file-change-workspace-write").compactMap { line in
            guard line.method == "item/started" || line.method == "item/completed", let item = line.params["item"],
                  let turn = line.params["turnId"]?.stringValue else { return nil }
            return (moved(item), turn, line.method == "item/completed")
        }
    }

    func moved(_ value: JSONValue) -> JSONValue {
        switch value {
        case .string(let text): .string(text.replacingOccurrences(of: Self.captureFolder, with: path))
        case .array(let values): .array(values.map(moved))
        case .object(let fields): .object(fields.mapValues(moved))
        default: value
        }
    }

    func change(_ name: String, _ kind: String, _ diff: String, moveTo: String? = nil) -> JSONValue {
        ["path": .string(file(name).path), "diff": .string(diff),
         "kind": ["type": .string(kind), "move_path": moveTo.map { .string(file($0).path) } ?? .null]]
    }
}

@Suite struct CodexUndoTests {
    /// The capture's own message, which opened its turn.
    private static let capturedMessage = UUID(uuidString: "01a2953a-e7ef-7f01-898b-633cdcb7f186")!

    /// The capture's turn applied: gone.txt deleted, keep.txt edited, new.txt added.
    private static func afterCapturedTurn() throws -> (UndoFolder, CodexUndo) {
        let folder = try UndoFolder()
        try folder.write("keep.txt", "one\nTWO\nthree\n")
        try folder.write("new.txt", "fresh\n")
        var undo = CodexUndo()
        for (item, turn, completed) in try folder.capturedItems() {
            undo.note(item: item, turnID: turn, completed: completed)
        }
        return (folder, undo)
    }

    /// Adds a turn with one patch; returns its message id.
    @discardableResult
    private static func addTurn(_ id: String, _ changes: [JSONValue], status: String = "completed",
                                to undo: inout CodexUndo) -> UUID {
        let message = UUID()
        undo.note(item: ["type": "userMessage", "id": .string("m-" + id), "clientId": .string(message.uuidString)], turnID: id,
                  completed: false)
        undo.note(item: ["type": "fileChange", "id": .string("f-" + id), "status": .string(status), "changes": .array(changes)],
                  turnID: id, completed: true)
        return message
    }

    private static func run(_ undo: inout CodexUndo, _ folder: UndoFolder, before message: UUID,
                            preview: Bool = false) -> FileUndo {
        undo.undo(before: message, preview: preview, folder: folder.path)
    }

    // MARK: - The captured patch

    @Test func undoRestoresUpdateAddDelete() throws {
        var (folder, undo) = try Self.afterCapturedTurn()
        let result = Self.run(&undo, folder, before: Self.capturedMessage)
        #expect(result.canUndo)
        #expect(result.error == nil)
        #expect(folder.read("keep.txt") == "one\ntwo\nthree\n")
        #expect(folder.read("gone.txt") == "delete me\n")
        #expect(folder.read("new.txt") == nil)
    }

    @Test func previewListsFiles() throws {
        var (folder, undo) = try Self.afterCapturedTurn()
        let result = Self.run(&undo, folder, before: Self.capturedMessage, preview: true)
        #expect(result == FileUndo(canUndo: true, files: ["gone.txt", "keep.txt", "new.txt"]
            .map { folder.file($0).path }, error: nil))
        #expect(folder.read("keep.txt") == "one\nTWO\nthree\n")
        #expect(folder.read("gone.txt") == nil)
        #expect(folder.read("new.txt") == "fresh\n")
    }

    @Test func undoRefusesWhenAHunkNoLongerApplies() throws {
        var (folder, undo) = try Self.afterCapturedTurn()
        try folder.write("keep.txt", "one\nmine\nthree\n")
        for preview in [true, false] {
            let result = Self.run(&undo, folder, before: Self.capturedMessage, preview: preview)
            #expect(!result.canUndo)
            #expect(result.files.count == 3)
            #expect(result.error == "These files changed since: keep.txt")
        }
        #expect(folder.read("keep.txt") == "one\nmine\nthree\n")
        #expect(folder.read("gone.txt") == nil)
        #expect(folder.read("new.txt") == "fresh\n")
    }

    @Test func undoKeepsEditedAddedFile() throws {
        var (folder, undo) = try Self.afterCapturedTurn()
        try folder.write("new.txt", "fresh\nand mine\n")
        let result = Self.run(&undo, folder, before: Self.capturedMessage)
        #expect(!result.canUndo)
        #expect(result.error == "These files changed since: new.txt")
        #expect(folder.read("new.txt") == "fresh\nand mine\n")
        #expect(folder.read("keep.txt") == "one\nTWO\nthree\n")
    }

    @Test func undoDoesNotOverwriteRecreatedFile() throws {
        var (folder, undo) = try Self.afterCapturedTurn()
        try folder.write("gone.txt", "mine now\n")
        let result = Self.run(&undo, folder, before: Self.capturedMessage)
        #expect(!result.canUndo)
        #expect(result.error == "These files changed since: gone.txt")
        #expect(folder.read("gone.txt") == "mine now\n")
        #expect(folder.read("new.txt") == "fresh\n")
    }

    @Test func anEditOutsideTheHunkIsKept() throws {
        let folder = try UndoFolder()
        try folder.write("a.txt", "1\nB\n3\n4\n5\nmine\n")
        var undo = CodexUndo()
        let message = Self.addTurn("t1", [folder.change("a.txt", "update", "@@ -1,3 +1,3 @@\n 1\n-2\n+B\n 3\n")], to: &undo)
        #expect(Self.run(&undo, folder, before: message).canUndo)
        #expect(folder.read("a.txt") == "1\n2\n3\n4\n5\nmine\n")
    }

    // MARK: - Several turns

    @Test func undoReversesLaterTurnsToo() throws {
        var (folder, undo) = try Self.afterCapturedTurn()
        try folder.write("keep.txt", "one\nTWO\nthree\nfour\n")
        try FileManager.default.removeItem(at: folder.file("new.txt"))
        Self.addTurn("t2", [folder.change("keep.txt", "update", "@@ -3 +3,2 @@\n three\n+four\n"),
                            folder.change("new.txt", "delete", "fresh\n")], to: &undo)
        #expect(Self.run(&undo, folder, before: Self.capturedMessage).canUndo)
        #expect(folder.read("keep.txt") == "one\ntwo\nthree\n")
        #expect(folder.read("gone.txt") == "delete me\n")
        #expect(folder.read("new.txt") == nil)
    }

    @Test func undoOfALaterTurnLeavesTheEarlierOne() throws {
        var (folder, undo) = try Self.afterCapturedTurn()
        try folder.write("keep.txt", "one\nTWO\nTHREE\n")
        let later = Self.addTurn("t2", [folder.change("keep.txt", "update", "@@ -2,2 +2,2 @@\n TWO\n-three\n+THREE\n")],
                                 to: &undo)
        #expect(Self.run(&undo, folder, before: later).canUndo)
        #expect(folder.read("keep.txt") == "one\nTWO\nthree\n")
        #expect(folder.read("new.txt") == "fresh\n")

        // The later turn is undone already; undoing the earlier one must not reverse it twice.
        let preview = Self.run(&undo, folder, before: Self.capturedMessage, preview: true)
        #expect(preview.canUndo)
        #expect(Self.run(&undo, folder, before: Self.capturedMessage).canUndo)
        #expect(folder.read("keep.txt") == "one\ntwo\nthree\n")
    }

    /// The user put the file back by hand: undo can't tell that from an edit, so it refuses.
    @Test func aFilePutBackByHandIsRefused() throws {
        var (folder, undo) = try Self.afterCapturedTurn()
        try folder.write("keep.txt", "one\ntwo\nthree\n")
        #expect(Self.run(&undo, folder, before: Self.capturedMessage).error == "These files changed since: keep.txt")
        try folder.write("keep.txt", "one\nTWO\nthree\n")
        try FileManager.default.removeItem(at: folder.file("new.txt"))
        #expect(Self.run(&undo, folder, before: Self.capturedMessage).error == "These files changed since: new.txt")
        #expect(folder.read("gone.txt") == nil)
    }

    // MARK: - Hunks at the end of a file

    @Test func anEditedAppendedLineIsNotTakenForUndone() throws {
        let folder = try UndoFolder()
        try folder.write("a.txt", "one\ntwo\nthree\nMY EDIT\n")
        try folder.write("new.txt", "fresh\n")
        var undo = CodexUndo()
        let message = Self.addTurn("t1", [folder.change("a.txt", "update", "@@ -3 +3,2 @@\n three\n+four\n"),
                                          folder.change("new.txt", "add", "fresh\n")], to: &undo)
        let result = Self.run(&undo, folder, before: message)
        #expect(!result.canUndo)
        #expect(result.error == "These files changed since: a.txt")
        #expect(folder.read("a.txt") == "one\ntwo\nthree\nMY EDIT\n")
        #expect(folder.read("new.txt") == "fresh\n")
    }

    /// The hunk's old lines still match around the line the user emptied, so the file must not pass for restored.
    @Test func anEmptiedInsertedLineIsNotTakenForUndone() throws {
        let folder = try UndoFolder()
        try folder.write("a.txt", "a\n\ny\n\nb\nc\n")
        try folder.write("new.txt", "fresh\n")
        var undo = CodexUndo()
        let message = Self.addTurn("t1", [folder.change("a.txt", "update", "@@ -1,2 +1,4 @@\n a\n+x\n+y\n \n"),
                                          folder.change("new.txt", "add", "fresh\n")], to: &undo)
        #expect(Self.run(&undo, folder, before: message).error == "These files changed since: a.txt")
        #expect(folder.read("a.txt") == "a\n\ny\n\nb\nc\n")
        #expect(folder.read("new.txt") == "fresh\n")
    }

    // MARK: - After a reopen

    /// `nil` stands for a turn no message opened.
    private struct PastTurn {
        var message: UUID? = UUID()
        let changes: [JSONValue]
    }

    /// What a reopened session has: the thread's whole history and the ids Shuttle marked undone.
    private static func reopened(_ turns: [PastTurn], undone: [PastTurn]) -> CodexUndo {
        var undo = CodexUndo(undoneMessageIDs: Set(undone.compactMap(\.message)))
        undo.addHistory(turns.enumerated().map { index, turn in
            let message: [JSONValue] = turn.message.map {
                [["type": "userMessage", "id": "m", "clientId": .string($0.uuidString)]]
            } ?? []
            return ["id": .string("t\(index)"), "items": .array(message + turn.changes.enumerated().map {
                ["type": "fileChange", "id": .string("f\($0.offset)"), "status": "completed", "changes": [$0.element]]
            })]
        })
        return undo
    }

    /// The file after turn 1, and turn 1 undone, for each way later turns were undone before.
    @Test func undoneTurnsAreLeftOutOfTheHistory() throws {
        let top = "@@ -1,2 +1,2 @@\n-top\n+TOP\n fn\n"
        let (inserted, lastDeleted) = ("@@ -1,2 +1,3 @@\n TOP\n+new\n fn\n", "@@ -4,2 +4 @@\n }\n-}\n")
        let cases: [(diff: String, later: [[String]], file: String, expected: String)] = [
            ("@@ -1,2 +1,2 @@\n-one\n+ONE\n two\n", [["@@ -2,2 +2 @@\n two\n-three\n"]],
             "ONE\ntwo\nthree\n", "one\ntwo\nthree\n"),
            (top, [[inserted, lastDeleted]], "TOP\nfn\n}\n}\n", "top\nfn\n}\n}\n"),
            (top, [[inserted], [lastDeleted]], "TOP\nfn\n}\n}\n", "top\nfn\n}\n}\n"),
            ("@@ -4 +4,2 @@\n x\n+y\n", [["@@ -1,3 +1,2 @@\n x\n-x\n x\n"]], "x\nx\nx\nx\ny\n", "x\nx\nx\nx\n"),
            ("@@ -1 +1 @@\n-a\n+b\n", [["@@ -1 +1 @@\n-b\n+c\n", "@@ -1 +1 @@\n-c\n+d\n"]], "b\n", "a\n"),
        ]
        for (diff, later, file, expected) in cases {
            let folder = try UndoFolder()
            try folder.write("a.txt", file)
            func turn(_ diffs: [String]) -> PastTurn {
                PastTurn(changes: diffs.map { folder.change("a.txt", "update", $0) })
            }
            let first = turn([diff])
            let undone = later.map(turn)
            var undo = Self.reopened([first] + undone, undone: undone)
            #expect(Self.run(&undo, folder, before: first.message!).canUndo)
            #expect(folder.read("a.txt") == expected)
        }
    }

    @Test func aFileAnUndoneTurnCreatedIsNotTouched() throws {
        let folder = try UndoFolder()
        try folder.write("a.txt", "b\n")
        let first = PastTurn(changes: [folder.change("a.txt", "update", "@@ -1 +1 @@\n-a\n+b\n")])
        let second = PastTurn(changes: [folder.change("n.txt", "add", "x\n"),
                                        folder.change("n.txt", "update", "@@ -1 +1 @@\n-x\n+y\n")])
        var undo = Self.reopened([first, second], undone: [second])
        #expect(Self.run(&undo, folder, before: first.message!)
            == FileUndo(canUndo: true, files: [folder.file("a.txt").path], error: nil))
        #expect(folder.read("a.txt") == "a\n")
    }

    /// Reply 2 was undone and reply 3 came after it.
    @Test func anUndoneTurnBetweenOthersIsLeftOut() throws {
        let folder = try UndoFolder()
        try folder.write("a.txt", "ONE\ntwo\nTHREE\n")
        let turns = ["@@ -1,2 +1,2 @@\n-one\n+ONE\n two\n", "@@ -1,3 +1,3 @@\n ONE\n-two\n+TWO\n three\n",
                     "@@ -2,2 +2,2 @@\n two\n-three\n+THREE\n"]
            .map { PastTurn(changes: [folder.change("a.txt", "update", $0)]) }
        var undo = Self.reopened(turns, undone: [turns[1]])
        #expect(Self.run(&undo, folder, before: turns[0].message!).canUndo)
        #expect(folder.read("a.txt") == "one\ntwo\nthree\n")
    }

    @Test func undoneMessagesMissingFromTheHistoryRefuse() throws {
        let folder = try UndoFolder()
        try folder.write("a.txt", "b\n")
        let first = PastTurn(changes: [folder.change("a.txt", "update", "@@ -1 +1 @@\n-a\n+b\n")])
        var undo = Self.reopened([first], undone: [PastTurn(changes: [])])
        let result = Self.run(&undo, folder, before: first.message!)
        #expect(result == FileUndo(canUndo: false, files: [folder.file("a.txt").path], error: Self.unclear))
        #expect(folder.read("a.txt") == "b\n")

        // Turns seen live are not in doubt.
        let live = Self.addTurn("live", [folder.change("a.txt", "update", "@@ -1 +1 @@\n-a\n+b\n")], to: &undo)
        #expect(Self.run(&undo, folder, before: live).canUndo)
    }

    private static let unclear = "Shuttle can't tell from Codex's history which of these changes were already undone."

    /// An answered question's turn has no message, so no id says whether it was undone with the turn before it.
    @Test func aTurnWithoutAMessageAfterAnUndoneOneRefuses() throws {
        let folder = try UndoFolder()
        try folder.write("a.txt", "b\n")
        func turn(_ diff: String, message: UUID? = UUID()) -> PastTurn {
            PastTurn(message: message, changes: [folder.change("a.txt", "update", diff)])
        }
        let first = turn("@@ -1 +1 @@\n-a\n+b\n")
        let (asked, silent) = (PastTurn(changes: []), PastTurn(changes: []))
        let answered = turn("@@ -1 +1 @@\n-b\n+c\n", message: nil)
        var undo = Self.reopened([first, asked, silent, answered], undone: [asked])
        #expect(Self.run(&undo, folder, before: first.message!).error == Self.unclear)
        #expect(folder.read("a.txt") == "b\n")

        // After a turn that was not undone it is still in the files.
        try folder.write("a.txt", "c\n")
        var kept = Self.reopened([first, asked, answered], undone: [])
        #expect(Self.run(&kept, folder, before: first.message!).canUndo)
        #expect(folder.read("a.txt") == "a\n")
    }

    @Test func onlyCompletedChangesCount() throws {
        let folder = try UndoFolder()
        try folder.write("a.txt", "a\n")
        var undo = CodexUndo()
        let change = folder.change("a.txt", "update", "@@ -1 +1 @@\n-a\n+b\n")
        let declined = Self.addTurn("t1", [change], status: "declined", to: &undo)
        #expect(Self.run(&undo, folder, before: declined) == FileUndo(canUndo: true, files: [], error: nil))
        #expect(folder.read("a.txt") == "a\n")
    }

    @Test func unknownMessageCanNotBeUndone() throws {
        var (folder, undo) = try Self.afterCapturedTurn()
        let result = Self.run(&undo, folder, before: UUID())
        #expect(!result.canUndo)
        #expect(result.error != nil)
        #expect(folder.read("new.txt") == "fresh\n")
    }

    // MARK: - Diffs

    @Test func missingFinalNewlineComesBack() throws {
        let folder = try UndoFolder()
        try folder.write("a.txt", "one\nTWO\n")
        var undo = CodexUndo()
        let message = Self.addTurn("t1", [folder.change("a.txt", "update",
            "@@ -1,2 +1,2 @@\n one\n-two\n\\ No newline at end of file\n+TWO\n")], to: &undo)
        #expect(Self.run(&undo, folder, before: message).canUndo)
        #expect(folder.read("a.txt") == "one\ntwo")
    }

    @Test func carriageReturnsAndPermissionsStay() throws {
        let folder = try UndoFolder()
        try folder.write("run.sh", "one\r\nTWO\r\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.file("run.sh").path)
        var undo = CodexUndo()
        let message = Self.addTurn("t1", [folder.change("run.sh", "update",
            "@@ -1,2 +1,2 @@\n one\r\n-two\r\n+TWO\r\n")], to: &undo)
        #expect(Self.run(&undo, folder, before: message).canUndo)
        #expect(folder.read("run.sh") == "one\r\ntwo\r\n")
        let mode = try FileManager.default.attributesOfItem(atPath: folder.file("run.sh").path)[.posixPermissions]
        #expect(mode as? Int == 0o755)
    }

    @Test func severalHunksWithInsertionsAndDeletions() throws {
        let folder = try UndoFolder()
        try folder.write("a.txt", "0\n1\n2\n3\n4\n5\n7\n8\n")
        var undo = CodexUndo()
        let message = Self.addTurn("t1", [folder.change("a.txt", "update",
            "@@ -1 +1,2 @@\n+0\n 1\n@@ -5,3 +6,2 @@\n 5\n-6\n 7\n")], to: &undo)
        #expect(Self.run(&undo, folder, before: message).canUndo)
        #expect(folder.read("a.txt") == "1\n2\n3\n4\n5\n6\n7\n8\n")
    }

    @Test func movedFileGoesBack() throws {
        let folder = try UndoFolder()
        try folder.write("new-name.txt", "ONE\n")
        var undo = CodexUndo()
        let message = Self.addTurn("t1", [folder.change("old-name.txt", "update",
            "@@ -1 +1 @@\n-one\n+ONE\n\n\nMoved to: new-name.txt", moveTo: "new-name.txt")], to: &undo)
        #expect(Self.run(&undo, folder, before: message, preview: true).files == [folder.file("new-name.txt").path])
        try folder.write("old-name.txt", "mine\n")
        #expect(!Self.run(&undo, folder, before: message).canUndo)
        try FileManager.default.removeItem(at: folder.file("old-name.txt"))
        #expect(Self.run(&undo, folder, before: message).canUndo)
        #expect(folder.read("old-name.txt") == "one\n")
        #expect(folder.read("new-name.txt") == nil)
    }

    @Test func unreadableDiffIsRefused() throws {
        let folder = try UndoFolder()
        try folder.write("a.txt", "b\n")
        for diff in ["not a diff", "@@ -1 +1 @@\n-a\n", "@@ -1,2 +1,2 @@\n-a\n+b\n*what\n"] {
            var undo = CodexUndo()
            let message = Self.addTurn("t1", [folder.change("a.txt", "update", diff)], to: &undo)
            #expect(!Self.run(&undo, folder, before: message).canUndo, "\(diff)")
        }
        #expect(folder.read("a.txt") == "b\n")
    }

    /// A folder that can't be written stops the undo half way; the files already restored go back.
    @Test func aFailedWriteLeavesEveryFileAsItWas() throws {
        let folder = try UndoFolder()
        try folder.write("a.txt", "b\n")
        let locked = folder.file("locked")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path) }
        var undo = CodexUndo()
        let message = Self.addTurn("t1", [folder.change("a.txt", "update", "@@ -1 +1 @@\n-a\n+b\n"),
                                          folder.change("locked/gone.txt", "delete", "x\n")], to: &undo)
        let result = Self.run(&undo, folder, before: message)
        #expect(!result.canUndo)
        #expect(result.error?.contains("locked/gone.txt") == true)
        #expect(folder.read("a.txt") == "b\n")
    }

    @Test func aFailedRollbackNamesTheFilesLeftChanged() throws {
        let folder = try UndoFolder()
        try folder.write("a.txt", "b\n")
        try folder.write("b.txt", "b\n")
        var undo = CodexUndo()
        var writes = 0
        undo.writeFile = { content, path in
            writes += 1
            guard writes == 1 else { throw CocoaError(.fileWriteOutOfSpace) }
            try CodexUndo.writeInPlace(content, path)
        }
        let diff = "@@ -1 +1 @@\n-a\n+b\n"
        let message = Self.addTurn("t1", [folder.change("a.txt", "update", diff),
                                          folder.change("b.txt", "update", diff)], to: &undo)
        let result = Self.run(&undo, folder, before: message)
        #expect(!result.canUndo)
        #expect(result.error?.hasPrefix("b.txt could not be restored: ") == true)
        #expect(result.error?.hasSuffix(" These files were left changed: a.txt") == true)
    }

    // MARK: - Through the session

    @Test func liveSessionUndoesItsOwnTurns() async throws {
        let folder = try UndoFolder()
        try folder.write("a.txt", "b\n")
        let harness = try await CodexSessionHarness.open(SessionRequest(folder: folder.url))
        let input = UserInput(text: "edit")
        try await harness.session.send(input)
        await harness.startTurn("turn-1")
        harness.item(["type": "userMessage", "id": "01a2953a-e7ef-7f01-898b-633cdcb7f186",
                      "clientId": .string(input.id.uuidString)], turn: "turn-1", completed: false)
        harness.item(["type": "fileChange", "id": "f1", "status": "completed",
                      "changes": [folder.change("a.txt", "update", "@@ -1 +1 @@\n-a\n+b\n")]],
                     turn: "turn-1", completed: true)
        await harness.finishTurn("turn-1")
        #expect(try await harness.session.undoFiles(before: input.id, preview: true).files
            == [folder.file("a.txt").path])
        #expect(folder.read("a.txt") == "b\n")
        #expect(try await harness.session.undoFiles(before: input.id, preview: false).canUndo)
        #expect(folder.read("a.txt") == "a\n")
        #expect(await harness.requests("thread/turns/list").isEmpty)
    }

    @Test func resumedSessionReadsItsHistoryOnce() async throws {
        let (folder, _) = try Self.afterCapturedTurn()
        let page = folder.moved(try MapperHarness.result("codex-revert", line: 8))
        let harness = try await CodexSessionHarness.open(
            SessionRequest(folder: folder.url, resumeSessionID: CodexSessionHarness.threadID),
            answers: { method, params in
                guard method == "thread/turns/list" else { return nil }
                return params["cursor"] == nil
                    ? ["result": ["data": [], "nextCursor": "more"]] : ["result": page]
            })
        #expect(await harness.requests("thread/turns/list").isEmpty)
        let message = try #require(Self.firstMessage(in: page))
        #expect(try await harness.session.undoFiles(before: message, preview: true).files.count == 3)
        #expect(try await harness.session.undoFiles(before: message, preview: false).canUndo)
        #expect(folder.read("keep.txt") == "one\ntwo\nthree\n")
        #expect(folder.read("gone.txt") == "delete me\n")
        let thread = JSONValue.string(CodexSessionHarness.threadID)
        #expect(await harness.requests("thread/turns/list") == [
            ["threadId": thread, "itemsView": "full", "sortDirection": "asc"],
            ["threadId": thread, "itemsView": "full", "sortDirection": "asc", "cursor": "more"],
        ])
        #expect(try await harness.session.undoFiles(before: UUID(), preview: true).canUndo == false)
        #expect(await harness.requests("thread/turns/list").count == 2)
    }

    @Test func historyAndLiveTurnsAreCountedOnce() throws {
        let folder = try UndoFolder()
        try folder.write("a.txt", "c\n")
        var undo = CodexUndo()
        let live = Self.addTurn("t2", [folder.change("a.txt", "update", "@@ -1 +1 @@\n-b\n+c\n")], to: &undo)
        #expect(Self.run(&undo, folder, before: live).canUndo)
        #expect(folder.read("a.txt") == "b\n")
        let first = UUID()
        func turn(_ id: String, _ message: UUID, _ diff: String) -> JSONValue {
            ["id": .string(id), "items": [
                ["type": "userMessage", "id": "m", "clientId": .string(message.uuidString)],
                ["type": "fileChange", "id": .string("f-" + id), "status": "completed",
                 "changes": [folder.change("a.txt", "update", diff)]],
            ]]
        }
        undo.addHistory([turn("t1", first, "@@ -1 +1 @@\n-a\n+b\n"), turn("t2", live, "@@ -1 +1 @@\n-b\n+c\n")])
        #expect(Self.run(&undo, folder, before: first).canUndo)
        #expect(folder.read("a.txt") == "a\n")
    }

    @Test func reopenedSessionUsesTheRequestsUndoneMessages() async throws {
        let folder = try UndoFolder()
        try folder.write("a.txt", "b\n")
        let (first, second) = (UUID(), UUID())
        let page: [JSONValue] = [(first, "@@ -1 +1 @@\n-a\n+b\n"), (second, "@@ -1 +1 @@\n-b\n+c\n")].map { message, diff in
            ["id": .string("t-" + message.uuidString), "items": [
                ["type": "userMessage", "id": "m", "clientId": .string(message.uuidString)],
                ["type": "fileChange", "id": "f", "status": "completed",
                 "changes": [folder.change("a.txt", "update", diff)]],
            ]]
        }
        let harness = try await CodexSessionHarness.open(
            SessionRequest(folder: folder.url, resumeSessionID: CodexSessionHarness.threadID, undoneMessageIDs: [second]),
            answers: { method, _ in method == "thread/turns/list" ? ["result": ["data": .array(page)]] : nil })
        #expect(try await harness.session.undoFiles(before: first, preview: false).canUndo)
        #expect(folder.read("a.txt") == "a\n")
    }

    private static func firstMessage(in page: JSONValue) -> UUID? {
        page["data"]?[0]?["items"]?.arrayValue?.first { $0["type"]?.stringValue == "userMessage" }
            .flatMap(CodexItems.messageID)
    }
}
