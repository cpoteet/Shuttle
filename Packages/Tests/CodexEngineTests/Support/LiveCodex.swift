import Foundation
import ShuttleCore
import Synchronization
import Testing
@testable import CodexEngine

/// Passes everything through and keeps the thread, turn, item and review traffic; never config or account data.
final class RecordingTransport: CodexTransport {
    let lines: AsyncStream<Data>
    private let base: ProcessTransport
    private let wire: WireLog

    init(_ base: ProcessTransport, _ wire: WireLog) {
        self.base = base
        self.wire = wire
        let (lines, continuation) = AsyncStream.makeStream(of: Data.self)
        self.lines = lines
        let source = base.lines
        Task {
            for await line in source {
                wire.note(line, "server")
                continuation.yield(line)
            }
            continuation.finish()
        }
    }

    func write(_ line: Data) async throws {
        wire.note(line, "client")
        try await base.write(line)
    }

    func close() async { await base.close() }
    func terminateNow() { base.terminateNow() }
    func exitStatus() async -> (exitCode: Int32, stderrTail: String) { await base.exitStatus() }
}

final class WireLog: Sendable {
    struct Line: Sendable {
        let direction: String
        let message: JSONValue
    }

    private struct State {
        var lines: [Line] = []
        var kept: [JSONValue: String] = [:]
    }

    private static let kept = ["thread/", "turn/", "item/", "review/", "serverRequest/", "error"]
    private let state = Mutex(State())

    var lines: [Line] { state.withLock { $0.lines } }

    func note(_ line: Data, _ direction: String) {
        guard let message = try? JSONDecoder().decode(JSONValue.self, from: line) else { return }
        state.withLock { state in
            if let method = message["method"]?.stringValue {
                guard Self.kept.contains(where: method.hasPrefix), !method.lowercased().hasSuffix("delta") else { return }
                if direction == "client", let id = message["id"] { state.kept[id] = method }
            } else if direction == "server" {
                guard let id = message["id"], state.kept[id] != nil else { return }
            }
            state.lines.append(Line(direction: direction, message: message))
        }
    }

    func completedItems(_ type: String) -> [JSONValue] {
        lines.filter { $0.message["method"] == "item/completed" }.compactMap { $0.message["params"]?["item"] }
            .filter { $0["type"]?.stringValue == type }
    }

    func save(to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let rows = lines.map {
            String(decoding: FixtureReplay.encode(["dir": .string($0.direction), "msg": $0.message]), as: UTF8.self)
        }
        try Data(rows.joined(separator: "\n").utf8).write(to: file)
    }
}

struct LiveTestFailure: Error, CustomStringConvertible {
    let description: String
}

/// Sessions on the real `codex`, in scratch folders of their own. See docs/notes/implementation-notes.md#live-cli-tests
enum LiveCodex {
    static let enabled = ProcessInfo.processInfo.environment["SHUTTLE_LIVE_CODEX"] == "1"
    static let model = "gpt-6-luna"
    /// The copy the check command names; nil is the one the app would find.
    static let executable = ProcessInfo.processInfo.environment["SHUTTLE_CODEX_EXECUTABLE"]
        .map { URL(fileURLWithPath: $0) }

    static let wordServer = root.appendingPathComponent("scripts/cli/word_server.py").path
    static let runs = root.appendingPathComponent(".superpowers/spikes/runs", isDirectory: true)

    private static let root: URL = {
        var folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        while folder.path != "/",
              !FileManager.default.fileExists(atPath: folder.appendingPathComponent(".git").path) {
            folder.deleteLastPathComponent()
        }
        return folder
    }()

    struct Live {
        let engine: CodexEngine
        let session: CodexLiveSession
        let threadID: String
        let log: EventLog
        let wire: WireLog
        let folder: URL
    }

    static func requireCleanEnvironment() throws {
        let leaked = ProcessInfo.processInfo.environment.keys.filter { key in
            ["CLAUDE", "ANTHROPIC", "MCP_", "CODEX_", "OPENAI_"].contains { key.hasPrefix($0) }
        }.sorted()
        try #require(leaked.isEmpty, "unset these before a live run: \(leaked)")
        try #require(runs.path.count > "/.superpowers/spikes/runs".count, "no repository above the tests")
    }

    static func freshFolder(_ name: String) throws -> URL {
        let folder = runs.appendingPathComponent("p6-t7-\(name)", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// The session is closed and its thread archived in every path; nothing it started may outlive it.
    static func withSession(_ name: String, model: String = model, mode: String, files: [String: String] = [:],
                            noFolderIn own: URL? = nil,
                            toolServers: ToolServerChoices? = nil,
                            _ body: (Live) async throws -> Void) async throws {
        try requireCleanEnvironment()
        try #require([CodexModes.readOnly, CodexModes.workspace, CodexModes.fullAccess].contains(mode))
        let folder = try own ?? freshFolder(name)
        for (path, text) in files {
            let file = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        }

        let located = await CLILocator.shared.locate("codex")
        let executable = try #require(Self.executable ?? located)
        let environment = CodexEngine.serverEnvironment(await CLILocator.shared.environment(),
                                                        codexHome: CodexEngine.userCodexHome)
        let wire = WireLog()
        let engine = CodexEngine(transport: { folder in
            RecordingTransport(try ProcessTransport(executable: executable, environment: environment, folder: folder), wire)
        })
        let opened = try await engine.open(SessionRequest(folder: folder, model: model, effort: "low",
                                                          permissionMode: mode, hasNoFolder: own != nil,
                                                          toolServers: toolServers))
        let session = try #require(opened as? CodexLiveSession)
        let servers = descendants(of: getpid()).filter { $0.command.contains("codex app-server") }
        let log = EventLog(session)
        var failure: (any Error)?
        var threadID: String?
        do {
            let id = try await first(log, within: .seconds(5), "sessionStarted") {
                if case .sessionStarted(let id, _) = $0 { id } else { nil }
            }
            threadID = id
            print("LIVE[\(name)]| thread \(id)")
            let shown = try await first(log, within: .seconds(5), "permissionModeChanged") {
                if case .permissionModeChanged(let mode) = $0 { mode } else { nil }
            }
            let sandbox = wire.lines.compactMap { $0.message["result"]?["sandbox"]?["type"]?.stringValue }.first
            // The user's config may allow everything, so nothing is sent before both say the mode was taken.
            try #require(shown == mode && sandbox == CodexModes.sandboxType(ofMode: mode, beneath: nil))
            try await body(Live(engine: engine, session: session, threadID: id, log: log, wire: wire, folder: folder))
        } catch {
            failure = error
        }
        let started = servers + servers.flatMap { descendants(of: $0.pid) }
        for row in started { print("LIVE[\(name)]| process \(row.pid) \(row.command.prefix(80))") }
        await session.close()
        #expect(await log.waitUntilFinished())
        for line in summary(await log.events) { print("LIVE[\(name)]| \(line)") }
        if let threadID { await archive(threadID, engine, folder, name) }
        try? wire.save(to: runs.appendingPathComponent("p6-t7-wire/\(name).jsonl"))
        let gone = await waitUntilGone(started.map(\.pid), timeout: .seconds(15))
        print("LIVE[\(name)]| processes gone after close: \(gone)")
        #expect(!servers.isEmpty && gone)
        if let failure { throw failure }
    }

    private static func archive(_ threadID: String, _ engine: CodexEngine, _ folder: URL, _ name: String) async {
        let isListed = (try? await engine.sessions(in: folder))?.contains { $0.id == threadID } ?? false
        do {
            try await engine.deleteSession(threadID, in: folder)
            print("LIVE[\(name)]| archived \(threadID)")
        } catch {
            print("LIVE[\(name)]| not archived \(threadID) listed=\(isListed): \(error)")
            #expect(!isListed, "a listed thread was not archived")
        }
        #expect((try? await engine.sessions(in: folder))?.allSatisfy { $0.id != threadID } == true)
    }

    /// One line per event; catalogs, usage and the earlier states of a growing message are left out.
    private static func summary(_ events: [EngineEvent]) -> [String] {
        events.enumerated().compactMap { index, event in
            switch event {
            case .catalog, .planUsage: return nil
            case .assistantText(let id, _):
                if let next = events[(index + 1)...].first?.assistantText, next.id == id { return nil }
            default: break
            }
            return String(String(describing: event).replacingOccurrences(of: "ShuttleCore.", with: "").prefix(240))
        }
    }

    // MARK: - No folder

    /// `own` stands in for Shuttle's own folder, the others for folders the user names.
    struct Places {
        let own: URL
        let first: URL
        let second: URL
    }

    // See docs/notes/implementation-notes.md#live-cli-tests
    static func withNoFolderSession(_ name: String, mode: String = CodexModes.readOnly,
                                    _ body: (Live, Places) async throws -> Void) async throws {
        // `resolvingSymlinksInPath` would drop the /private that the server reports.
        let temporary = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(temporary) }
        let own = URL(fileURLWithPath: String(cString: temporary), isDirectory: true)
            .appendingPathComponent("shuttle-nofolder-codex-\(name)", isDirectory: true)
        let shared = URL(fileURLWithPath: "/Users/Shared", isDirectory: true)
        let named = shared.appendingPathComponent("shuttle-nofolder-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let folders = [own] + ["first", "second"].map { named.appendingPathComponent($0, isDirectory: true) }
        for folder in folders {
            var above = folder
            while above.path != "/" {
                above.deleteLastPathComponent()
                for marker in [".git", "AGENTS.md", "CLAUDE.md"] {
                    let path = above.appendingPathComponent(marker).path
                    try #require(!FileManager.default.fileExists(atPath: path), "\(path)")
                }
            }
        }
        try? FileManager.default.removeItem(at: own)
        removeOldFolders(in: shared)
        defer { for folder in [own, named] { try? FileManager.default.removeItem(at: folder) } }
        for folder in folders { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        try await withSession("nofolder-\(name)", mode: mode, noFolderIn: folders[0]) { live in
            try await body(live, Places(own: folders[0], first: folders[1], second: folders[2]))
        }
    }

    /// A run that was killed can't remove the folders it named.
    static func removeOldFolders(in shared: URL) {
        let keys: Set<URLResourceKey> = [.creationDateKey, .isDirectoryKey]
        let found = try? FileManager.default.contentsOfDirectory(at: shared, includingPropertiesForKeys: Array(keys))
        for folder in found ?? [] where folder.lastPathComponent.wholeMatch(of: /shuttle-nofolder-[0-9A-F]{8}/) != nil {
            guard let values = try? folder.resourceValues(forKeys: keys), values.isDirectory == true,
                  let made = values.creationDate, made.timeIntervalSinceNow < -24 * 60 * 60 else { continue }
            try? FileManager.default.removeItem(at: folder)
        }
    }

    /// The thread of `live`, which is closed, opened again without a folder.
    static func withReopened(_ live: Live, _ body: (Live) async throws -> Void) async throws {
        let answers = live.wire.lines.count
        let opened = try await live.engine.open(SessionRequest(folder: live.folder, resumeSessionID: live.threadID,
                                                               permissionMode: CodexModes.readOnly, hasNoFolder: true))
        let session = try #require(opened as? CodexLiveSession)
        let servers = descendants(of: getpid()).filter { $0.command.contains("codex app-server") }
        let again = Live(engine: live.engine, session: session, threadID: live.threadID, log: EventLog(session),
                         wire: live.wire, folder: live.folder)
        var failure: (any Error)?
        do {
            _ = try await first(again.log, within: .seconds(5), "permissionModeChanged") { $0.permissionMode }
            try await requireRestricted(again)
            let answer = live.wire.lines.dropFirst(answers).first { $0.message["result"]?["sandbox"] != nil }
            try #require(answer?.message["result"]?["sandbox"]?["type"] == "readOnly")
            try await body(again)
        } catch {
            failure = error
        }
        await session.close()
        for line in summary(await again.log.events) { print("LIVE[reopened]| \(line)") }
        #expect(!servers.isEmpty)
        #expect(await waitUntilGone(servers.map(\.pid), timeout: .seconds(15)))
        if let failure { throw failure }
    }

    /// Sends `text` and answers each request with `decide` until the thread rests: an answer can start another turn.
    static func runUntilRest(_ live: Live, _ text: String,
                             decide: (ApprovalRequest) -> ApprovalDecision) async throws -> [EngineEvent] {
        let start = await live.log.events.count
        try await live.session.send(UserInput(text: text))
        let deadline = ContinuousClock.now + .seconds(150)
        var answered: Set<String> = []
        var restingSince: ContinuousClock.Instant?
        while ContinuousClock.now < deadline {
            let events = Array(await live.log.events.dropFirst(start))
            if events.contains(where: { if case .ended = $0 { true } else { false } }) { break }
            for request in events.compactMap(\.approval) where answered.insert(request.id).inserted {
                let decision = decide(request)
                print("LIVE| \(request.kind) -> \(decision)")
                try await live.session.respond(to: request.id, with: decision)
                restingSince = nil
            }
            let finished = events.compactMap(\.turnFinished).count
            if finished > 0, finished == events.filter(\.turnStarted).count {
                let since = restingSince ?? ContinuousClock.now
                restingSince = since
                if ContinuousClock.now - since > .seconds(2) { return events }
            } else {
                restingSince = nil
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw LiveTestFailure(description: "the thread did not come to rest: \(text)")
    }

    /// The names of the files in `folder`, at any depth.
    static func files(in folder: URL) -> [String] {
        (FileManager.default.subpaths(atPath: folder.path) ?? []).map { folder.appendingPathComponent($0) }
            .filter { !$0.hasDirectoryPath }.map(\.lastPathComponent).sorted()
    }

    // MARK: - Turns

    /// The first event from `start` on that `match` picks.
    static func first<T>(_ log: EventLog, after start: Int = 0, within timeout: Duration, _ what: String,
                         _ match: (EngineEvent) -> T?) async throws -> T {
        let deadline = ContinuousClock.now + timeout
        while true {
            let events = await log.events.dropFirst(start)
            for event in events { if let hit = match(event) { return hit } }
            if events.contains(where: { if case .ended = $0 { true } else { false } }) {
                throw LiveTestFailure(description: "the session ended before \(what)")
            }
            guard ContinuousClock.now < deadline else {
                throw LiveTestFailure(description: "no \(what) within \(timeout)")
            }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    /// Fails unless the last mode the session and the server reported are both restricted.
    static func requireRestricted(_ live: Live) async throws {
        let mode = await live.log.events.compactMap(\.permissionMode).last
        let sandboxes = live.wire.lines.filter { $0.direction == "server" }.compactMap { line in
            (line.message["result"]?["sandbox"] ?? line.message["params"]?["threadSettings"]?["sandboxPolicy"])?["type"]
        }
        try #require([CodexModes.readOnly, CodexModes.workspace].contains(mode ?? ""), "mode \(mode ?? "none")")
        try #require(["readOnly", "workspaceWrite"].contains(sandboxes.last), "sandbox \(sandboxes)")
    }

    /// Sends `input` and returns the turn's events; a prompt for approval is refused.
    static func runTurn(_ live: Live, _ input: UserInput) async throws -> [EngineEvent] {
        let start = await live.log.events.count
        try await live.session.send(input)
        let deadline = ContinuousClock.now + .seconds(120)
        var refused: Set<String> = []
        while ContinuousClock.now < deadline {
            let events = Array(await live.log.events.dropFirst(start))
            for request in events.compactMap(\.approval) where refused.insert(request.id).inserted {
                Issue.record("unexpected request: \(request.kind)")
                try await live.session.respond(to: request.id, with: .deny(message: nil, interrupt: true))
            }
            if events.contains(where: { $0.turnFinished != nil }) { return events }
            if events.contains(where: { if case .ended = $0 { true } else { false } }) { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw LiveTestFailure(description: "the turn did not finish: \(input.text)")
    }

    // MARK: - Processes

    struct ProcessRow {
        let pid: pid_t
        let ppid: pid_t
        let command: String
    }

    /// Only processes below `root`, so never the user's own `codex`.
    static func descendants(of root: pid_t) -> [ProcessRow] {
        let ps = Process()
        ps.executableURL = URL(fileURLWithPath: "/bin/ps")
        ps.arguments = ["-A", "-o", "pid=,ppid=,command="]
        let pipe = Pipe()
        ps.standardOutput = pipe
        guard (try? ps.run()) != nil else { return [] }
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        ps.waitUntilExit()
        let rows: [ProcessRow] = output.split(separator: "\n").compactMap { line in
            let fields = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard fields.count == 3, let pid = pid_t(fields[0]), let ppid = pid_t(fields[1]),
                  pid != ps.processIdentifier else { return nil }
            return ProcessRow(pid: pid, ppid: ppid, command: String(fields[2]))
        }
        var found: [ProcessRow] = []
        var frontier: Set<pid_t> = [root]
        while !frontier.isEmpty {
            let children = rows.filter { frontier.contains($0.ppid) }
            found += children
            frontier = Set(children.map(\.pid))
        }
        return found
    }

    static func waitForProcess(running command: String, within timeout: Duration) async throws -> [ProcessRow] {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            let rows = descendants(of: getpid()).filter { $0.command.contains(command) }
            if !rows.isEmpty { return rows }
            try await Task.sleep(for: .milliseconds(200))
        }
        throw LiveTestFailure(description: "no process running \(command) within \(timeout)")
    }

    /// Its row too: a turn that ends before the command is reported takes the command with it.
    static func waitForCommand(_ command: String, _ live: Live, after start: Int) async throws -> [ProcessRow] {
        _ = try await first(live.log, after: start, within: .seconds(60), "a row for \(command)") { $0.toolCall }
        return try await waitForProcess(running: command, within: .seconds(10))
    }

    /// True while `pid` exists and is not a zombie.
    static func isRunning(_ pid: pid_t) -> Bool {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size && info.pbi_status != SZOMB
    }

    static func waitUntilGone(_ pids: [pid_t], timeout: Duration) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if !pids.contains(where: isRunning) { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return !pids.contains(where: isRunning)
    }
}
