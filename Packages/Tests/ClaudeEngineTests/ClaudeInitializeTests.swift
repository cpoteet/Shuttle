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

        #expect(catalog.commands.filter(\.isAvailable).count == 55)
        #expect(catalog.commands.filter { !$0.isAvailable }.map(\.name)
            == ["help", "status", "permissions", "memory", "add-dir"])
        #expect(catalog.commands.filter { $0.name == "mcp" } == [SlashCommand(
            name: "mcp", summary: "See the tool servers and turn them on or off", argumentHint: nil, aliases: [],
            isAvailable: true, action: .openToolServers, group: .command)], "Claude Code lists its own, with arguments")
        let compact = try #require(catalog.commands.first { $0.name == "compact" })
        #expect(compact == SlashCommand(name: "compact", summary: "Free up context by summarizing the conversation so far",
                                        argumentHint: "<optional custom summarization instructions>", aliases: [],
                                        isAvailable: true, group: .command))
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
                                        isAvailable: true, group: .skill)])
    }

    @Test func commandsShuttleHandlesCarryTheirAction() throws {
        let catalog = try #require(ClaudeInitialize.catalog(
            from: try Self.initializePayload("claude-initialize-before-first-message")))
        let actions = Dictionary(uniqueKeysWithValues: catalog.commands.compactMap { command in
            command.action.map { (command.name, $0) }
        })
        #expect(actions == ["model": .chooseModel, "fast": .toggleFast, "clear": .newSession,
                            "help": .openCommandList, "permissions": .openPermissionModes, "add-dir": .addFolder,
                            "mcp": .openToolServers, "btw": .openSideChat])
        #expect(catalog.commands.first { $0.name == "clear" }?.aliases == ["reset", "new"])

        let bundled = ClaudeBundledCatalog.catalog.commands
        let bundledActions = Dictionary(uniqueKeysWithValues: bundled.compactMap { command in
            command.action.map { (command.name, $0) }
        })
        #expect(bundledActions == actions.filter { action in bundled.contains { $0.name == action.key } })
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

    @Test func initializeReplyGivesFastModeStateAndMode() throws {
        var mapper = ClaudeEventMapper()
        let events = mapper.initialized(try Self.initializePayload("claude-initialize-before-first-message"))
        #expect(events.count == 4)
        #expect(events.contains(.scheduledRuns([])))
        #expect(events.contains { if case .catalog = $0 { true } else { false } })
        #expect(events.contains(.fastModeChanged(isOn: false, unavailableReason: nil)))
        #expect(events.contains(.permissionModeChanged("default")))
    }

    @Test func overflowSplitsCurrentAndMore() throws {
        let catalog = try #require(ClaudeInitialize.catalog(
            from: try Self.initializePayload("claude-initialize-before-first-message")))
        #expect(catalog.current.map(\.id) == ["opus", "fable", "sonnet", "haiku"])
        #expect(catalog.more.count == 8)
        #expect((catalog.current + catalog.more).allSatisfy { $0.defaultEffort == nil })

        let reported: JSONValue = ["models": [
            ["value": "default", "resolvedModel": "claude-new-6"],
            ["value": "sonnet", "resolvedModel": "claude-sonnet-5-5", "overflow": true],
            ["value": "claude-new-6", "resolvedModel": "claude-new-6"],
            ["value": "claude-old-1", "resolvedModel": "claude-old-1", "overflow": false],
        ]]
        let split = try #require(ClaudeInitialize.catalog(from: reported))
        #expect(split.current.map(\.id) == ["claude-new-6", "claude-old-1"])
        #expect(split.more.map(\.id) == ["sonnet"])
        #expect(split.current.filter(\.isRecommended).map(\.id) == ["claude-new-6"])
    }

    @Test func commandGroupsFromBuiltinAndPluginNames() throws {
        let reported: JSONValue = [
            "models": [["value": "opus", "resolvedModel": "claude-opus-5-5"]],
            "commands": [["name": "compact", "builtin": true], ["name": "frontend-design:frontend-design"],
                         ["name": "impeccable"], ["name": "odd", "builtin": false]],
        ]
        let catalog = try #require(ClaudeInitialize.catalog(from: reported))
        #expect(catalog.commands.map(\.name)
            == ["compact", "frontend-design:frontend-design", "impeccable", "odd", "help", "status", "permissions",
                "memory", "mcp", "add-dir", "btw"])
        #expect(catalog.commands.map(\.group)
            == [.command, .plugin, .skill, .skill] + Array(repeating: .command, count: 7))

        let merged = ClaudeInitialize.commands(named: ["compact", "plugin:impeccable", "fresh", "other:thing"],
                                               over: Array(catalog.commands.prefix(3)))
        #expect(merged.map(\.name) == ["compact", "plugin:impeccable", "fresh", "other:thing"])
        #expect(merged.map(\.group) == [.command, .plugin, nil, .plugin])
    }

    @Test func syncedSkillKeepsItsGroup() throws {
        let fixture = "claude-p7-command-kinds"
        var mapper = ClaudeEventMapper()
        let reported: JSONValue = ["models": [["value": "opus"]],
                                   "commands": try #require(try Self.initializePayload(fixture)["commands"])]
        let before = try #require(mapper.initialized(reported).compactMap {
            if case let .catalog(catalog) = $0 { catalog } else { nil }
        }.first)
        #expect(before.commands.first { $0.name == "example-synced-skill" }?.group == .skill)
        #expect(before.commands.first { $0.name == "example-synced:example-skill" }?.group == .skill)
        #expect(before.commands.first { $0.name == "example-plugin:example-skill" }?.group == .plugin)

        // The scrubbed init line lost this skill's name, which the CLI sends qualified.
        var line = try FixtureLine.object(type: "system", subtype: "init", fixture: fixture)
        let names = try #require(line["slash_commands"] as? [String])
        line["slash_commands"] = names + ["example-synced:example-synced-skill"]
        let after = try #require(mapper.map(line: try FixtureLine.data(line)).compactMap {
            if case let .catalog(catalog) = $0 { catalog } else { nil }
        }.first)
        #expect(after.commands.first { $0.name == "example-synced:example-synced-skill" }?.group == .skill)
        #expect(after.commands.first { $0.name == "example-synced:example-skill" }?.group == .skill)
        #expect(after.commands.first { $0.name == "example-plugin:example-skill" }?.group == .plugin)
        #expect(mapper.map(line: try FixtureLine.data(line)).isEmpty)
    }

    @Test func aQualifiedNameGoesToItsOwnEntryFirst() {
        let commands = [("review", CommandGroup.skill), ("tools:review", .plugin)].map {
            SlashCommand(name: $0.0, summary: $0.0, argumentHint: nil, aliases: [], isAvailable: true, group: $0.1)
        }
        let merged = ClaudeInitialize.commands(named: ["tools:review", "cloud:review"], over: commands,
                                               synced: ["review"])
        #expect(merged.map(\.name) == ["cloud:review", "tools:review"])
        #expect(merged.map(\.summary) == ["review", "tools:review"])
        #expect(merged.map(\.group) == [.skill, .plugin])
    }

    @Test func commandsChangedLineReplacesTheCommands() throws {
        var mapper = ClaudeEventMapper()
        _ = mapper.initialized(try Self.initializePayload("claude-initialize-before-first-message"))
        let line = try #require(FixtureLine.lines("claude-p6-commands-changed").first)
        let catalog = try #require(mapper.map(line: line).compactMap {
            if case let .catalog(catalog) = $0 { catalog } else { nil }
        }.first)
        #expect(catalog.current.map(\.id) == ["opus", "fable", "sonnet", "haiku"])
        #expect(catalog.more.count == 8)
        #expect(catalog.commands.map(\.name)
            == ["compact", "clear", "model", "impeccable", "frontend-design:frontend-design", "p6t3-probe", "help",
                "status", "permissions", "memory", "mcp", "add-dir", "btw"])
        #expect(catalog.commands.prefix(6).map(\.group) == [.command, .command, .command, .skill, .plugin, .skill])
        #expect(catalog.commands.first { $0.name == "clear" }?.action == .newSession)
        #expect(catalog.commands.first { $0.name == "frontend-design:frontend-design" }?.aliases == ["frontend-design"])
        #expect(mapper.map(line: line).isEmpty)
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

    @Test func bundledCatalogHoldsNoModelsAndOnlyTheCommandsShuttleNeedsFirst() {
        let catalog = ClaudeBundledCatalog.catalog
        #expect(catalog.current.isEmpty)
        #expect(catalog.more.isEmpty)
        #expect(catalog.commands.filter { !$0.isAvailable }.map(\.name)
            == ["help", "status", "permissions", "memory", "add-dir"])
        #expect(catalog.commands.filter(\.isAvailable).map(\.name) == ["mcp", "model", "fast", "clear", "btw"])
        #expect(catalog.commands.filter(\.isAvailable).allSatisfy { $0.action != nil })
        #expect(catalog.commands.first { $0.name == "clear" }?.aliases == ["reset", "new"])
        #expect(catalog.commands.allSatisfy { $0.group == .command })
        #expect(catalog.commands.compactMap(\.action)
            == [.openCommandList, .openPermissionModes, .openToolServers, .addFolder, .chooseModel, .toggleFast, .newSession,
                .openSideChat])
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
        // These follow a successful initialize reply on their own clock; covered elsewhere.
        return text.split(separator: "\n").compactMap {
            try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? NSDictionary
        }.filter { !["get_usage", "get_settings", "get_context_usage", "mcp_status"].contains(subtype($0)) }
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

    // MARK: - Without a session

    private static func catalogEngine(_ control: String, root: URL) throws -> ClaudeEngine {
        ClaudeEngine(locator: CLILocator(shell: NoLoginShell()), executableOverride: try controlScript(),
                     extraEnvironment: ["FAKE_CONTROL": control, "FAKE_STDIN_LOG": "stdin.log"],
                     projectsRoot: root.appendingPathComponent("projects", isDirectory: true),
                     tasksRoot: root.appendingPathComponent("tasks", isDirectory: true))
    }

    private static func allStdinSubtypes(_ folder: URL) -> [String] {
        let text = (try? String(contentsOf: folder.appendingPathComponent("stdin.log"), encoding: .utf8)) ?? ""
        return text.split(separator: "\n").compactMap {
            (try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? NSDictionary).flatMap(subtype) ?? "?"
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func catalogInFolderAsksOnlyInitialize() async throws {
        try await withTempFolder { root in
            let catalog = try await Self.catalogEngine("ok", root: root).catalog(in: root)
            #expect(catalog.current.map(\.id) == ["opus"])
            #expect(catalog.more.map(\.id) == ["claude-opus-4-8"])
            #expect(catalog.commands.first?.name == "compact")
            try await Task.sleep(for: .milliseconds(200))
            #expect(Self.allStdinSubtypes(root) == ["initialize"])
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func catalogInFolderThrowsWhenInitializeFails() async throws {
        try await withTempFolder { root in
            await #expect(throws: (any Error).self) {
                _ = try await Self.catalogEngine("error", root: root).catalog(in: root)
            }
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func catalogInFolderThrowsWhenTheCLIExits() async throws {
        try await withTempFolder { root in
            let engine = ClaudeEngine(locator: CLILocator(shell: NoLoginShell()),
                                      executableOverride: URL(fileURLWithPath: "/usr/bin/true"),
                                      projectsRoot: root.appendingPathComponent("projects", isDirectory: true),
                                      tasksRoot: root.appendingPathComponent("tasks", isDirectory: true))
            await #expect(throws: (any Error).self) { _ = try await engine.catalog(in: root) }
        }
    }
}
