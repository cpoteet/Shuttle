import Foundation
import ShuttleCore
import Testing
@testable import ClaudeEngine

@Suite struct ClaudeInitializeTests {
    private static func initializePayload(_ fixture: String) throws -> JSONValue {
        let line = try FixtureLine.object(type: "control_response", fixture: fixture) {
            ($0["response"] as? [String: Any])?["request_id"] as? String == "i1"
        }
        guard case let .controlResponse(_, .success(payload)) = try #require(ClaudeWireEvent.decode(
            try FixtureLine.data(line))) else {
            Issue.record("not a successful control response")
            return [:]
        }
        return try #require(payload)
    }

    @Test func initializeReplyBecomesCatalog() throws {
        let payload = try Self.initializePayload("claude-initialize-before-first-message")
        let catalog = try #require(ClaudeInitialize.catalog(from: payload))
        #expect(catalog.current.map(\.id) == ["opus", "fable", "sonnet", "haiku"])
        #expect(catalog.more.map(\.id) == ["claude-fable-5-1", "claude-haiku-4-5-20251001", "claude-sonnet-5",
                                           "claude-opus-5", "claude-fable-5", "claude-opus-4-8", "claude-opus-4-7",
                                           "claude-opus-4-6"])
        #expect(catalog.current.filter(\.isRecommended).map(\.id) == ["opus"])
        #expect(catalog.more.allSatisfy { !$0.isRecommended })
        let opus = try #require(catalog.current.first)
        #expect(opus == ModelOption(id: "opus", displayName: "Opus 5.5", summary: "For complex work and everyday tasks",
                                    resolvedID: "claude-opus-5-5", effortLevels: ["low", "medium", "high", "xhigh", "max"],
                                    supportsFast: true, isRecommended: true))
        #expect(catalog.current.map(\.supportsFast) == [true, true, false, false])
        #expect(catalog.more.filter(\.supportsFast).map(\.id) == ["claude-opus-5", "claude-opus-4-8"])
        let haiku45 = try #require(catalog.more.first { $0.id == "claude-haiku-4-5-20251001" })
        #expect(haiku45.effortLevels.isEmpty)
        #expect(catalog.model(matching: "claude-opus-5-5")?.id == "opus")

        #expect(catalog.commands.filter(\.isAvailable).count == 54)
        #expect(catalog.commands.filter { !$0.isAvailable }.map(\.name)
            == ["help", "status", "permissions", "memory", "add-dir"])
        let compact = try #require(catalog.commands.first { $0.name == "compact" })
        #expect(compact == SlashCommand(name: "compact", summary: "Free up context by summarizing the conversation so far",
                                        argumentHint: "<optional custom summarization instructions>", aliases: [],
                                        isAvailable: true))
        let usage = try #require(catalog.commands.first { $0.name == "usage" })
        #expect(usage.argumentHint == nil)
        #expect(usage.aliases == ["cost", "stats"])
    }

    @Test func unavailableCommandsSurviveTheReply() throws {
        var mapper = ClaudeEventMapper()
        let events = mapper.initialized(try Self.initializePayload("claude-initialize-before-first-message"))
        let catalog = try #require(events.compactMap { if case let .catalog(c) = $0 { c } else { nil } }.first)
        let help = try #require(catalog.commands.first { $0.name == "help" })
        #expect(!help.isAvailable)
        let reported: JSONValue = [
            "models": [["value": "opus", "resolvedModel": "claude-opus-5-5"]],
            "commands": [["name": "status", "description": "Now available"]],
        ]
        let status = ClaudeInitialize.catalog(from: reported)?.commands.filter { $0.name == "status" }
        #expect(status == [SlashCommand(name: "status", summary: "Now available", argumentHint: nil, aliases: [],
                                        isAvailable: true)])
    }

    @Test func commandsShuttleHandlesCarryTheirAction() throws {
        let catalog = try #require(ClaudeInitialize.catalog(
            from: try Self.initializePayload("claude-initialize-before-first-message")))
        let actions = Dictionary(uniqueKeysWithValues: catalog.commands.compactMap { command in
            command.action.map { (command.name, $0) }
        })
        #expect(actions == ["model": .chooseModel, "fast": .toggleFast, "clear": .newSession,
                            "help": .openCommandList, "permissions": .openPermissionModes, "add-dir": .addFolder])
        #expect(catalog.commands.first { $0.name == "clear" }?.aliases == ["reset", "new"])

        let bundled = ClaudeBundledCatalog.catalog.commands
        let bundledActions = Dictionary(uniqueKeysWithValues: bundled.compactMap { command in
            command.action.map { (command.name, $0) }
        })
        #expect(bundledActions == actions)
        #expect(bundled.first { $0.name == "add-dir" }?.isAvailable == false)

        let merged = ClaudeInitialize.commands(named: ["clear", "plugin:model", "fast", "compact"],
                                               over: [SlashCommand(name: "compact", summary: "", argumentHint: nil,
                                                                   aliases: [], isAvailable: true),
                                                      SlashCommand(name: "model", summary: "Pick", argumentHint: nil,
                                                                   aliases: [], isAvailable: true,
                                                                   action: .chooseModel)])
        #expect(merged.map(\.name) == ["compact", "plugin:model", "clear", "fast"])
        #expect(merged.map(\.action) == [nil, nil, .newSession, .toggleFast])
    }

    @Test func initializeReplyGivesFastModeState() throws {
        var mapper = ClaudeEventMapper()
        let events = mapper.initialized(try Self.initializePayload("claude-initialize-before-first-message"))
        #expect(events.count == 2)
        #expect(events.contains { if case .catalog = $0 { true } else { false } })
        #expect(events.contains(.fastModeChanged(isOn: false, unavailableReason: nil)))
    }

    @Test func replyWithoutModelsGivesNoCatalog() {
        #expect(ClaudeInitialize.catalog(from: [:]) == nil)
        #expect(ClaudeInitialize.catalog(from: nil) == nil)
        var mapper = ClaudeEventMapper()
        #expect(mapper.initialized([:]).isEmpty)
    }

    @Test func fastModeReasons() {
        #expect(ClaudeInitialize.fastMode(state: "on", reason: nil) == (true, nil))
        #expect(ClaudeInitialize.fastMode(state: "off", reason: "extra_usage_disabled")
            == (false, "Fast mode needs extra usage turned on for this account."))
        #expect(ClaudeInitialize.fastMode(state: "off", reason: "sdk_opt_in_required") == (false, nil))
        #expect(ClaudeInitialize.fastMode(state: "on", reason: "something_new") == (false, nil))
    }

    @Test func bundledCatalogMatchesQ12() {
        let catalog = ClaudeBundledCatalog.catalog
        #expect(catalog.current.map(\.id) == ["opus", "fable", "sonnet", "haiku"])
        #expect(catalog.current.map(\.displayName) == ["Opus 5.5", "Fable 5.2", "Sonnet 5.5", "Haiku 5.5"])
        #expect(catalog.current.map(\.resolvedID) == ["claude-opus-5-5", "claude-fable-5-2", "claude-sonnet-5-5",
                                                      "claude-haiku-5-5"])
        #expect(catalog.current.map(\.summary) == ["For complex work and everyday tasks", "For your toughest challenges",
                                                   "Most efficient for simpler tasks", "Fastest for quick answers"])
        #expect(catalog.current.map(\.supportsFast) == [true, true, false, false])
        #expect(catalog.current.filter(\.isRecommended).map(\.id) == ["opus"])
        #expect(catalog.current.allSatisfy { $0.effortLevels == ["low", "medium", "high", "xhigh", "max"] })
        #expect(catalog.more.isEmpty)
        #expect(catalog.commands.filter(\.isAvailable).map(\.name)
            == ["compact", "context", "usage", "model", "fast", "clear", "config", "init", "review"])
        #expect(catalog.commands.filter { !$0.isAvailable }.map(\.name)
            == ["help", "status", "permissions", "memory", "add-dir"])
        let compact = catalog.commands.first { $0.name == "compact" }
        #expect(compact?.summary == "Summarize the conversation to free context")
        #expect(compact?.argumentHint == "[instructions]")
        #expect(catalog.commands.first { $0.name == "context" }?.summary == "Show what fills the context window")
        #expect(catalog.commands.first { $0.name == "usage" }?.summary == "Show plan usage")
        #expect(ClaudeEngine().descriptor.bundledCatalog == catalog)
    }

    // MARK: - At open

    private static func controlScript() throws -> URL {
        let url = try #require(Bundle.module.url(forResource: "fake-claude-control", withExtension: "sh",
                                                 subdirectory: "Fixtures"))
        try #require(FileManager.default.isExecutableFile(atPath: url.path))
        return url
    }

    private static func stdinObjects(_ folder: URL) -> [NSDictionary] {
        guard let text = try? String(contentsOf: folder.appendingPathComponent("stdin.log"), encoding: .utf8) else {
            return []
        }
        // get_usage follows a successful initialize reply on its own clock; PlanUsageTests covers it.
        return text.split(separator: "\n").compactMap {
            try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? NSDictionary
        }.filter { subtype($0) != "get_usage" }
    }

    private static func waitForStdin(_ folder: URL, until condition: ([NSDictionary]) -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < deadline {
            if condition(stdinObjects(folder)) { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition(stdinObjects(folder))
    }

    private static func subtype(_ object: NSDictionary) -> String? {
        (object["request"] as? NSDictionary)?["subtype"] as? String
    }

    private static func open(_ control: String, fastMode: Bool? = nil,
                             _ body: (any LiveSession, EventLog, URL) async throws -> Void) async throws {
        try await withTempFolder { folder in
            let engine = ClaudeEngine(locator: CLILocator(shell: NoLoginShell()),
                                      executableOverride: try controlScript(),
                                      extraEnvironment: ["FAKE_CONTROL": control, "FAKE_STDIN_LOG": "stdin.log"],
                                      projectsRoot: folder.appendingPathComponent("projects", isDirectory: true),
                                      tasksRoot: folder.appendingPathComponent("tasks", isDirectory: true))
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

    @Test(.timeLimit(.minutes(1)))
    func initializeIsTheFirstLineWritten() async throws {
        try await Self.open("ok") { session, log, folder in
            try await session.send(UserInput(text: "hi"))
            #expect(await log.wait { $0.contains { if case .catalog = $0 { true } else { false } } }, "\(log.events)")
            await session.close()
            let lines = Self.stdinObjects(folder)
            #expect(lines.count == 2)
            #expect(lines.first?["type"] as? String == "control_request")
            #expect(lines.first.flatMap(Self.subtype) == "initialize")
            #expect(lines.first?["request_id"] as? String == "shuttle-initialize")
            #expect(lines.last?["type"] as? String == "user")
            let catalog = log.events.compactMap { if case let .catalog(c) = $0 { c } else { nil } }.first
            #expect(catalog?.current.map(\.id) == ["opus"])
            #expect(catalog?.more.map(\.id) == ["claude-opus-4-8"])
            #expect(log.events.contains(.fastModeChanged(isOn: false, unavailableReason: nil)))
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func fastModeAtOpenIsSentRightAfterInitialize() async throws {
        try await Self.open("ok", fastMode: true) { _, log, folder in
            #expect(await Self.waitForStdin(folder) { $0.count == 2 })
            let lines = Self.stdinObjects(folder)
            #expect(lines.compactMap(Self.subtype) == ["initialize", "apply_flag_settings"])
            let settings = (lines.last?["request"] as? NSDictionary)?["settings"] as? NSDictionary
            #expect(settings == ["fastMode": true])
            try await Task.sleep(for: .milliseconds(200))
            #expect(!log.events.contains(.fastModeChanged(isOn: true, unavailableReason: nil)), "\(log.events)")
        }
    }

    private static func kinds(_ lines: [NSDictionary]) -> [String] {
        lines.map { subtype($0) ?? ($0["type"] as? String ?? "?") }
    }

    private static func fastModeValues(_ lines: [NSDictionary]) -> [Bool] {
        lines.compactMap { ((($0["request"] as? NSDictionary)?["settings"] as? NSDictionary)?["fastMode"] as? Bool) }
    }

    @Test(.timeLimit(.minutes(1)))
    func fastModeAtOpenGoesBeforeTheFirstMessage() async throws {
        try await Self.open("ok", fastMode: true) { session, _, folder in
            try await session.send(UserInput(text: "hi"))
            #expect(await Self.waitForStdin(folder) { $0.count == 3 })
            #expect(Self.kinds(Self.stdinObjects(folder)) == ["initialize", "apply_flag_settings", "user"])
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func fastModeTurnedOffRightAfterOpenStaysOff() async throws {
        try await Self.open("ok", fastMode: true) { session, _, folder in
            try await session.perform(.setFastMode(false))
            #expect(await Self.waitForStdin(folder) { $0.count == 3 })
            try await Task.sleep(for: .milliseconds(200))
            #expect(Self.fastModeValues(Self.stdinObjects(folder)) == [true, false])
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func failedInitializeEmitsNothingAndKeepsTheSession() async throws {
        try await Self.open("error", fastMode: true) { session, log, folder in
            try await session.send(UserInput(text: "hi"))
            try await Task.sleep(for: .milliseconds(300))
            #expect(Self.stdinObjects(folder).compactMap(Self.subtype) == ["initialize", "apply_flag_settings"])
            #expect(!log.events.contains { if case .catalog = $0 { true } else { false } })
            #expect(!log.events.contains { if case .fastModeChanged = $0 { true } else { false } })
            #expect(!log.isFinished)
            try await session.send(UserInput(text: "again"))
        }
    }
}
