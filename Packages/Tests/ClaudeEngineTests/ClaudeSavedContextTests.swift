import Foundation
import ShuttleCore
import Synchronization
import Testing
@testable import ClaudeEngine

// See docs/notes/implementation-notes.md#context-of-a-saved-session
struct ClaudeSavedContextTests {
    private struct Saved {
        let engine: ClaudeEngine
        let id: String
        let folder: URL
        let file: URL
        let root: URL

        func usage(model: String? = nil) async -> ContextUsage? {
            await engine.savedContextUsage(of: id, in: folder, runFolder: folder, model: model)
        }

        /// Of every process so far.
        func requests() -> [String] {
            let text = (try? String(contentsOf: root.appendingPathComponent("stdin.log"), encoding: .utf8)) ?? ""
            return text.split(separator: "\n").compactMap {
                (try? JSONValue(parsing: Data($0.utf8)))?["request"]?["subtype"]?.stringValue
            }
        }
    }

    private static let line = #"{"type":"user","cwd":"FOLDER","message":{"role":"user","content":"hi"}}"# + "\n"

    /// Reading n has n thousand tokens.
    private static func withSaved(control: String = "ok", _ body: (Saved) async throws -> Void) async throws {
        try await withTempFolder { root in
            let folder = root.standardizedFileURL
            let readings = (1...4).map {
                #"{"totalTokens":\#($0)000,"maxTokens":100000,"isAutoCompactEnabled":true,"autoCompactThreshold":90000,"#
                    + #""categories":[{"id":"messages","name":"Messages","tokens":5,"kind":"used"}]}"#
            }
            try (readings.joined(separator: "\n") + "\n").write(to: root.appendingPathComponent("get_context_usage"),
                                                                atomically: true, encoding: .utf8)
            let projects = root.appendingPathComponent("projects", isDirectory: true)
            let directory = ClaudeProjectDirectory.projectDirectory(for: folder, root: projects)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let id = UUID().uuidString.lowercased()
            let file = directory.appendingPathComponent(id + ".jsonl")
            try Data(line.replacingOccurrences(of: "FOLDER", with: folder.path).utf8).write(to: file)
            let script = try #require(Bundle.module.url(forResource: "fake-claude-control", withExtension: "sh",
                                                        subdirectory: "Fixtures"))
            let engine = ClaudeEngine(locator: CLILocator(shell: NoLoginShell()), executableOverride: script,
                                      extraEnvironment: ["FAKE_CONTROL": control, "FAKE_REPLIES": root.path,
                                                         "FAKE_STDIN_LOG": root.appendingPathComponent("stdin.log").path],
                                      projectsRoot: projects,
                                      tasksRoot: root.appendingPathComponent("tasks", isDirectory: true))
            try await body(Saved(engine: engine, id: id, folder: folder, file: file, root: root))
        }
    }

    /// The reading starts no servers, so its breakdown would lack their tools.
    @Test(.timeLimit(.minutes(1)))
    func aSavedSessionGivesTotalsOnly() async throws {
        try await Self.withSaved { saved in
            #expect(await saved.usage() == ContextUsage(usedTokens: 1000, windowTokens: 100_000,
                                                        autoCompactTokens: 90_000, breakdownNeedsSession: true))
            #expect(saved.requests() == ["initialize", "get_context_usage"])
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aReadingIsKeptUntilTheSessionOrTheModelChanges() async throws {
        try await Self.withSaved { saved in
            #expect(await saved.usage()?.usedTokens == 1000)
            #expect(await saved.usage()?.usedTokens == 1000)
            #expect(await saved.usage(model: "haiku")?.usedTokens == 2000)
            let handle = try FileHandle(forWritingTo: saved.file)
            try handle.seekToEnd()
            try handle.write(contentsOf: Data(#"{"type":"mode","mode":"normal"}"#.utf8))
            try handle.close()
            #expect(await saved.usage()?.usedTokens == 3000)
            await saved.engine.cliChanged()
            #expect(await saved.usage()?.usedTokens == 4000)
        }
    }

    @Test(.timeLimit(.minutes(1)), arguments: ["error", "exit"])
    func aFailedReadingIsAskedForAgain(control: String) async throws {
        try await Self.withSaved(control: control) { saved in
            #expect(await saved.usage() == nil)
            let asked = saved.requests().count
            #expect(await saved.usage() == nil)
            #expect(saved.requests().count == 2 * asked)
        }
    }

    /// Each process takes about 200 MB, and someone going through their sessions leaves most before it answers.
    @Test(.timeLimit(.minutes(1)))
    func readingsRunOneAtATimeAndAbandonedOnesNotAtAll() async {
        let context = ClaudeSavedContext()
        let stamp = FileStamp(modified: Date(timeIntervalSince1970: 0), size: 1)
        let opened = Mutex<[String]>([])
        let (gate, release) = AsyncStream<Void>.makeStream()
        func read(_ id: String) -> Task<ContextUsage?, Never> {
            Task {
                await context.usage(of: id, model: nil, stamp: stamp) {
                    opened.withLock { $0.append(id) }
                    if id == "first" { for await _ in gate {} }
                    return nil
                }
            }
        }
        let first = read("first")
        while opened.withLock({ $0.isEmpty }) { await Task.yield() }
        let left = read("left")
        let last = read("last")
        left.cancel()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(opened.withLock { $0 } == ["first"])
        release.finish()
        for reading in [first, left, last] { _ = await reading.value }
        #expect(opened.withLock { $0 } == ["first", "last"])
    }

    @Test(.timeLimit(.minutes(1)))
    func anUnknownSessionStartsNoProcess() async throws {
        try await Self.withSaved { saved in
            let usage = await saved.engine.savedContextUsage(of: UUID().uuidString, in: saved.folder,
                                                             runFolder: saved.folder, model: nil)
            #expect(usage == nil && saved.requests().isEmpty)
        }
    }

    /// Under the session's own id the CLI would list it as running, as if another app had it open.
    @Test func theReadingWorksOnACopyThatIsNeverSaved() {
        var request = SessionRequest(folder: URL(fileURLWithPath: "/tmp"), copiedSessionID: "saved")
        request.model = "haiku"
        let arguments = ClaudeArguments.build(request, purpose: .context, newSessionID: "new", extra: [])
        let resume = arguments.firstIndex(of: "--resume").map { Array(arguments[$0...].prefix(5)) }
        #expect(resume == ["--resume", "saved", "--fork-session", "--session-id", "new"])
        #expect(arguments.contains("--no-session-persistence") && arguments.contains("--strict-mcp-config"))
        #expect(arguments.contains(#"{"disableAllHooks":true}"#) && arguments.contains("haiku"))
    }
}
