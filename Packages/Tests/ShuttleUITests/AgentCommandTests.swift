import AppKit
import ShuttleCore
import SwiftUI
import Testing
@testable import ShuttleUI

@MainActor
@Suite struct AgentCommandTests {
    // MARK: - Which blocks run

    @Test(arguments: ["bash", "sh", "zsh", "shell", "Bash"])
    func shellLabelsRun(_ language: String) {
        #expect(AgentCommand.text(language: language, code: "swift test") == "swift test")
    }

    @Test(arguments: ["", "text", "swift", "console", "diff"])
    func otherLabelsDoNot(_ language: String) {
        #expect(AgentCommand.text(language: language, code: "swift test") == nil)
    }

    @Test(arguments: ["cd a\nls", "", "  ", "$ ls", "% ls", "# only a note", "ls\u{202E}gpj", "ls \u{200B}", "ls\u{00A0}-l",
                      "ls\u{7}", "echo \u{3164}"])
    func otherCodeDoesNot(_ code: String) {
        #expect(AgentCommand.text(language: "bash", code: code) == nil)
    }

    @Test func spaceAroundTheCommandIsLeftOut() {
        #expect(AgentCommand.text(language: "bash", code: "  open é.html \n") == "open é.html")
    }

    // MARK: - Finished blocks

    private func block(_ text: String) -> MarkdownBlock? { MarkdownContentView.parseBlocks(from: text).last }

    @Test func aBlockStillBeingWrittenIsNotClosed() {
        #expect(block("```bash\nrm -rf /tmp/a") == .codeBlock(language: "bash", code: "rm -rf /tmp/a", isClosed: false))
        #expect(block("```bash\nrm -rf /tmp/a\n```") == .codeBlock(language: "bash", code: "rm -rf /tmp/a"))
    }

    @Test func aStreamedReplyRunsNothingBeforeItsFenceCloses() {
        let parser = StreamingMarkdownParser()
        let full = "Run this:\n\n```bash\nrm -rf /tmp/a/b\n```\n"
        for length in 1...full.count {
            let text = String(full.prefix(length))
            for case .codeBlock(_, let code, let isClosed) in parser.groups(for: text) where isClosed {
                #expect(code == "rm -rf /tmp/a/b")
            }
        }
        #expect(parser.groups(for: full).last == .codeBlock(language: "bash", code: "rm -rf /tmp/a/b"))
    }

    // MARK: - Wrapping

    private func height(_ code: String, language: String = "bash", isClosed: Bool = true) -> CGFloat {
        let host = NSHostingView(rootView: CodeBlockView(language: language, code: code, isClosed: isClosed)
            .frame(width: 400))
        host.layoutSubtreeIfNeeded()
        return host.fittingSize.height
    }

    @Test func aLongLineWrapsOnceItIsWhole() {
        let long = "open /private/tmp/" + String(repeating: "a-long-folder/", count: 12)
        #expect(height(long) > height("ls") + 20)
        #expect(height(long, language: "") > height("ls", language: "") + 20)
        #expect(height(long, isClosed: false) < height("ls") + 20)
        #expect(height(long + "\nls") < height("ls\nls") + 20)
    }

    // MARK: - Running

    private func folder() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "shuttle-ui-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    @Test func runningShowsTheOutput() async {
        let runs = CommandRuns(logs: folder())
        let details = PanelDetails()
        let runner = CommandRunner(runs: runs, details: details)
        runner.place = .init(session: "s", folder: URL(fileURLWithPath: "/tmp"), isInPanel: false)
        runner.run("sleep 30")
        let run = runner.latest("sleep 30")
        #expect(run?.folder.path == "/tmp")
        #expect(details.stack == run.map { [.command($0)] })
        details.closeAll()
        runner.run("sleep 30")
        #expect(details.stack == run.map { [.command($0)] })
        #expect(runs.runningCount == 1)
        runs.terminateAllNow()
    }

    @Test func aRunFromASideChatGoesBackToIt() {
        let runs = CommandRuns(logs: folder())
        let details = PanelDetails()
        details.show(.sideChat)
        let runner = CommandRunner(runs: runs, details: details)
        runner.place = .init(session: "s", folder: URL(fileURLWithPath: "/tmp"), isInPanel: true)
        runner.run("true")
        #expect(details.stack.count == 2)
        details.back()
        #expect(details.current == .sideChat)
        runs.terminateAllNow()
    }

    @Test func activityListsACommandOnlyWhileItRuns() async {
        let runs = CommandRuns(logs: folder())
        func height() -> CGFloat {
            let host = NSHostingView(rootView: VStack { RunningCommands(runs: runs, session: "s") { _ in } }
                .frame(width: 300))
            host.layoutSubtreeIfNeeded()
            return host.fittingSize.height
        }
        let empty = height()
        let run = runs.run("sleep 30", in: URL(fileURLWithPath: "/tmp"), session: "s")
        #expect(height() > empty + 40)
        run.stop()
        for _ in 0..<500 where run.isRunning { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(height() == empty)
    }

    // MARK: - The panel

    @Test func theStatusNamesTheExitCode() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        func text(_ status: TaskStatus, _ state: CommandRun.State) -> String {
            let task = TaskItem(id: "a", kind: .command, description: "a", status: status, startedAt: start,
                                endedAt: status == .running ? nil : start.addingTimeInterval(4))
            return CommandStatusLine.text(of: task, state: state, now: start.addingTimeInterval(4))
        }
        #expect(text(.running, .running) == "Running · 0:04")
        #expect(text(.completed, .exited(0)) == "Completed · 0:04")
        #expect(text(.failed, .exited(127)) == "Failed · 0:04 · exit code 127")
        #expect(text(.stopped, .stopped) == "Stopped · 0:04")
    }

    @Test func theOutputKeepsItsBlankLines() async throws {
        let log = folder().appendingPathExtension("log")
        try Data("a\n\nb\n".utf8).write(to: log)
        defer { try? FileManager.default.removeItem(at: log) }
        let task = TaskItem(id: "a", kind: .command, description: "a", status: .completed, output: .log(log))
        let loader = TaskOutputPanel.loader(task: task, currentTask: { task }, loadTranscript: { _ in nil },
                                            keepsBlankLines: true)
        await loader.refresh()
        #expect(loader.content == .log("a\n\nb"))
    }

    @Test func aSilentCommandSaysSo() {
        #expect(TaskOutputContentView.emptyText(isRunning: true) == "No output yet.")
        #expect(TaskOutputContentView.emptyText(isRunning: false) == "No output.")
    }
}
