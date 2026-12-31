import Foundation
import ShuttleCore
import Synchronization
import Testing
@testable import ClaudeEngine

/// Sessions launched without the user's choices, answered with the `claude-p6-*` captures' own control replies.
@Suite struct ClaudeDefaultsTests {
    // MARK: - Launch flags

    @Test func aModeOutsideTheMenuHasAName() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("shuttle-\(UUID().uuidString)")
        let engine: any AgentEngine = ClaudeEngine(projectsRoot: root, tasksRoot: root)
        #expect(engine.modeOption(for: "default")?.name == "Manual")
        #expect(engine.modeOption(for: "dontAsk") == PermissionModeOption(
            id: "dontAsk", name: "Don’t ask", summary: "Denies anything that would need approval", isReportedOnly: true))
        #expect(engine.modeOption(for: "nonsense") == nil)
    }

    @Test func launchWithoutChoicesSendsNoDefaults() {
        let args = ClaudeArguments.build(SessionRequest(folder: URL(fileURLWithPath: "/tmp/project")),
                                         newSessionID: "abc", extra: [])
        #expect(!args.contains("--model"))
        #expect(!args.contains("--effort"))
        #expect(!args.contains("--permission-mode"))
        #expect(args.contains("--allow-dangerously-skip-permissions"))
    }

    // MARK: - Replaying a capture's control replies

    private static func controlScript() throws -> URL {
        let url = try #require(Bundle.module.url(forResource: "fake-claude-control", withExtension: "sh",
                                                 subdirectory: "Fixtures"))
        try #require(FileManager.default.isExecutableFile(atPath: url.path))
        return url
    }

    private static func jsonObjects(_ lines: [Data]) -> [NSDictionary] {
        lines.compactMap { try? JSONSerialization.jsonObject(with: $0) as? NSDictionary }
    }

    /// One file per control subtype in `folder`, holding the capture's successful replies to it in order.
    private static func writeReplies(of fixture: String, to folder: URL) throws {
        var subtypes: [String: String] = [:]
        for object in jsonObjects(try FixtureLine.lines(fixture + ".sent"))
        where object["type"] as? String == "control_request" {
            if let id = object["request_id"] as? String,
               let subtype = (object["request"] as? NSDictionary)?["subtype"] as? String {
                subtypes[id] = subtype
            }
        }
        var replies: [String: [String]] = [:]
        for object in jsonObjects(try FixtureLine.lines(fixture)) where object["type"] as? String == "control_response" {
            guard let response = object["response"] as? NSDictionary, response["subtype"] as? String == "success",
                  let id = response["request_id"] as? String, let subtype = subtypes[id] else { continue }
            let payload = try response["response"].map { try JSONSerialization.data(withJSONObject: $0) } ?? Data()
            replies[subtype, default: []].append(String(decoding: payload, as: UTF8.self))
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (subtype, lines) in replies {
            try (lines.joined(separator: "\n") + "\n").write(to: folder.appendingPathComponent(subtype), atomically: true,
                                                             encoding: .utf8)
        }
    }

    private static func stdinObjects(_ folder: URL) -> [NSDictionary] {
        guard let text = try? String(contentsOf: folder.appendingPathComponent("stdin.log"), encoding: .utf8) else {
            return []
        }
        // These follow a successful initialize reply on their own clock; PlanUsageTests and ClaudeContextTests.
        return jsonObjects(text.split(separator: "\n").map { Data($0.utf8) }).filter {
            !["get_usage", "get_context_usage", "mcp_status"].contains(subtype($0))
        }
    }

    private static func subtype(_ object: NSDictionary) -> String? {
        (object["request"] as? NSDictionary)?["subtype"] as? String
    }

    private static func kinds(_ folder: URL) -> [String] {
        stdinObjects(folder).map { subtype($0) ?? ($0["type"] as? String ?? "?") }
    }

    private static func fastModeValues(_ folder: URL) -> [Bool] {
        stdinObjects(folder).compactMap {
            (($0["request"] as? NSDictionary)?["settings"] as? NSDictionary)?["fastMode"] as? Bool
        }
    }

    private static func waitForStdin(_ folder: URL, until condition: ([String]) -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < deadline {
            if condition(kinds(folder)) { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition(kinds(folder))
    }

    /// A session opened by `ClaudeEngine` on the fake CLI, which answers controls with `fixture`'s replies.
    private static func open(replaying fixture: String?, fastMode: Bool? = nil, replies: [String: String] = [:],
                             environment: [String: String] = [:],
                             _ body: (any LiveSession, EventLog, URL) async throws -> Void) async throws {
        try await withTempFolder { root in
            let folder = root.appendingPathComponent("work", isDirectory: true)
            let repliesFolder = root.appendingPathComponent("replies", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: repliesFolder, withIntermediateDirectories: true)
            if let fixture { try writeReplies(of: fixture, to: repliesFolder) }
            for (subtype, line) in replies {
                try (line + "\n").write(to: repliesFolder.appendingPathComponent(subtype), atomically: true,
                                        encoding: .utf8)
            }
            let engine = ClaudeEngine(locator: CLILocator(shell: NoLoginShell()),
                                      executableOverride: try controlScript(),
                                      extraEnvironment: ["FAKE_CONTROL": "ok", "FAKE_STDIN_LOG": "stdin.log",
                                                         "FAKE_REPLIES": repliesFolder.path]
                                          .merging(environment) { $1 },
                                      projectsRoot: root.appendingPathComponent("projects", isDirectory: true),
                                      tasksRoot: root.appendingPathComponent("tasks", isDirectory: true))
            let session = try await engine.open(SessionRequest(folder: folder, fastMode: fastMode))
            let log = EventLog(session.events)
            do {
                try await body(session, log, folder)
            } catch {
                await session.close()
                throw error
            }
            await session.close()
        }
    }

    private static func efforts(_ events: [EngineEvent]) -> [String] {
        events.compactMap { if case let .effortChanged(effort) = $0 { effort } else { nil } }
    }

    private static func models(_ events: [EngineEvent]) -> [String] {
        events.compactMap { if case let .modelChanged(model) = $0 { model } else { nil } }
    }

    private static func modes(_ events: [EngineEvent]) -> [String] {
        events.compactMap { if case let .permissionModeChanged(mode) = $0 { mode } else { nil } }
    }

    // MARK: - Starting values

    @Test(.timeLimit(.minutes(1)))
    func startingModeModelAndEffortFromTheCLI() async throws {
        try await Self.open(replaying: "claude-p6-no-flags-user-settings") { _, log, folder in
            #expect(await log.wait { !Self.efforts($0).isEmpty }, "\(log.events.map(EventLog.summary))")
            let events = log.events
            #expect(Self.modes(events) == ["auto"])
            #expect(Self.models(events) == ["claude-opus-5-5"])
            #expect(Self.efforts(events) == ["high"])
            let modeIndex = events.firstIndex(of: .permissionModeChanged("auto"))
            let modelIndex = events.firstIndex(of: .modelChanged("claude-opus-5-5"))
            #expect(modeIndex != nil && modelIndex != nil && modeIndex! < modelIndex!)
            #expect(Self.kinds(folder) == ["initialize", "get_settings"])
            let request = try #require(Self.stdinObjects(folder).last)
            #expect((request["request_id"] as? String)?.hasPrefix(ClaudeSettings.requestIDPrefix) == true)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func projectSettingsAreRead() async throws {
        try await Self.open(replaying: "claude-p6-no-flags-project-settings") { _, log, _ in
            #expect(await log.wait { !Self.efforts($0).isEmpty }, "\(log.events.map(EventLog.summary))")
            #expect(Self.modes(log.events) == ["plan"])
            #expect(Self.models(log.events) == ["claude-haiku-5-5"])
            #expect(Self.efforts(log.events) == ["low"])
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func effortRereadAfterSetModel() async throws {
        try await Self.open(replaying: "claude-p6-set-model-moves-effort") { session, log, folder in
            #expect(await log.wait { Self.efforts($0) == ["high"] }, "\(log.events.map(EventLog.summary))")
            try await session.perform(.setModel("haiku"))
            #expect(await log.wait { Self.efforts($0) == ["high", "medium"] }, "\(log.events.map(EventLog.summary))")
            #expect(Self.kinds(folder) == ["initialize", "get_settings", "set_model", "get_settings"])
            #expect(Self.models(log.events) == ["claude-opus-5-5", "claude-haiku-5-5"])
            let events = log.events
            let model = try #require(events.firstIndex(of: .modelChanged("claude-haiku-5-5")))
            let effort = try #require(events.firstIndex(of: .effortChanged("medium")))
            #expect(model < effort)
        }
    }

    // MARK: - Fast mode

    @Test(.timeLimit(.minutes(1)))
    func fastFollowsSettingsWhenUnchosen() async throws {
        try await Self.open(replaying: "claude-p6-no-flags-project-fast-mode") { _, _, folder in
            #expect(await Self.waitForStdin(folder) { $0.count == 3 }, "\(Self.kinds(folder))")
            #expect(Self.kinds(folder) == ["initialize", "get_settings", "apply_flag_settings"])
            #expect(Self.fastModeValues(folder) == [true])
        }
        try await Self.open(replaying: "claude-p6-no-flags-project-fast-mode", fastMode: false) { _, log, folder in
            #expect(await log.wait { !Self.efforts($0).isEmpty }, "\(log.events.map(EventLog.summary))")
            try await Task.sleep(for: .milliseconds(200))
            #expect(Self.kinds(folder) == ["initialize", "get_settings"])
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func chosenFastIsSentOnceAtOpen() async throws {
        try await Self.open(replaying: "claude-p6-no-flags-project-fast-mode", fastMode: true) { _, log, folder in
            #expect(await log.wait { !Self.efforts($0).isEmpty }, "\(log.events.map(EventLog.summary))")
            try await Task.sleep(for: .milliseconds(200))
            #expect(Self.kinds(folder) == ["initialize", "apply_flag_settings", "get_settings"])
            #expect(Self.fastModeValues(folder) == [true])
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func fastTurnedOffRightAfterOpenStaysOff() async throws {
        try await Self.open(replaying: "claude-p6-no-flags-project-fast-mode") { session, log, folder in
            try await session.perform(.setFastMode(false))
            #expect(await log.wait { !Self.efforts($0).isEmpty }, "\(log.events.map(EventLog.summary))")
            try await Task.sleep(for: .milliseconds(200))
            #expect(Self.fastModeValues(folder).last == false, "\(Self.kinds(folder))")
        }
    }

    // MARK: - The first message waits for the settings

    @Test(.timeLimit(.minutes(1)))
    func firstMessageWaitsForTheFastOptIn() async throws {
        try await Self.open(replaying: "claude-p6-no-flags-project-fast-mode") { session, _, folder in
            try await session.send(UserInput(text: "hi"))
            #expect(await Self.waitForStdin(folder) { $0.count == 4 }, "\(Self.kinds(folder))")
            #expect(Self.kinds(folder) == ["initialize", "get_settings", "apply_flag_settings", "user"])
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func heldMessageGoesOutWhenSettingsNeverAnswer() async throws {
        try await Self.open(replaying: nil, environment: ["FAKE_SILENT": "get_settings"]) { session, _, folder in
            let sent = ContinuousClock.now
            try await session.send(UserInput(text: "hi"))
            #expect(ContinuousClock.now - sent < .milliseconds(500), "send waited for the hold")
            #expect(await Self.waitForStdin(folder) { $0.contains("get_settings") })
            #expect(!Self.kinds(folder).contains("user"))
            #expect(await Self.waitForStdin(folder) { $0.contains("user") })
            #expect(ContinuousClock.now - sent >= .milliseconds(1500))
            #expect(Self.kinds(folder) == ["initialize", "get_settings", "user"])
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func controlAfterAHeldMessageStaysAfterIt() async throws {
        try await Self.open(replaying: nil, environment: ["FAKE_SILENT": "get_settings"]) { session, _, folder in
            try await session.send(UserInput(text: "hi"))
            try await session.perform(.setPermissionMode("plan"))
            #expect(Self.kinds(folder) == ["initialize", "get_settings", "user", "set_permission_mode"])
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func heldMessageGoesOutWhenInitializeFails() async throws {
        try await Self.open(replaying: nil, environment: ["FAKE_CONTROL": "error"]) { session, _, folder in
            let sent = ContinuousClock.now
            try await session.send(UserInput(text: "hi"))
            #expect(await Self.waitForStdin(folder) { $0.contains("user") })
            #expect(ContinuousClock.now - sent < .milliseconds(1500), "the cap released it, not the failure")
            #expect(Self.kinds(folder) == ["initialize", "user"])
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func chosenFastHoldsNothing() async throws {
        try await Self.open(replaying: nil, fastMode: false, environment: ["FAKE_SILENT": "get_settings"]) {
            session, _, folder in
            let sent = ContinuousClock.now
            try await session.send(UserInput(text: "hi"))
            #expect(await Self.waitForStdin(folder) { $0.contains("user") })
            #expect(ContinuousClock.now - sent < .milliseconds(1500), "the message was held")
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func settingsWithoutFastSendNoOptIn() async throws {
        try await Self.open(replaying: "claude-p6-no-flags-user-settings") { _, log, folder in
            #expect(await log.wait { !Self.efforts($0).isEmpty }, "\(log.events.map(EventLog.summary))")
            try await Task.sleep(for: .milliseconds(200))
            #expect(Self.fastModeValues(folder).isEmpty)
        }
    }

    // MARK: - The first message waits for the servers

    private static func servers(_ statuses: String...) -> String {
        let list = statuses.map { #"{"name":"s","status":"\#($0)","config":{"env":{"TOKEN":"server-secret"}}}"# }
        return #"{"mcpServers":[\#(list.joined(separator: ","))]}"#
    }

    private static func serverRequests(_ folder: URL) -> Int {
        let log = try? String(contentsOf: folder.appendingPathComponent("stdin.log"), encoding: .utf8)
        return (log ?? "").components(separatedBy: "mcp_status").count - 1
    }

    @Test(.timeLimit(.minutes(1)))
    func firstMessageWaitsForConnectingServers() async throws {
        let replies = [Self.servers("pending", "connected"), Self.servers("pending", "failed"),
                       Self.servers("connected", "failed", "needs-auth")].joined(separator: "\n")
        try await Self.open(replaying: nil, replies: ["mcp_status": replies]) { session, _, folder in
            #expect(await Self.waitForStdin(folder) { $0.contains("get_settings") })
            #expect(Self.serverRequests(folder) == 0, "asked before any message")
            try await session.send(UserInput(text: "hi"))
            #expect(await Self.waitForStdin(folder) { $0.contains("user") })
            #expect(Self.serverRequests(folder) == 3)
            try await session.send(UserInput(text: "again"))
            #expect(await Self.waitForStdin(folder) { $0.filter { $0 == "user" }.count == 2 })
            #expect(Self.serverRequests(folder) == 3, "only the first message waits")
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aServerThatNeverConnectsHoldsTheMessageForThreeSeconds() async throws {
        try await Self.open(replaying: nil, environment: ["FAKE_SILENT": "mcp_status"]) { session, _, folder in
            let sent = ContinuousClock.now
            try await session.send(UserInput(text: "hi"))
            #expect(await Self.waitForStdin(folder) { $0.contains("user") })
            let waited = ContinuousClock.now - sent
            #expect(waited >= .milliseconds(2500) && waited < .seconds(6), "\(waited)")
        }
    }

    @Test func onlyTheServersStatusIsRead() throws {
        let line = #"{"type":"control_response","response":{"subtype":"success","request_id":"shuttle-servers-1","response":"#
            + Self.servers("pending") + "}}"
        guard case .controlResponse(_, .success(let payload))? = ClaudeWireEvent.decode(Data(line.utf8)) else {
            Issue.record("not a reply")
            return
        }
        #expect(ClaudeServers.areConnecting(payload))
        #expect(!String(describing: payload).contains("server-secret"))
    }

    // MARK: - The values in effect, without a session

    /// `defaultsInEffect` on the fake CLI, which runs in the real home folder, so every path it gets is absolute.
    private static func defaultsInEffect(model: String? = nil, replies: [String: String],
                                         environment: [String: String] = [:],
                                         _ body: (SessionDefaults?, [String]) throws -> Void) async throws {
        try await withTempFolder { root in
            for (subtype, line) in replies {
                try (line + "\n").write(to: root.appendingPathComponent(subtype), atomically: true, encoding: .utf8)
            }
            let log = root.appendingPathComponent("stdin.log")
            let engine = ClaudeEngine(locator: CLILocator(shell: NoLoginShell()),
                                      executableOverride: try controlScript(),
                                      extraEnvironment: ["FAKE_CONTROL": "ok", "FAKE_STDIN_LOG": log.path,
                                                         "FAKE_REPLIES": root.path].merging(environment) { $1 },
                                      projectsRoot: root.appendingPathComponent("projects", isDirectory: true),
                                      tasksRoot: root.appendingPathComponent("tasks", isDirectory: true))
            let defaults = await engine.defaultsInEffect(model: model)
            let written = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
            try body(defaults, jsonObjects(written.split(separator: "\n").map { Data($0.utf8) }).map {
                subtype($0) ?? "?"
            })
        }
    }

    private static let initializeReply = #"{"models":[{"value":"opus","resolvedModel":"claude-opus-5-6","displayName":"Opus 5.6"}],"commands":[],"current_permission_mode":"default"}"#

    private static func settingsReply(effective: String = "{}") -> String {
        #"{"applied":{"model":"claude-opus-5-6","effort":"medium"},"effective":\#(effective)}"#
    }

    @Test(.timeLimit(.minutes(1)))
    func defaultsComeFromInitializeAndSettings() async throws {
        for effective in ["{}", #"{"fastMode":false}"#] {
            try await Self.defaultsInEffect(replies: ["initialize": Self.initializeReply,
                                                      "get_settings": Self.settingsReply(effective: effective)]) {
                defaults, _ in
                #expect(defaults == SessionDefaults(model: "claude-opus-5-6", effort: "medium",
                                                    permissionMode: "default", fastMode: false))
            }
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aDefaultsSessionChangesNothing() async throws {
        let replies = ["initialize": Self.initializeReply,
                       "get_settings": Self.settingsReply(effective: #"{"fastMode":true}"#)]
        try await Self.defaultsInEffect(replies: replies) { defaults, written in
            #expect(defaults?.fastMode == true)
            #expect(written == ["initialize", "get_settings"])
        }
    }

    @Test(.timeLimit(.minutes(1)), arguments: [["FAKE_CONTROL": "error"], ["FAKE_CONTROL": "exit"]])
    func aFailedReadingGivesNothing(environment: [String: String]) async throws {
        try await Self.defaultsInEffect(replies: [:], environment: environment) { defaults, _ in
            #expect(defaults == nil)
        }
    }

    // MARK: - A folder's mode

    @Test(.timeLimit(.minutes(1)), arguments: [(["FAKE_CONTROL": "ok"], "default"), (["FAKE_CONTROL": "error"], nil),
                                               (["FAKE_CONTROL": "exit"], "default")] as [([String: String], String?)])
    func aFoldersModeComesFromInitializeAlone(environment: [String: String], mode: String?) async throws {
        try await withTempFolder { root in
            try (Self.initializeReply + "\n").write(to: root.appendingPathComponent("initialize"), atomically: true,
                                                    encoding: .utf8)
            let log = root.appendingPathComponent("stdin.log")
            let engine = ClaudeEngine(locator: CLILocator(shell: NoLoginShell()),
                                      executableOverride: try Self.controlScript(),
                                      extraEnvironment: ["FAKE_STDIN_LOG": log.path, "FAKE_REPLIES": root.path]
                                          .merging(environment) { $1 },
                                      projectsRoot: root.appendingPathComponent("projects", isDirectory: true),
                                      tasksRoot: root.appendingPathComponent("tasks", isDirectory: true))
            #expect(await engine.modeInEffect(of: "s", in: root, runFolder: root) == mode)
            let written = try String(contentsOf: log, encoding: .utf8).split(separator: "\n").map { Data($0.utf8) }
            #expect(Self.jsonObjects(written).map { Self.subtype($0) } == ["initialize"])
        }
    }

    /// Plan can come back with the session (Claude 2.1.358), so the CLI is asked about that session and not the folder.
    @Test(.timeLimit(.minutes(1)))
    func aSessionLastUsedInPlanIsAskedAbout() async throws {
        try await withTempFolder { root in
            let folder = root.standardizedFileURL
            let replies = [Self.initializeReply, Self.initializeReply.replacingOccurrences(of: "default", with: "plan")]
            try (replies.joined(separator: "\n") + "\n").write(to: root.appendingPathComponent("initialize"),
                                                               atomically: true, encoding: .utf8)
            let projects = root.appendingPathComponent("projects", isDirectory: true)
            let directory = ClaudeProjectDirectory.projectDirectory(for: folder, root: projects)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var ids: [String: String] = [:]
            for mode in ["acceptEdits", "bypassPermissions", "plan"] {
                let id = UUID().uuidString.lowercased()
                try Self.saved(mode, in: folder.path).write(to: directory.appendingPathComponent(id + ".jsonl"))
                ids[mode] = id
            }
            let engine = ClaudeEngine(locator: CLILocator(shell: NoLoginShell()),
                                      executableOverride: try Self.controlScript(),
                                      extraEnvironment: ["FAKE_CONTROL": "ok", "FAKE_REPLIES": root.path],
                                      projectsRoot: projects,
                                      tasksRoot: root.appendingPathComponent("tasks", isDirectory: true))
            for (last, shown) in [("acceptEdits", "default"), ("bypassPermissions", "default"), ("plan", "plan"),
                                  ("acceptEdits", "default")] {
                let id = try #require(ids[last])
                #expect(await engine.modeInEffect(of: id, in: folder, runFolder: folder) == shown, "last used in \(last)")
            }
        }
    }

    private static func saved(_ last: String, in folder: String = "/tmp") -> Data {
        Data("""
            {"type":"user","cwd":"\(folder)","permissionMode":"auto","message":{"role":"user","content":"one"}}
            {"type":"user","permissionMode":"\(last)","message":{"role":"user","content":"two"}}
            {"type":"user","message":{"role":"user","content":"{\\"permissionMode\\":\\"auto\\"}"}}
            {"type":"user","isSidechain":true,"permissionMode":"auto","message":{"role":"user","content":"three"}}
            {"type":"mode","mode":"normal"}

            """.utf8)
    }

    @Test func theLastModeIsTheUsersLastMessages() {
        #expect(ClaudeLastMode.read(from: Self.saved("plan")) == "plan")
        #expect(ClaudeLastMode.read(from: Data()) == nil)
        #expect(ClaudeLastMode.read(from: Data(#"{"type":"user","message":{"content":"hi"}}"#.utf8)) == nil)
    }

    @Test(arguments: [("plan", "plan"), ("default", "manual"), ("dontAsk", "dontAsk"), ("acceptEdits", nil),
                      ("auto", nil), ("bypassPermissions", nil)] as [(String, String?)])
    func aResumeKeepsTheStrictModeItShowed(shown: String, flag: String?) throws {
        var request = SessionRequest(folder: URL(fileURLWithPath: "/tmp"), resumeSessionID: "s",
                                     shownPermissionMode: shown)
        func sent() -> String? {
            let arguments = ClaudeArguments.build(request, newSessionID: nil, extra: [])
            return arguments.firstIndex(of: "--permission-mode").map { arguments[$0 + 1] }
        }
        #expect(sent() == flag)
        request.permissionMode = "auto"
        #expect(sent() == "auto")
    }

    @Test func aFoldersModeIsAskedWithoutHooksOrServers() {
        let request = SessionRequest(folder: URL(fileURLWithPath: "/tmp"))
        let session = ClaudeArguments.build(request, newSessionID: "n", extra: [])
        let mode = ClaudeArguments.build(request, purpose: .mode, newSessionID: "n", extra: [])
        let ofASessionOnly = ["--replay-user-messages", "--allowedTools", "mcp__shuttle"]
        #expect(mode == session.filter { !ofASessionOnly.contains($0) }
            + ["--strict-mcp-config", "--settings", #"{"disableAllHooks":true}"#, "--no-session-persistence"])
    }

    private final class Clock: Sendable {
        private let time = Mutex(Date(timeIntervalSince1970: 0))
        func now() -> Date { time.withLock { $0 } }
        func pass(_ seconds: TimeInterval) { time.withLock { $0 += seconds } }
    }

    @Test func aFoldersModeIsAskedOnceForAWhile() async {
        let clock = Clock()
        let asked = Mutex<[String]>([])
        let modes = ClaudeFolderModes(lifetime: 60, now: clock.now)
        @Sendable func mode(_ path: String, _ answer: String?) async -> String? {
            await modes.mode(in: URL(fileURLWithPath: path, isDirectory: true)) {
                asked.withLock { $0.append(path) }
                try? await Task.sleep(for: .milliseconds(10))
                return answer
            }
        }
        async let first = mode("/a", "auto")
        async let second = mode("/a", "auto")
        #expect(await [first, second] == ["auto", "auto"])
        #expect(asked.withLock { $0 } == ["/a"])
        #expect(await mode("/b", "plan") == "plan")
        #expect(await mode("/a", "plan") == "auto")

        clock.pass(61)
        #expect(await mode("/a", "plan") == "plan")
        await modes.forget()
        #expect(await mode("/a", nil) == nil)
        #expect(await mode("/a", "default") == "default")
        #expect(asked.withLock { $0 } == ["/a", "/b", "/a", "/a", "/a"])
    }

    private static func session(_ purpose: ClaudeLiveSession.Purpose, _ environment: [String: String],
                                in folder: URL) throws -> ClaudeLiveSession {
        let host = ProcessInfo.processInfo.environment.merging(environment) { $1 }
        return try ClaudeLiveSession(executable: controlScript(), arguments: [], environment: host, folder: folder,
                                     initializes: true, purpose: purpose)
    }

    @Test(.timeLimit(.minutes(1)))
    func aSettingsErrorOrSilenceGivesNoDefaults() async throws {
        try await withTempFolder { folder in
            let silent = try Self.session(.defaults, ["FAKE_CONTROL": "ok", "FAKE_SILENT": "get_settings"], in: folder)
            #expect(await silent.reportedDefaults(within: .milliseconds(300)) == nil)
            await silent.close()
            #expect(await silent.hasExited)

            // `initialize` still succeeds, so only the settings request is refused.
            let refused = try Self.session(.defaults, ["FAKE_CONTROL": "refuse-settings"], in: folder)
            let asked = ContinuousClock.now
            #expect(await refused.reportedDefaults(within: .seconds(20)) == nil)
            #expect(ContinuousClock.now - asked < .seconds(10), "the refusal did not end the wait")
            await refused.close()
        }
    }

    @Test(.timeLimit(.minutes(1)), arguments: [ClaudeLiveSession.Purpose.catalog, .defaults])
    func cancellingEndsTheWait(purpose: ClaudeLiveSession.Purpose) async throws {
        try await withTempFolder { folder in
            let session = try Self.session(purpose, ["FAKE_CONTROL": "silent"], in: folder)
            let waiting = Task {
                switch purpose {
                case .defaults: await session.reportedDefaults(within: .seconds(40)) == nil
                default: await session.reportedCatalog(within: .seconds(40)) == nil
                }
            }
            try await Task.sleep(for: .milliseconds(100))
            let cancelled = ContinuousClock.now
            waiting.cancel()
            #expect(await waiting.value)
            #expect(ContinuousClock.now - cancelled < .seconds(5))
            await session.close()
            #expect(await session.hasExited)
        }
    }

    // MARK: - What is kept of the reply

    private static let leakyReply = #"{"applied":{"model":"claude-haiku-5-5","effort":"low","advisor":"leak-advisor"},"effective":{"fastMode":true,"hooks":{"Stop":[{"command":"leak-hook"}]},"env":{"LEAK_TOKEN":"leak-secret"},"permissions":{"allow":["Bash(leak-rule)"]}},"sources":[{"source":"user","path":"/leak/settings.json"}]}"#

    private static let leakWords = ["hooks", "env", "leak", "sources", "permissions", "advisor"]

    @Test func getSettingsIsNeverLogged() async throws {
        let line = Data(#"{"type":"control_response","response":{"subtype":"success","request_id":"\#(ClaudeSettings.requestIDPrefix)1","response":\#(Self.leakyReply)}}"#.utf8)
        guard case let .controlResponse(_, .success(payload)) = try #require(ClaudeWireEvent.decode(line)) else {
            Issue.record("not a successful control response")
            return
        }
        let kept = String(describing: payload)
        for word in Self.leakWords { #expect(!kept.contains(word), "\(word) kept: \(kept)") }
        #expect(ClaudeSettings.applied(from: payload) == ClaudeSettings.Applied(model: "claude-haiku-5-5",
                                                                                 effort: "low", fastMode: true))

        try await Self.open(replaying: nil, replies: ["get_settings": Self.leakyReply]) { _, log, folder in
            #expect(await log.wait { !Self.efforts($0).isEmpty }, "\(log.events.map(EventLog.summary))")
            #expect(await Self.waitForStdin(folder) { $0.count == 3 })
            let text = log.events.map { String(describing: $0) }.joined(separator: "\n")
            for word in ["leak", "LEAK", "hooks"] { #expect(!text.contains(word), "\(word) in \(text)") }
        }
    }

    @Test func failedSettingsReplyChangesNothing() {
        #expect(ClaudeSettings.applied(from: nil) == ClaudeSettings.Applied(model: nil, effort: nil, fastMode: nil))
        #expect(ClaudeSettings.applied(from: ["applied": ["model": 3]])
            == ClaudeSettings.Applied(model: nil, effort: nil, fastMode: nil))
    }
}
