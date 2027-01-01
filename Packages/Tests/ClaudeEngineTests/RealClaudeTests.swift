import Foundation
import ShuttleCore
import Synchronization
import Testing
@testable import ClaudeEngine

// No message is sent, so none of the plan is used; see docs/notes/implementation-notes.md#cli-checks
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["SHUTTLE_REAL_CLI"] == "1"))
struct RealClaudeTests {
    private static let skill = "shuttle-check"
    private static let command = "shuttle-check-command"

    private static var engine: ClaudeEngine { ClaudeEngine(executableOverride: LiveClaudeTests.executable, stateFile: everythingTrusted) }

    /// A scratch project with one skill and one command of its own.
    private static func withProject(_ body: (URL) async throws -> Void) async throws {
        try await withTempFolder { folder in
            let skillFolder = folder.appendingPathComponent(".claude/skills/\(skill)", isDirectory: true)
            let commands = folder.appendingPathComponent(".claude/commands", isDirectory: true)
            for made in [skillFolder, commands] {
                try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
            }
            try Data("---\nname: \(skill)\ndescription: Scratch skill.\n---\nSay ok.\n".utf8)
                .write(to: skillFolder.appendingPathComponent("SKILL.md"))
            try Data("---\ndescription: Scratch command.\n---\nSay ok.\n".utf8)
                .write(to: commands.appendingPathComponent("\(command).md"))
            try await body(folder)
        }
    }

    /// How many plugins the user's settings turn on, and how many of those ship a command or a skill; read only.
    private static func enabledPlugins() -> (all: Int, withCommands: Int) {
        let claude = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude", isDirectory: true)
        guard let data = try? Data(contentsOf: claude.appendingPathComponent("settings.json")),
              let value = try? JSONDecoder().decode(JSONValue.self, from: data) else { return (0, 0) }
        let enabled = (value["enabledPlugins"]?.objectValue ?? [:]).filter { $0.value.boolValue == true }.keys
        let cache = claude.appendingPathComponent("plugins/cache", isDirectory: true)
        let withCommands = enabled.filter { key in
            let parts = key.split(separator: "@", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { return false }
            let plugin = cache.appendingPathComponent(parts[1]).appendingPathComponent(parts[0])
            let versions = (try? FileManager.default.contentsOfDirectory(at: plugin, includingPropertiesForKeys: nil)) ?? []
            return versions.contains { version in
                ["commands", "skills"].contains {
                    FileManager.default.fileExists(atPath: version.appendingPathComponent($0).path)
                }
            }
        }
        return (enabled.count, withCommands.count)
    }

    /// The command that signs in is only asked for its help, so no browser opens.
    @Test(.timeLimit(.minutes(1)))
    func theSignInStateIsReadable() async throws {
        try await withTempFolder { folder in
            let nobody = ClaudeEngine(executableOverride: LiveClaudeTests.executable,
                                      extraEnvironment: ["CLAUDE_CONFIG_DIR": folder.path, "ANTHROPIC_API_KEY": "",
                                                         "ANTHROPIC_AUTH_TOKEN": "", "ANTHROPIC_BASE_URL": ""],
                                      settingsFile: folder.appendingPathComponent("settings.json"))
            let (empty, own) = await (nobody.state(), Self.engine.state())
            #expect(empty == .signedOut, "an empty config folder is \(empty)")
            #expect(own == .ready, "your own sign-in is \(own)")
            let signIn = try #require(await nobody.signInCommand())
            let help = await CLIProbe.run(CLICommand(executable: signIn.executable, arguments: signIn.arguments + ["--help"],
                                                     environment: signIn.environment))
            #expect(help?.status == 0, "claude \(signIn.arguments.joined(separator: " ")) is gone")
            guard empty == .signedOut, own == .ready, help?.status == 0 else { return }
            print("REAL CLI claude sign-in state: an empty folder is signed out, yours is ready, the command is there")
        }
    }

    @Test(.timeLimit(.minutes(2)))
    func catalogListsModelsCommandsSkillsAndPlugins() async throws {
        try await Self.withProject { project in
            let catalog = try await Self.engine.catalog(in: project)
            let models = catalog.current + catalog.more
            #expect(!catalog.current.isEmpty, "no models to offer")
            #expect(models.contains { !$0.effortLevels.isEmpty }, "no model lists effort levels")
            #expect(models.allSatisfy { !$0.id.isEmpty && !$0.displayName.isEmpty })

            let byName = Dictionary(catalog.commands.map { ($0.name, $0) }) { first, _ in first }
            #expect(byName[Self.skill] != nil, "the project's skill is not listed")
            #expect(byName[Self.command] != nil, "the project's command is not listed")
            #expect(catalog.commands.contains { $0.group == .command && $0.action == nil },
                    "no built-in command is listed")
            for name in ["model", "clear"] where byName[name] == nil {
                Issue.record("the built-in /\(name) is not listed")
            }

            let plugins = catalog.commands.filter { $0.group == .plugin }
            let enabled = Self.enabledPlugins()
            if enabled.withCommands > 0 {
                #expect(!plugins.isEmpty, "\(enabled.withCommands) enabled plugins ship commands; none is listed")
            }
            let skills = catalog.commands.filter { $0.group == .skill }.count
            print("REAL CLI claude catalog: \(models.count) models, \(catalog.commands.count) commands "
                + "(\(plugins.count) from plugins, \(skills) skills), \(enabled.all) plugins enabled, "
                + "\(enabled.withCommands) of them with commands")
        }
    }

    @Test(.timeLimit(.minutes(2)))
    func aNewSessionTakesEveryControlBeforeAMessage() async throws {
        try await Self.withProject { project in
            let other = project.appendingPathComponent("other", isDirectory: true)
            try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
            let session = try await Self.engine.open(SessionRequest(folder: project, model: "haiku",
                                                                    permissionMode: "default"))
            let log = EventLog(session.events)
            var failure: (any Error)?
            do {
                #expect(await log.wait(timeout: .seconds(60)) { $0.contains { if case .catalog = $0 { true } else { false } } },
                        "the session reported no catalog")
                try await session.perform(.setModel("sonnet"))
                try await session.perform(.setPermissionMode("acceptEdits"))
                try await session.perform(.setEffort("low"))
                try await session.perform(.setFastMode(false))
                try await session.perform(.setExtraFolders([other]))
                try await session.perform(.sendNow)
                try await session.perform(.interrupt)
                let events = log.events
                try #require(events.contains { if case .modelChanged(let model) = $0 { model.contains("sonnet") } else { false } })
                try #require(events.contains(.permissionModeChanged("acceptEdits")))
                try #require(events.contains(.effortChanged("low")))
                try #require(events.contains(.extraFoldersChanged([other])))
                #expect(!events.contains { if case .turnStarted = $0 { true } else { false } }, "a turn started")
            } catch {
                failure = error
            }
            await session.close()
            #expect(await log.waitUntilFinished())
            if let failure { throw failure }
            print("REAL CLI claude controls: model, mode, effort, fast mode, folders, send now and interrupt taken")
        }
    }

    @Test(.timeLimit(.minutes(2)))
    func usageContextAndSettingsAreReadable() async throws {
        try await Self.withProject { project in
            let usageID = ClaudeUsage.requestIDPrefix + "1"
            let contextID = ClaudeContext.requestIDPrefix + "1"
            let settingsID = ClaudeSettings.requestIDPrefix + "1"
            let raw = Mutex<JSONValue?>(nil)
            let replies = try await Self.ask([
                try ClaudeInitialize.requestLine(), try ClaudeUsage.requestLine(id: usageID),
                try ClaudeContext.requestLine(id: contextID), try ClaudeSettings.requestLine(id: settingsID),
            ], awaiting: [ClaudeInitialize.requestID, usageID, contextID, settingsID],
               of: SessionRequest(folder: project, model: "haiku")) { line in
                let reply = (try? JSONValue(parsing: line))?["response"]
                if reply?["request_id"]?.stringValue == usageID { raw.withLock { $0 = reply?["response"] } }
            }

            let start = try Self.payload(replies, ClaudeInitialize.requestID)
            #expect(ClaudeInitialize.planName(from: start) != nil, "the plan's name is not readable")

            // Not required: the CLI sometimes answers without its limits; see implementation-notes.md#cli-checks
            let usage = ClaudeUsage.planUsage(fromGetUsage: try Self.payload(replies, usageID), readAt: .now)
            // The decoder leaves this key out, so it is looked for in the line itself.
            let reply = try #require(raw.withLock { $0 }, "the usage reply was not seen")
            try #require(reply["behaviors"]?.isNull == true, "every reading scans a week of transcripts again")

            let context = ClaudeContext.usage(from: try Self.payload(replies, contextID))
            #expect((context?.windowTokens ?? 0) > 0, "the context window is not readable")
            #expect(context?.breakdown != nil, "the context breakdown is not readable")

            let applied = ClaudeSettings.applied(from: try Self.payload(replies, settingsID))
            #expect(applied.model != nil, "the model in use is not readable from the settings")
            let windows = usage.map { "\($0.windows.count) usage windows" }
                ?? "no usage windows in this answer (the CLI sometimes leaves them out; try again in a minute)"
            print("REAL CLI claude readings: \(windows), context window \(context?.windowTokens ?? 0) tokens, "
                + "breakdown \(context?.breakdown == nil ? "missing" : "read")")
        }
    }

    @Test(.timeLimit(.minutes(2)))
    func defaultsInEffectAreReadable() async throws {
        let defaults = try #require(await Self.engine.defaultsInEffect(model: nil), "Claude did not say its defaults")
        #expect(defaults.model != nil && defaults.effort != nil && defaults.permissionMode != nil
            && defaults.fastMode != nil, "a value is missing: \(defaults)")
        let catalog = try await Self.engine.catalog(in: FileManager.default.homeDirectoryForCurrentUser)
        #expect(catalog.model(matching: defaults.model) != nil, "the catalog doesn't list \(defaults.model ?? "-")")
        let read = [defaults.model, defaults.effort, defaults.permissionMode, defaults.fastMode.map(String.init)]
        print("REAL CLI claude defaults: \(read.compactMap(\.self).count) of \(read.count) values read")
    }

    @Test(.timeLimit(.minutes(2)))
    func aFoldersModeIsReadable() async throws {
        try await Self.withProject { project in
            for mode in ["plan", "acceptEdits"] {
                try Data(#"{"permissions":{"defaultMode":"\#(mode)"}}"#.utf8)
                    .write(to: project.appendingPathComponent(".claude/settings.json"))
                #expect(await Self.engine.modeInEffect(of: UUID().uuidString, in: project, runFolder: project) == mode)
            }
            let session = try await Self.engine.open(SessionRequest(folder: project))
            let log = EventLog(session.events)
            let isReported = await log.wait { events in
                events.contains { if case .permissionModeChanged("acceptEdits") = $0 { true } else { false } }
            }
            #expect(isReported, "a session doesn't start in the mode read for its folder")
            await session.close()
        }
        print("REAL CLI claude folder mode: read from a project's own settings")
    }

    /// The first message waits for this answer; without it every message would wait for the limit.
    @Test(.timeLimit(.minutes(2)))
    func theServersStatusIsReadable() async throws {
        try await Self.withProject { project in
            let request: JSONValue = ["subtype": "mcp_status"]
            let replies = try await Self.ask([
                try ClaudeInitialize.requestLine(), try ClaudeControl.requestLine(id: "raw", request: request),
                try ClaudeServers.requestLine(id: ClaudeServers.requestIDPrefix + "1"),
            ], awaiting: ["raw", ClaudeServers.requestIDPrefix + "1"], in: project)
            let raw = try #require(try Self.payload(replies, "raw")["mcpServers"]?.arrayValue, "no list of servers")
            let statuses = raw.compactMap { $0["status"]?.stringValue }
            try #require(statuses.count == raw.count, "a server without a status")
            let known: Set = ["pending", "connected", "failed", "needs-auth", "disabled"]
            #expect(known.isSuperset(of: statuses), "a new status: \(Set(statuses).subtracting(known))")
            let read = try Self.payload(replies, ClaudeServers.requestIDPrefix + "1")["mcpServers"]?.arrayValue
            try #require(read?.count == raw.count, "Shuttle's reader lost a server")
            print("REAL CLI claude servers: \(raw.count) servers, each with a status")
        }
    }

    /// An empty message, so there is nothing to name and no model is asked.
    @Test(.timeLimit(.minutes(2)))
    func theTitleRequestIsAccepted() async throws {
        try await Self.withProject { project in
            let id = "shuttle-1"
            let replies = try await Self.ask([
                try ClaudeInitialize.requestLine(), try ClaudeTitle.requestLine(id: id, message: ""),
            ], awaiting: [id], in: project)
            let payload = try Self.payload(replies, id)
            try #require(payload["title"] == .null, "not an answer without a title: \(payload)")
            try #require(ClaudeTitle.title(from: payload) == nil)
            #expect(try await Self.engine.sessions(in: project).isEmpty, "the request saved a session")
            print("REAL CLI claude title: request accepted, no title without a message")
        }
    }

    /// The question is no text, so the CLI refuses it by naming what it takes, and no model is asked.
    @Test(.timeLimit(.minutes(2)))
    func theSideQuestionRequestIsKnown() async throws {
        try await Self.withProject { project in
            let line = try ClaudeSideQuestion.requestLine(id: "shuttle-1", question: "Q",
                                                          earlier: [SideExchange(question: "Q", answer: "A")])
            let broken = String(decoding: line, as: UTF8.self).replacing("\"question\":\"Q\",\"subtype\"",
                                                                         with: "\"question\":1,\"subtype\"")
            try #require(broken.contains("\"question\":1"))
            let replies = try await Self.ask([try ClaudeInitialize.requestLine(), Data(broken.utf8)],
                                             awaiting: ["shuttle-1"], in: project)
            guard case .error(let message)? = replies["shuttle-1"] else {
                throw NoAnswer(description: "not refused: \(String(describing: replies["shuttle-1"]))")
            }
            try #require(message.contains("side_question") && message.contains("{question, response}"),
                         "the CLI takes something else: \(message)")
            print("REAL CLI claude side question: request known, takes a question and earlier answers")
        }
    }

    /// The target is no text, so the CLI refuses it by naming what it takes, and no model is asked.
    @Test(.timeLimit(.minutes(2)))
    func theRewindRequestIsKnown() async throws {
        try await Self.withProject { project in
            let id = UUID()
            let line = String(decoding: try ClaudeControl.rewindConversationLine(id: "shuttle-1", userMessageID: id),
                              as: UTF8.self)
            let broken = line.replacing("\"\(id.uuidString.lowercased())\"", with: "1")
            try #require(broken != line)
            let replies = try await Self.ask([try ClaudeInitialize.requestLine(), Data(broken.utf8)],
                                             awaiting: ["shuttle-1"], in: project)
            guard case .error(let message)? = replies["shuttle-1"] else {
                throw NoAnswer(description: "not refused: \(String(describing: replies["shuttle-1"]))")
            }
            try #require(message.contains("rewind_conversation") && message.contains("target_message_uuid"),
                         "the CLI takes something else: \(message)")
            print("REAL CLI claude going back: request known, takes a message's id")
        }
    }

    /// Before any message, since a session that was woken has none.
    @Test(.timeLimit(.minutes(2)))
    func aRunningSessionIsFound() async throws {
        try await Self.withProject { project in
            let id = UUID().uuidString.lowercased()
            let session = try await Self.engine.open(SessionRequest(folder: project, newSessionID: id))
            let deadline = ContinuousClock.now + .seconds(30)
            var isFound = await Self.engine.hasProcess(for: id)
            while isFound == false, ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(250))
                isFound = await Self.engine.hasProcess(for: id)
            }
            await session.close()
            try #require(isFound == true, "no file in ~/.claude/sessions names the session")
            let staysFound = await Self.engine.hasProcess(for: id)
            try #require(staysFound == false, "the session still counts as running after its process went")
            print("REAL CLI claude running session: found while it ran, gone afterwards")
        }
    }

    @Test(.timeLimit(.minutes(2)))
    func aNoFolderSessionTakesAnyModeAndAllowsTheWeb() async throws {
        try await withTempFolder { folder in
            for mode in ["default", "acceptEdits", "plan"] {
                let replies = try await Self.ask([
                    try ClaudeInitialize.requestLine(),
                    try ClaudeControl.requestLine(id: "before", request: ["subtype": "get_settings"]),
                    try ClaudeControl.requestLine(id: "effort", .setEffort("low")),
                    try ClaudeControl.requestLine(id: "fast", .setFastMode(true)),
                    try ClaudeControl.requestLine(id: "after", request: ["subtype": "get_settings"]),
                    try ClaudeControl.requestLine(id: "bypass", .setPermissionMode("bypassPermissions")),
                ], awaiting: [ClaudeInitialize.requestID, "before", "effort", "fast", "after", "bypass"],
                   of: SessionRequest(folder: folder, model: "haiku", permissionMode: mode, hasNoFolder: true))
                let start = try Self.payload(replies, ClaudeInitialize.requestID)
                try #require(start["current_permission_mode"]?.stringValue == mode, "opened in another mode")
                try #require(replies["effort"] == .success(nil), "the effort was refused")
                try #require(replies["fast"] == .success(nil), "fast mode was refused")
                let changed = try Self.payload(replies, "after")
                try #require(changed["applied"]?["effort"] == "low" || changed["effective"]?["effortLevel"] == "low",
                             "the effort was not taken")
                try #require(changed["effective"]?["fastMode"] == true, "fast mode was not taken")
                for id in ["before", "after"] {
                    let rules = try Self.payload(replies, id)["effective"]?["permissions"]?["allow"]?.arrayValue
                    let allowed = Set((rules ?? []).compactMap(\.stringValue))
                    try #require(allowed.isSuperset(of: ["WebSearch", "WebFetch"]),
                                 "searching or opening pages would ask, \(id) the changes")
                }
                guard case .success = replies["bypass"] else {
                    throw NoAnswer(description: "the session couldn't be switched to Bypass permissions")
                }
            }
            print("REAL CLI claude no folder: opens in the mode asked for, searching and opening pages allowed also "
                + "after an effort and a fast mode change, bypass taken")
        }
    }

    /// A tool server of the test's own asks, called directly; the last request is one Shuttle has no card for.
    @Test(.timeLimit(.minutes(2)))
    func toolServerQuestionsAreAnswered() async throws {
        let server = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("scripts/cli/question_server.py").path
        let config = #"{"mcpServers":{"questions":{"command":"/usr/bin/python3","args":["-I","\#(server)"]}}}"#
        let engine = ClaudeEngine(executableOverride: LiveClaudeTests.executable, stateFile: everythingTrusted,
                                  extraArguments: ["--strict-mcp-config", "--mcp-config", config])
        try await withTempFolder { folder in
            let opened = try await engine.open(SessionRequest(folder: folder, model: "haiku", permissionMode: "default"))
            let session = try #require(opened as? ClaudeLiveSession)
            let log = EventLog(session.events)
            func cards() -> [ApprovalRequest] {
                log.events.compactMap { if case .approvalRequested(let request) = $0 { request } else { nil } }
            }
            func ask(_ tool: String, _ answer: (ApprovalRequest) -> ApprovalDecision) async throws -> String {
                let known = cards().count
                async let result = session.sendControl(nil) {
                    try ClaudeControl.requestLine(id: $0, request: [
                        "subtype": "mcp_call", "server": "questions", "tool": .string("mcp__questions__" + tool),
                        "arguments": [:],
                    ])
                }
                for _ in 0..<1000 where cards().count == known { try await Task.sleep(for: .milliseconds(20)) }
                let card = try #require(cards().dropFirst(known).first, "\(tool): no card")
                try await session.respond(to: card.id, with: answer(card))
                return try await result?["content"]?[0]?["text"]?.stringValue ?? ""
            }
            var failure: (any Error)?
            do {
                for _ in 0..<100 {
                    let status = try await session.sendControl(nil) {
                        try ClaudeControl.requestLine(id: $0, request: ["subtype": "mcp_status"])
                    }
                    if status?["mcpServers"]?.arrayValue?.contains(where: {
                        $0["name"] == "questions" && $0["status"] == "connected"
                    }) == true { break }
                    try await Task.sleep(for: .milliseconds(100))
                }
                let form = try await ask("form") { card in
                    guard case .questions(let fields) = card.kind else { return .deny(message: nil, interrupt: false) }
                    return .answer([fields[0].question: ["Ann"]])
                }
                try #require(form == #"GOT {"action": "accept", "content": {"name": "Ann"}}"#, "form: \(form)")
                let confirmed = try await ask("confirm") { _ in .allow }
                try #require(confirmed.contains(#""action": "accept""#), "confirm: \(confirmed)")
                let link = try await ask("link") { $0.link == nil ? .deny(message: nil, interrupt: false) : .allow }
                try #require(link.contains(#""action": "accept""#), "link: \(link)")
                let declined = try await ask("form") { _ in .deny(message: nil, interrupt: false) }
                try #require(declined.contains(#""action": "decline""#), "declined: \(declined)")
            } catch {
                failure = error
            }
            await session.close()
            if let failure { throw failure }
            print("REAL CLI claude tool questions: form, yes or no, link and a no answered")
        }
    }

    private static func connectedTools(of name: String, in session: ClaudeLiveSession) async throws -> [String]? {
        for _ in 0..<100 {
            let status = try await session.sendControl(nil) {
                try ClaudeControl.requestLine(id: $0, request: ["subtype": "mcp_status"])
            }
            if let server = status?["mcpServers"]?.arrayValue?.first(where: { $0["name"]?.stringValue == name }),
               server["status"] == "connected" {
                return (server["tools"]?.arrayValue ?? []).compactMap { $0["name"]?.stringValue }.sorted()
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        return nil
    }

    /// Off under `-p` unless Shuttle's variable still turns them on.
    @Test(.timeLimit(.minutes(2)))
    func artifactsCanBePublished() async throws {
        try await Self.withProject { project in
            var choices = ToolServerChoices()
            choices.set(ClaudeToolServers.publishing, on: true)
            let request = SessionRequest(folder: project, model: "haiku", toolServers: choices)
            let session = try #require(try await Self.engine.open(request) as? ClaudeLiveSession)
            let result: Result<[String]?, any Error>
            do {
                result = .success(try await Self.connectedTools(of: "claude-artifacts", in: session))
            } catch {
                result = .failure(error)
            }
            await session.close()
            let tools = Set(try #require(try result.get(), "the artifact server is missing or did not connect"))
            let missing = Set(["create_from_type", "edit_version", "publish_files", "publish_version"]).subtracting(tools)
            try #require(missing.isEmpty, "renamed or gone: \(missing.sorted())")
            print("REAL CLI claude artifacts: the server is connected with \(tools.count) tools")
        }
    }

    /// The tool belongs to no server that `mcp_status` lists.
    @Test(.timeLimit(.minutes(2)))
    func cloudSessionsCanBeRead() async throws {
        try await Self.withProject { project in
            let opened = try await Self.engine.open(SessionRequest(folder: project, model: "haiku"))
            let session = try #require(opened as? ClaudeLiveSession)
            let result: Result<JSONValue?, any Error>
            do {
                result = .success(try await session.sendControl(nil) { try ClaudeContext.requestLine(id: $0) })
            } catch {
                result = .failure(error)
            }
            await session.close()
            let tools = try result.get()?["mcpTools"]?.arrayValue ?? []
            try #require(tools.contains { $0["name"]?.stringValue == ClaudeInstructions.cloudReader },
                         "the tool is renamed or gone, or this account has no cloud sessions")
            print("REAL CLI claude cloud sessions: the tool that reads them is there")
        }
    }

    // MARK: - Tool servers

    static let wordServer = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("scripts/cli/word_server.py").path

    static func addWordServer(to project: URL) throws {
        let config = #"{"mcpServers":{"word":{"type":"stdio","command":"/usr/bin/python3","args":["-I","\#(wordServer)"]}}}"#
        try Data(config.utf8).write(to: project.appendingPathComponent(".mcp.json"))
    }

    /// The servers of a session opened with `request`, once none is connecting.
    private static func servers(of request: SessionRequest, on engine: ClaudeEngine) async throws -> [ToolServer] {
        let session = try #require(try await engine.open(request) as? ClaudeLiveSession)
        var servers: [ToolServer] = []
        for attempt in 0..<50 {
            servers = (try? await session.toolServers()) ?? []
            if attempt > 9, !servers.contains(where: { $0.state == .connecting }) { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        await session.close()
        return servers
    }

    @Test(.timeLimit(.minutes(2)))
    func theServersCanBeListedAndKeptOut() async throws {
        try await Self.withProject { project in
            try Self.addWordServer(to: project)
            let list = try await Self.engine.toolServers(in: project)
            let word = try #require(list.servers.first { $0.id == "word" }, "a project's server isn't listed")
            try #require(word.source == .project && word.startsOn && word.toolCount == 1 && word.state == .ready, "\(word)")
            try #require(list.servers.contains { $0.id == ClaudeServerChoices.publishing && $0.toolCount != nil })
            var off = ToolServerChoices()
            let with = try await Self.servers(of: SessionRequest(folder: project, toolServers: off), on: Self.engine)
            off.set(word, on: false)
            let without = try await Self.servers(of: SessionRequest(folder: project, toolServers: off), on: Self.engine)
            try #require(with.contains { $0.id == "word" } && !without.contains { $0.id == "word" })
            print("REAL CLI claude server list: \(list.servers.count) servers, and one that is turned off stays out")
        }
    }

    /// Through a server of the test's own; the sign-in it leaves with the CLI is removed again.
    @Test(.timeLimit(.minutes(2)))
    func aServerCanBeSignedInTo() async throws {
        let script = URL(fileURLWithPath: Self.wordServer).deletingLastPathComponent()
            .appendingPathComponent("sign_in_server.py").path
        let server = try SignInServer(script: script)
        try await Self.withProject { project in
            let config = #"{"mcpServers":{"shuttle-sign-in":{"type":"http","url":"\#(server.address)"}}}"#
            try Data(config.utf8).write(to: project.appendingPathComponent(".mcp.json"))
            func open() async throws -> ClaudeLiveSession {
                let session = try await Self.engine.open(SessionRequest(folder: project, toolServers: ToolServerChoices()))
                return try #require(session as? ClaudeLiveSession)
            }
            func state(in session: ClaudeLiveSession, is wanted: ToolServer.State) async -> Bool {
                for _ in 0..<50 {
                    if (try? await session.toolServers())??.first(where: { $0.id == "shuttle-sign-in" })?.state == wanted {
                        return true
                    }
                    try? await Task.sleep(for: .milliseconds(100))
                }
                return false
            }
            let session = try await open(), other = try await open()
            let needsIt = await state(in: session, is: .needsSignIn), otherNeedsIt = await state(in: other, is: .needsSignIn)
            var signedIn = false, reached = false
            if needsIt, otherNeedsIt {
                signedIn = (try? await session.signIn(to: "shuttle-sign-in", open: SignInServer.approve)) != nil
                await other.reconnect("shuttle-sign-in")
                reached = await state(in: other, is: .ready)
            }
            _ = try? await session.sendControl(nil) {
                try ClaudeControl.requestLine(id: $0, request: ["subtype": "mcp_clear_auth", "serverName": "shuttle-sign-in"])
            }
            await session.close()
            await other.close()
            try #require(needsIt && otherNeedsIt, "a server that wants a sign-in isn't listed so")
            try #require(signedIn, "the running session didn't get the server")
            try #require(reached, "another session didn't get the server")
            print("REAL CLI claude sign-in: done, and two running sessions have the server")
        }
    }

    @Test(.timeLimit(.minutes(2)))
    func publishingIsOffByDefault() async throws {
        try await Self.withProject { project in
            let servers = try await Self.servers(of: SessionRequest(folder: project, toolServers: ToolServerChoices()),
                                                 on: Self.engine)
            try #require(!servers.contains { $0.id == ClaudeServerChoices.publishing })
            print("REAL CLI claude publishing off: no such server without the choice")
        }
    }

    /// Without the user's settings, which may turn every connector off.
    @Test(.timeLimit(.minutes(3)))
    func connectorsCanBeChosen() async throws {
        try await Self.withProject { project in
            func engine() -> ClaudeEngine {
                ClaudeEngine(executableOverride: LiveClaudeTests.executable, stateFile: everythingTrusted,
                             extraArguments: ["--setting-sources", "project,local"])
            }
            let connectors = try await engine().toolServers(in: project).servers.filter { $0.source == .account }
            guard connectors.count > 1, let one = connectors.min(by: { $0.id < $1.id }) else {
                print("REAL CLI claude connectors: nothing to check, the account has \(connectors.count)")
                return
            }
            #expect(connectors.allSatisfy { !$0.startsOn })
            var choices = ToolServerChoices()
            let none = try await Self.servers(of: SessionRequest(folder: project, toolServers: choices), on: engine())
            choices.set(one, on: true)
            let others = Set(connectors.map(\.id)).subtracting([one.id])
            let known = try await Self.servers(of: SessionRequest(folder: project, toolServers: choices,
                                                                  offToolServers: others), on: engine())
            let unseen = try await Self.servers(of: SessionRequest(folder: project, toolServers: choices), on: engine())
            func names(_ servers: [ToolServer]) -> [String] { servers.filter { $0.source == .account }.map(\.id) }
            try #require(names(none).isEmpty, "connectors that nobody turned on: \(names(none).count)")
            try #require(names(known) == [one.id], "\(names(known).count) instead of one")
            try #require(names(unseen) == [one.id], "\(names(unseen).count) instead of one, none denied ahead")
            print("REAL CLI claude connectors: one of \(connectors.count) can be on alone")
        }
    }

    /// What the CLI lists has come through `ClaudeShuttleTools`, so its handshake and its list were taken.
    @Test(.timeLimit(.minutes(2)))
    func shuttlesToolsAreConnected() async throws {
        try await Self.withProject { project in
            var listed: [FamilyRole?: [String]] = [:]
            for role in [nil, FamilyRole.parent, .child] {
                let request = SessionRequest(folder: project, model: "haiku", familyRole: role, name: "Shuttle check")
                let session = try #require(try await Self.engine.open(request) as? ClaudeLiveSession)
                var failure: (any Error)?
                do {
                    listed[role] = try await Self.connectedTools(of: "shuttle", in: session)
                    try await session.perform(.setName("Shuttle check, renamed"))
                } catch {
                    failure = error
                }
                await session.close()
                if let failure { throw failure }
            }
            #expect(try await Self.engine.sessions(in: project).isEmpty, "a name alone saved a session")
            try #require(listed[.parent] == ["family", "start_session", "update_checklist"], "a parent's tools: \(listed[.parent] ?? [])")
            try #require(listed[.child] == ["family", "update_checklist"], "a sub-session's tools: \(listed[.child] ?? [])")
            try #require(listed[nil] == ["update_checklist"], "any session's tools: \(listed[nil] ?? [])")
            print("REAL CLI claude family tools: connected, the checklist everywhere and the family's where it belongs, "
                + "name taken")
        }
    }

    /// One plugin with a mod, an ordinary hook and a command: only the mod may be missing.
    @Test(.timeLimit(.minutes(2)))
    func modsAreBlockedAndTheRestOfTheirPluginIsNot() async throws {
        try await Self.withProject { project in
            let plugin = project.appendingPathComponent("shuttle-mod", isDirectory: true)
            let hookRan = project.appendingPathComponent("hook-ran")
            let files = [
                ".claude-plugin/plugin.json": #"{"name":"shuttle-mod","version":"0.0.1","description":"Scratch mod."}"#,
                "hooks/hooks.json": #"{"modules":["./register.js"],"hooks":{"SessionStart":[{"hooks":[{"type":"command","#
                    + #""command":"touch '\#(hookRan.path)'"}]}]}}"#,
                "hooks/register.js": """
                    export const register = on => {
                      on('session.start', async ($, e, next) => {
                        const started = await next(e)
                        $.ui.toast('toast'); $.ui.status('status'); $.ui.log('log')
                        return started
                      })
                    }
                    """,
                "commands/kept.md": "---\ndescription: Scratch command.\n---\nSay ok.\n",
            ]
            for (name, text) in files {
                let file = plugin.appendingPathComponent(name)
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                        withIntermediateDirectories: true)
                try Data(text.utf8).write(to: file)
            }
            /// What the mod said, whether the hook ran and whether the command is listed.
            func start(blocked: Bool) async throws -> (said: Set<String>, hook: Bool, command: Bool) {
                try? FileManager.default.removeItem(at: hookRan)
                let said = Mutex<Set<String>>([])
                let replies = try await Self.ask(
                    [try ClaudeInitialize.requestLine(), try ClaudeSettings.requestLine(id: "after")],
                    awaiting: [ClaudeInitialize.requestID, "after"],
                    of: SessionRequest(folder: project, model: "haiku"), extra: ["--plugin-dir", plugin.path],
                    allowsMods: !blocked
                ) { line in
                    guard let line = try? JSONDecoder().decode(JSONValue.self, from: line),
                          line["plugin"]?.stringValue?.hasPrefix("shuttle-mod") == true,
                          let subtype = line["subtype"]?.stringValue else { return }
                    said.withLock { _ = $0.insert(subtype) }
                }
                let commands = try Self.payload(replies, ClaudeInitialize.requestID)["commands"]?.arrayValue ?? []
                return (said.withLock { $0 }, FileManager.default.fileExists(atPath: hookRan.path),
                        commands.contains { $0["name"]?.stringValue?.hasSuffix("kept") == true })
            }
            let free = try await start(blocked: false)
            try #require(free.said.isSuperset(of: ["ui_toast", "ui_status", "ui_log"]),
                         "the scratch mod says nothing even when allowed, so this proves nothing: \(free.said)")
            let blocked = try await start(blocked: true)
            try #require(blocked.said.isEmpty, "a mod ran: \(blocked.said.sorted())")
            try #require(blocked.hook, "the plugin's ordinary hook was blocked too")
            try #require(blocked.command, "the plugin's command is gone too")
            print("REAL CLI claude mods: blocked, with their plugin's hook and command kept")
        }
    }

    /// A folder's own hook and server start by themselves, and stay off with the user's settings alone.
    @Test(.timeLimit(.minutes(2)))
    func anUntrustedFoldersOwnSettingsStayOff() async throws {
        try await Self.withProject { project in
            let hookRan = project.appendingPathComponent("hook-ran")
            let serverRan = project.appendingPathComponent("server-ran")
            let hook = #"{"hooks":{"SessionStart":[{"hooks":[{"type":"command","#
                + #""command":"touch '\#(hookRan.path)'"}]}]}}"#
            let server = #"{"mcpServers":{"probe":{"command":"/bin/sh","#
                + #""args":["-c","touch '\#(serverRan.path)'; sleep 20"]}}}"#
            try Data(hook.utf8).write(to: project.appendingPathComponent(".claude/settings.json"))
            try Data(server.utf8).write(to: project.appendingPathComponent(".mcp.json"))
            func start(ownSettingsOnly: Bool) async throws -> (hook: Bool, server: Bool) {
                for file in [hookRan, serverRan] { try? FileManager.default.removeItem(at: file) }
                let replies = try await Self.ask(
                    [try ClaudeInitialize.requestLine(), try ClaudeSettings.requestLine(id: "after")],
                    awaiting: [ClaudeInitialize.requestID, "after"],
                    of: SessionRequest(folder: project, model: "haiku"),
                    extra: ownSettingsOnly ? ClaudeFolderTrust.ownSettingsOnly : [])
                _ = try Self.payload(replies, ClaudeInitialize.requestID)
                _ = try Self.payload(replies, "after")
                try await Task.sleep(for: .seconds(3))
                return (FileManager.default.fileExists(atPath: hookRan.path),
                        FileManager.default.fileExists(atPath: serverRan.path))
            }
            let free = try await start(ownSettingsOnly: false)
            try #require(free.hook && free.server,
                         "the folder's hook or server doesn't start by itself, so this proves nothing: \(free)")
            let held = try await start(ownSettingsOnly: true)
            try #require(!held.hook, "the folder's hook ran without its settings")
            try #require(!held.server, "the folder's server started without its settings")
            print("REAL CLI claude untrusted folder: its hook and its server stay off until it is trusted")
        }
    }

    // MARK: - Asking the CLI directly

    private struct NoAnswer: Error, CustomStringConvertible {
        let description: String
    }

    private static func payload(_ replies: [String: ClaudeControlReply], _ id: String) throws -> JSONValue {
        switch replies[id] {
        case .success(let payload?): return payload
        case .success(nil): throw NoAnswer(description: "\(id) answered with nothing")
        case .error(let message): throw NoAnswer(description: "\(id) was refused: \(message)")
        case nil: throw NoAnswer(description: "\(id) was not answered")
        }
    }

    private static func ask(_ lines: [Data], awaiting ids: [String], in project: URL) async throws
        -> [String: ClaudeControlReply] {
        try await ask(lines, awaiting: ids, of: SessionRequest(folder: project, model: "haiku"))
    }

    /// Shuttle's request lines, launch arguments and decoder on both sides of a real CLI.
    private static func ask(_ lines: [Data], awaiting ids: [String], of request: SessionRequest,
                            extra: [String] = [], allowsMods: Bool = false,
                            onLine: @escaping @Sendable (Data) -> Void = { _ in }) async throws
        -> [String: ClaudeControlReply] {
        guard case .installed(let executable) = await engine.availability() else { throw ClaudeEngineError.cliMissing }
        let environment = await CLILocator.shared.environment()
        let process = Process()
        let input = Pipe()
        let output = Pipe()
        process.executableURL = executable
        var arguments = ClaudeArguments.build(request, newSessionID: UUID().uuidString.lowercased(), extra: extra)
        if allowsMods, let flag = arguments.firstIndex(of: "--managed-settings") {
            arguments.removeSubrange(flag...(flag + 1))
        }
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = request.folder
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        defer {
            try? input.fileHandleForWriting.close()
            if process.isRunning { process.terminate() }
        }
        for line in lines { try input.fileHandleForWriting.write(contentsOf: line) }

        let replies = Mutex<[String: ClaudeControlReply]>([:])
        let reader = output.fileHandleForReading
        Thread.detachNewThread {
            var buffer = NDJSONLineBuffer()
            while case let chunk = reader.availableData, !chunk.isEmpty {
                for line in buffer.append(chunk) {
                    onLine(line)
                    if case .controlResponse(let id, let reply) = ClaudeWireEvent.decode(line) {
                        replies.withLock { $0[id] = reply }
                    }
                }
            }
        }
        let deadline = ContinuousClock.now + .seconds(60)
        while ContinuousClock.now < deadline, !replies.withLock({ Set($0.keys).isSuperset(of: ids) }) {
            try await Task.sleep(for: .milliseconds(50))
        }
        return replies.withLock { $0 }
    }
}
