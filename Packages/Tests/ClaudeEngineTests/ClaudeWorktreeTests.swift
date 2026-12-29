import Foundation
import ShuttleCore
import Testing
@testable import ClaudeEngine

/// The lines are those of Claude Code 2.1.358.
final class ClaudeWorktreeTests {
    private let main = FileManager.default.temporaryDirectory
        .appending(path: "ShuttleClaudeWorktree-\(UUID().uuidString)", directoryHint: .isDirectory)
        .resolvingSymlinksInPath()
    private var worktree: URL { main.appending(path: ".claude/worktrees/probe", directoryHint: .isDirectory) }

    init() throws {
        for folder in [".git/worktrees/probe", ".claude/worktrees/probe/sub", "sub"] {
            try FileManager.default.createDirectory(at: main.appending(path: folder), withIntermediateDirectories: true)
        }
        try Data("gitdir: \(main.path)/.git/worktrees/probe\n".utf8).write(to: worktree.appending(path: ".git"))
    }

    deinit { try? FileManager.default.removeItem(at: main) }

    private func moves(_ mapper: inout ClaudeEventMapper, _ line: String) -> [URL?] {
        mapper.map(line: Data(line.utf8)).compactMap { if case .worktreeChanged(let to) = $0 { .some(to) } else { nil } }
    }

    private func start(in folder: URL) -> String {
        #"{"type":"system","subtype":"init","session_id":"s1","cwd":"\#(folder.path)"}"#
    }

    private func call(_ name: String) -> String {
        #"{"type":"assistant","message":{"id":"m","content":[{"type":"tool_use","id":"t-\#(name)","name":"\#(name)","input":{}}]}}"#
    }

    private func result(of name: String, _ field: String, _ folder: URL, isError: Bool = false) -> String {
        #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t-\#(name)","is_error":\#(isError),"content":"x"}]},"tool_use_result":{"\#(field)":"\#(folder.path)"}}"#
    }

    private func paths(_ moves: [URL?]) -> [String?] { moves.map { $0?.path } }

    @Test func enteringAndLeavingAreReportedAtOnce() {
        var mapper = ClaudeEventMapper(folder: main)
        #expect(paths(moves(&mapper, start(in: main))) == [nil])
        #expect(moves(&mapper, call("EnterWorktree")).isEmpty)
        #expect(paths(moves(&mapper, result(of: "EnterWorktree", "worktreePath", worktree))) == [worktree.path])
        #expect(moves(&mapper, start(in: worktree)).isEmpty)
        _ = moves(&mapper, call("ExitWorktree"))
        #expect(paths(moves(&mapper, result(of: "ExitWorktree", "restoredCwd", main))) == [nil])
    }

    @Test func aFailedMoveAndAnotherToolsPathChangeNothing() {
        var mapper = ClaudeEventMapper(folder: main)
        for (name, isError) in [("EnterWorktree", true), ("Bash", false)] {
            _ = moves(&mapper, call(name))
            #expect(moves(&mapper, result(of: name, "worktreePath", worktree, isError: isError)).isEmpty)
        }
    }

    @Test func aTurnThatStartsElsewhereIsFollowed() throws {
        var mapper = ClaudeEventMapper(folder: main)
        #expect(paths(moves(&mapper, start(in: main.appending(path: "sub")))) == [nil])
        #expect(paths(moves(&mapper, start(in: worktree.appending(path: "sub")))) == [worktree.path])
        var folderless = ClaudeEventMapper()
        #expect(moves(&folderless, start(in: worktree)).isEmpty)
    }

    @Test func aSavedSessionShowsTheWorktreeItWasLeftIn() throws {
        func left(in folders: URL..., then side: URL? = nil) -> [String?] {
            let lines = ([main] + folders).map { ($0, false) } + (side.map { [($0, true)] } ?? [])
            let text = lines.map { place, isSide in
                #"{"type":"user","uuid":"\#(UUID())","isSidechain":\#(isSide),"cwd":"\#(place.path)","message":{"role":"user","content":"hi"}}"#
            }.joined(separator: "\n") + "\n"
            return ClaudeHistoryReader.entries(from: Data(text.utf8), folder: main).compactMap {
                if case .event(.worktreeChanged(let to)) = $0 { .some(to?.path) } else { nil }
            }
        }
        #expect(left(in: worktree) == [worktree.path])
        #expect(left(in: main, then: worktree).isEmpty)
        #expect(left(in: worktree, main) == [worktree.path, nil])
        try FileManager.default.removeItem(at: worktree)
        #expect(left(in: worktree).isEmpty)
    }
}
