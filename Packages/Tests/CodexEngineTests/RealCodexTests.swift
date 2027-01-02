import Foundation
import ShuttleCore
import Testing
@testable import CodexEngine

// No turn is started, so none of the plan is used; see docs/notes/implementation-notes.md#cli-checks
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["SHUTTLE_REAL_CLI"] == "1"))
struct RealCodexTests {
    /// The command that signs in is only asked for its help, so no browser opens.
    @Test(.timeLimit(.minutes(1)))
    func theSignInStateIsReadable() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("shuttle-codex-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let nobody = CodexEngine(executableOverride: LiveCodex.executable, codexHome: home)
        let (empty, own) = await (nobody.state(), CodexEngine(executableOverride: LiveCodex.executable).state())
        #expect(empty == .signedOut, "an empty config folder is \(empty)")
        #expect(own == .ready, "your own sign-in is \(own)")
        let signIn = try #require(await nobody.signInCommand())
        let help = await CLIProbe.run(CLICommand(executable: signIn.executable, arguments: signIn.arguments + ["--help"],
                                                 environment: signIn.environment))
        #expect(help?.status == 0, "codex \(signIn.arguments.joined(separator: " ")) is gone")
        guard empty == .signedOut, own == .ready, help?.status == 0 else { return }
        print("REAL CLI codex sign-in state: an empty folder is signed out, yours is ready, the command is there")
    }

    @Test(.timeLimit(.minutes(2)))
    func catalogListsModelsModesAndCommands() async throws {
        let folder = try LiveCodex.freshFolder("real-catalog")
        let skill = folder.appendingPathComponent(".codex/skills/shuttle-check", isDirectory: true)
        try FileManager.default.createDirectory(at: skill, withIntermediateDirectories: true)
        try Data("---\nname: shuttle-check\ndescription: Scratch skill for the Shuttle check.\n---\nSay ok.\n".utf8)
            .write(to: skill.appendingPathComponent("SKILL.md"))
        let catalog = try await CodexEngine(executableOverride: LiveCodex.executable).catalog(in: folder)
        let models = catalog.current + catalog.more
        #expect(catalog.current.contains { $0.isRecommended }, "no model is marked as the default")
        #expect(models.contains { !$0.effortLevels.isEmpty }, "no model lists effort levels")
        #expect(models.contains { $0.id == LiveCodex.model }, "\(LiveCodex.model) is not offered")
        let modes = Set(catalog.permissionModes.map(\.id))
        #expect(modes.isSuperset(of: [CodexModes.readOnly, CodexModes.workspace]),
                "the modes do not include Read only and Workspace: \(modes.sorted())")
        let listed = Set(catalog.commands.map(\.name))
        #expect(listed.contains("shuttle-check"), "the folder's own skill is not listed")
        #expect(listed.isSuperset(of: CodexCatalog.commandTable.map(\.name)), "a built-in command is missing")
        let plugins = catalog.commands.filter { $0.group == .plugin }.count
        let skills = catalog.commands.filter { $0.group == .skill }.count
        print("REAL CLI codex catalog: \(models.count) models, \(catalog.permissionModes.count) modes, "
            + "\(catalog.commands.count) commands (\(plugins) from plugins, \(skills) skills)")
    }

    @Test(.timeLimit(.minutes(2)))
    func aNewThreadReportsUsageAndTakesSettings() async throws {
        try await LiveCodex.withSession("real-open", mode: CodexModes.readOnly) { live in
            _ = try await LiveCodex.first(live.log, within: .seconds(20), "catalog") {
                if case .catalog(let catalog) = $0 { catalog } else { nil }
            }
            let usage = try await LiveCodex.first(live.log, within: .seconds(20), "planUsage") {
                if case .planUsage(let usage) = $0 { usage } else { nil }
            }
            #expect(!usage.windows.isEmpty, "no plan usage window is readable")

            let start = await live.log.events.count
            try await live.session.perform(.setPermissionMode(CodexModes.workspace))
            let mode = try await LiveCodex.first(live.log, after: start, within: .seconds(20), "permissionModeChanged") {
                if case .permissionModeChanged(let mode) = $0 { mode } else { nil }
            }
            try #require(mode == CodexModes.workspace)
            try await live.session.perform(.setEffort("medium"))
            try await live.session.perform(.setModel(LiveCodex.model))
            try await live.session.perform(.interrupt)
            #expect(await !live.log.events.contains { if case .turnStarted = $0 { true } else { false } },
                    "a turn started")
            print("REAL CLI codex thread: \(usage.windows.count) usage windows, settings taken")
        }
    }

    private static let home = FileManager.default.homeDirectoryForCurrentUser

    /// A connection of its own, closed in every path.
    private static func withConnection<Value: Sendable>(_ body: (CodexConnection) async throws -> Value) async throws
        -> Value {
        var executable = LiveCodex.executable
        if executable == nil { executable = await CLILocator.shared.locate("codex") }
        let environment = CodexEngine.serverEnvironment(await CLILocator.shared.environment(),
                                                        codexHome: CodexEngine.defaultCodexHome)
        let connection = CodexConnection(transport: try ProcessTransport(executable: #require(executable),
                                                                         environment: environment, folder: home))
        do {
            try await connection.initialize(clientName: "shuttle", version: CodexLiveSession.clientVersion)
            let value = try await body(connection)
            await connection.close()
            return value
        } catch {
            await connection.close()
            throw error
        }
    }

    /// Opens no app. See docs/notes/implementation-notes.md#mac-apps-for-claude
    @Test(.timeLimit(.minutes(2)))
    func macAppsCanBeReached() async throws {
        let control = CodexEngine(executableOverride: LiveCodex.executable).appControl
        guard await control.state() == .ready else {
            print("REAL CLI codex Mac apps: not checked, since the ChatGPT app's computer use isn't on this Mac")
            return
        }
        let started = try await Self.withConnection { connection in
            let log = IncomingLog(connection)
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            let config = try await connection.request("config/read", ["cwd": .string(home)])["config"]
            _ = try await connection.request("thread/start", [
                "cwd": .string(home), "ephemeral": true, "config": CodexAppControlSession.ownServerOnly(config),
            ])
            func servers(_ items: [CodexIncoming]) -> Set<String> {
                Set(items.compactMap { item in
                    guard case .notification("mcpServer/startupStatus/updated", let params) = item else { return nil }
                    return params["name"]?.stringValue
                })
            }
            _ = await log.wait { servers($0).contains(CodexAppControlSession.server) }
            try await Task.sleep(for: .seconds(1))
            return await servers(log.items)
        }
        try #require(started == [CodexAppControlSession.server])

        let session = control.makeSession()
        let answer = await session.run(AppControlStep(title: "Adding", code: "nodeRepl.write(40 + 2)")) { _ in
            Issue.record("it asked for an app")
            return .deny(message: nil, interrupt: false)
        }
        await session.stop()
        try #require(!answer.isError && answer.parts.contains(.text("42")))
        print("REAL CLI codex Mac apps: reached without a turn, and none of your other servers started")
    }

    /// The id of the home folder's newest saved thread, where a reading's own would be; nil when there is none.
    private static func newestThread() async throws -> String? {
        try await withConnection { connection in
            let page = try await connection.request("thread/list", [
                "cwd": [.string(home.path)], "sortKey": "created_at", "limit": 1,
            ])
            return CodexModes.listEntries(page).first?["id"]?.stringValue
        }
    }

    /// A server that ignored the field would take the second request too, and give the thread its tools back.
    @Test(.timeLimit(.minutes(2)))
    func theTitleThreadIsIsolated() async throws {
        let params = CodexScratchThread.titleParams(model: LiveCodex.model)
        try await Self.withConnection { connection in
            let answer = try await connection.request("thread/start", .object(params))
            #expect(answer["thread"]?["ephemeral"] == true)
            try #require(answer["isolatedDynamicTools"] == true, "the server doesn't say the thread is isolated")
            try #require(answer["instructionSources"] == [], "the thread reads the user's instructions")
            let incomplete = params.filter { $0.key != "environments" }
            let refusal = try await #require(throws: CodexError.self, "isolation is not enforced") {
                try await connection.request("thread/start", .object(incomplete))
            }
            try #require(refusal.isRejection, "\(refusal)")
        }
        print("REAL CLI codex title thread: reported as isolated, no instruction files, "
            + "refused without the empty environments")
    }

    @Test(.timeLimit(.minutes(2)))
    func defaultsInEffectAreReadable() async throws {
        let engine = CodexEngine(executableOverride: LiveCodex.executable)
        let before = try await Self.newestThread()
        let defaults = try #require(await engine.defaultsInEffect(model: nil), "Codex did not say its defaults")
        let after = try await Self.newestThread()
        try #require(after == before, "the throwaway thread is listed")

        #expect(defaults.model != nil && defaults.effort != nil && defaults.permissionMode != nil
            && defaults.fastMode != nil, "a value is missing: \(defaults)")
        let catalog = try await engine.catalog(in: FileManager.default.homeDirectoryForCurrentUser)
        #expect(catalog.model(matching: defaults.model) != nil, "the catalog doesn't list \(defaults.model ?? "-")")
        let read = [defaults.model, defaults.effort, defaults.permissionMode, defaults.fastMode.map(String.init)]
        print("REAL CLI codex defaults: \(read.compactMap(\.self).count) of \(read.count) values read, "
            + "no thread left behind")
    }

    /// What the server answered to the open, and the mode the session then reports.
    private static func openedWithoutAFolder(_ mode: String) async throws -> (answer: JSONValue, mode: String) {
        let located = await CLILocator.shared.locate("codex")
        let executable = try #require(LiveCodex.executable ?? located)
        let environment = CodexEngine.serverEnvironment(await CLILocator.shared.environment(),
                                                        codexHome: CodexEngine.userCodexHome)
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("shuttle-nofolder-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let wire = WireLog()
        let engine = CodexEngine(transport: { folder in
            RecordingTransport(try ProcessTransport(executable: executable, environment: environment, folder: folder),
                               wire)
        })
        let session = try await engine.open(SessionRequest(
            folder: folder, model: LiveCodex.model, permissionMode: mode, extraFolders: [home], hasNoFolder: true))
        let log = EventLog(try #require(session as? CodexLiveSession))
        _ = await log.wait(timeout: .seconds(20)) { $0.contains { $0.permissionMode != nil } }
        let shown = await log.events.compactMap(\.permissionMode).first
        await session.close()
        let answer = wire.lines.compactMap { $0.message["result"] }.first { $0["sandbox"] != nil }
        return (try #require(answer, "no answer names a sandbox"), try #require(shown, "no mode was reported"))
    }

    /// A server that ignored the instruction's field would take a number there too.
    @Test(.timeLimit(.minutes(2)))
    func aNoFolderThreadOpensInItsMode() async throws {
        for mode in [CodexModes.readOnly, CodexModes.workspace, CodexModes.fullAccess] {
            let opened = try await Self.openedWithoutAFolder(mode)
            try #require(opened.mode == mode)
            try #require(CodexModes.id(for: opened.answer, ignoringPlan: true) == mode,
                         "the server opened it in another mode")
            try #require(CodexSettings(opened.answer).extraRoots.isEmpty, "the thread has an extra folder")
        }
        try await Self.withConnection { connection in
            let refusal = try await #require(throws: CodexError.self, "the server doesn't read the instruction") {
                try await connection.request("thread/start", [
                    "cwd": .string(Self.home.path), "ephemeral": true, "developerInstructions": 5,
                ])
            }
            try #require(refusal.isRejection, "\(refusal)")
        }
        print("REAL CLI codex no folder: opens in the mode asked for, without extra folders, instruction read")
    }

    /// Lists only: a call would add a site to the account.
    @Test(.timeLimit(.minutes(2)))
    func sitesCanBePublished() async throws {
        let answer = try await Self.withConnection { try await $0.request("mcpServerStatus/list", ["serverName": "codex_apps"]) }
        let apps = try #require(answer["data"]?.arrayValue?.first { $0["name"] == "codex_apps" }, "no server for apps")
        let tools = try #require(apps["tools"]?.objectValue)
        try #require(tools["sites.create_site"] != nil, "the Sites plugin is missing or off")
        for name in CodexItems.siteDeployments.sorted() {
            let fields = try #require(tools[name]?["outputSchema"]?["properties"]?.objectValue, "\(name) is gone")
            try #require(Set(["status", "title", "url"]).isSubset(of: fields.keys), "\(name) answers without its address")
            try #require(fields["status"]?["enum"]?.arrayValue?.contains("succeeded") == true, "\(name): another status")
        }
        print("REAL CLI codex sites: \(tools.keys.count { $0.hasPrefix("sites.") }) tools, each deployment gives its address")
    }

    /// The one server that has a switch of its own in the config.
    @Test(.timeLimit(.minutes(2)))
    func theAppsCanBeSwitchedOff() async throws {
        let apps = ToolServer(id: CodexServers.apps, name: "", source: .account, startsOn: true)
        var counts: [Int] = []
        for isOn in [true, false] {
            var choices = ToolServerChoices()
            choices.set(apps, on: isOn)
            let config = CodexServers.config(for: choices, config: [:])
            counts.append(try await Self.withConnection { connection in
                let thread = try await connection.request("thread/start", [
                    "cwd": .string(Self.home.path), "ephemeral": true, "config": config,
                ])
                let id = try #require(thread["thread"]?["id"]?.stringValue)
                let status = try await CodexServers.status(of: id, through: connection)
                return status.first { $0["name"]?.stringValue == CodexServers.apps }?["tools"]?.objectValue?.count ?? 0
            })
        }
        try #require(counts[0] > 0 && counts[1] == 0, "tools with the apps on and off: \(counts)")
        print("REAL CLI codex apps: \(counts[0]) tools, none once they are off")
    }

    /// Refused or read back as another mode, Full access would be unusable or shown as a custom one.
    @Test(.timeLimit(.minutes(2)))
    func fullAccessLetsAppRequestsThrough() async throws {
        var params = try #require(CodexModes.openFields(for: CodexModes.fullAccess, profiles: nil))
        params["cwd"] = .string(Self.home.path)
        params["ephemeral"] = true
        let opened = params
        let answer = try await Self.withConnection { try await $0.request("thread/start", .object(opened)) }
        let settings = CodexSettings(answer)
        try #require(CodexModes.hasFullAccessPolicy(settings), "the server reports another approval policy")
        try #require(CodexModes.id(for: settings) == CodexModes.fullAccess)
        print("REAL CLI codex app requests: Full access takes and reports the policy that asks instead of refusing")
    }

    /// In a Codex home of its own, with a profile and no reviewer: Codex's default decides, and may change.
    @Test(.timeLimit(.minutes(2)))
    func aProfileSaysWhoReviews() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("shuttle-reviewer-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let config = "approval_policy = \"on-request\"\n[permissions.dev]\nextends = \":workspace\"\n"
        try Data(config.utf8).write(to: folder.appendingPathComponent("config.toml"))
        let located = await CLILocator.shared.locate("codex")
        let executable = try #require(LiveCodex.executable ?? located)
        let environment = CodexEngine.serverEnvironment(await CLILocator.shared.environment(), codexHome: folder)
        let wire = WireLog()
        let engine = CodexEngine(codexHome: folder, transport: { folder in
            RecordingTransport(try ProcessTransport(executable: executable, environment: environment, folder: folder),
                               wire)
        })

        let opened = try await engine.open(SessionRequest(folder: folder, permissionMode: "profile:dev"))
        let log = EventLog(try #require(opened as? CodexLiveSession))
        let answer = wire.lines.compactMap { $0.message["result"] }.first { $0["sandbox"] != nil }
        let reviewer = answer?["approvalsReviewer"]?.stringValue
        let expected = reviewer == "user" ? "profile:dev" : "auto-review:profile:dev"
        let isShown = await log.wait(timeout: .seconds(20)) { $0.compactMap(\.permissionMode).last == expected }
        let start = await log.events.count
        try await opened.perform(.setPermissionMode(CodexModes.autoReview))
        try await opened.perform(.setPermissionMode("profile:dev"))
        let isBack = await log.wait(timeout: .seconds(20)) {
            $0.dropFirst(start).compactMap(\.permissionMode).last == "profile:dev"
        }
        await opened.close()
        let reported = wire.lines.filter { $0.message["method"] == "thread/settings/updated" }
            .map { $0.message["params"]?["threadSettings"]?["approvalsReviewer"]?.stringValue }

        try #require(["user", "auto_review"].contains(reviewer), "the answer names no reviewer Shuttle knows")
        try #require(isShown, "\(expected) is not shown while \(reviewer ?? "nobody") reviews")
        try #require(isBack, "the review of Auto-review went on under the profile")
        try #require(reported == ["auto_review", "user"], "a settings change reports other reviewers: \(reported)")
        print("REAL CLI codex reviewer: a profile shows who reviews, and leaving Auto-review for it ends the review")
    }

    /// A server started with these values on top of the user's config.
    private static func connection(in folder: URL, config: [String]) async throws -> CodexConnection {
        var executable = LiveCodex.executable
        if executable == nil { executable = await CLILocator.shared.locate("codex") }
        let wrapper = folder.appendingPathComponent("codex-with-config.sh")
        let options = config.map { "-c '\($0)'" }.joined(separator: " ")
        try Data("#!/bin/sh\nexec '\(try #require(executable).path)' \"$@\" \(options)\n".utf8).write(to: wrapper)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wrapper.path)
        let environment = CodexEngine.serverEnvironment(await CLILocator.shared.environment(),
                                                        codexHome: CodexEngine.defaultCodexHome)
        return CodexConnection(transport: try ProcessTransport(executable: wrapper, environment: environment,
                                                               folder: folder))
    }

    /// Unread, they would be replaced by Shuttle's own without a word.
    @Test(.timeLimit(.minutes(2)))
    func theUsersInstructionsAreReadable() async throws {
        let folder = try LiveCodex.freshFolder("real-instructions")
        let connection = try await Self.connection(in: folder, config: [#"developer_instructions="Shuttle check.""#])
        let result: Result<CodexLists, any Error>
        do {
            _ = try await connection.initialize(clientName: "shuttle", version: CodexLiveSession.clientVersion)
            result = .success(await CodexLists.read(for: folder, through: connection))
        } catch {
            result = .failure(error)
        }
        await connection.close()
        try #require(try result.get().developerInstructions == "Shuttle check.")
        print("REAL CLI codex instructions: the user's own are read")
    }

    /// In a Codex home of its own, so the config holds one server and nothing of the user's.
    @Test(.timeLimit(.minutes(2)))
    func theServersCanBeListedAndSwitched() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("shuttle-servers-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let config = "[mcp_servers.word]\ncommand = \"/usr/bin/python3\"\nargs = [\"-I\", \"\(LiveCodex.wordServer)\"]\n"
            + "[mcp_servers.paused]\ncommand = \"/usr/bin/python3\"\nargs = [\"-I\", \"\(LiveCodex.wordServer)\"]\nenabled = false\n"
        try Data(config.utf8).write(to: folder.appendingPathComponent("config.toml"))
        let located = await CLILocator.shared.locate("codex")
        let executable = try #require(LiveCodex.executable ?? located)
        let environment = CodexEngine.serverEnvironment(await CLILocator.shared.environment(), codexHome: folder)
        let engine = CodexEngine(codexHome: folder, transport: { folder in
            try ProcessTransport(executable: executable, environment: environment, folder: folder)
        })
        let list = try await engine.toolServers(in: folder).servers
        let word = try #require(list.first { $0.id == "word" }, "the config's server isn't listed")
        let paused = try #require(list.first { $0.id == "paused" }, "a server the config has off isn't listed")
        try #require(word.startsOn && word.toolCount == 1 && word.source == .user, "\(word)")
        try #require(!paused.startsOn && paused.canSwitch, "\(paused)")

        func servers(_ choices: ToolServerChoices) async throws -> [String: Int] {
            let session = try #require(try await engine.open(SessionRequest(folder: folder, toolServers: choices))
                as? CodexLiveSession)
            var servers: [ToolServer] = []
            for _ in 0..<50 {
                servers = (try? await session.toolServers()) ?? []
                if !servers.contains(where: { $0.state == .connecting }) { break }
                try? await Task.sleep(for: .milliseconds(100))
            }
            await session.close()
            return Dictionary(uniqueKeysWithValues: servers.map { ($0.id, $0.toolCount ?? 0) })
        }
        var choices = ToolServerChoices()
        try #require(try await servers(choices)["word"] == 1)
        choices.set(word, on: false)
        choices.set(paused, on: true)
        choices.set(ToolServer(id: "gone", name: "gone", source: .user, startsOn: true), on: false)
        let switched = try await servers(choices)
        try #require(switched["word"] == nil && switched["paused"] == 1, "\(switched)")
        print("REAL CLI codex server list: read, and each server can be turned on and off, one unknown name included")
    }

    /// Through a server and a Codex home of the test's own, so nothing stays in the user's.
    @Test(.timeLimit(.minutes(2)))
    func aServerCanBeSignedInTo() async throws {
        let server = try SignInServer(script: Self.repository.appendingPathComponent("scripts/cli/sign_in_server.py").path)
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("shuttle-sign-in-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let config = "mcp_oauth_credentials_store = \"file\"\n"
            + ["one", "two"].map { "[mcp_servers.\($0)]\nurl = \"\(server.address)\"\n" }.joined()
        try Data(config.utf8).write(to: folder.appendingPathComponent("config.toml"))
        let located = await CLILocator.shared.locate("codex")
        let executable = try #require(LiveCodex.executable ?? located)
        let environment = CodexEngine.serverEnvironment(await CLILocator.shared.environment(), codexHome: folder)
        let engine = CodexEngine(codexHome: folder, transport: { folder in
            try ProcessTransport(executable: executable, environment: environment, folder: folder)
        })
        let session = try #require(try await engine.open(SessionRequest(folder: folder)) as? CodexLiveSession)
        func state(of name: String, is wanted: ToolServer.State) async -> Bool {
            for _ in 0..<50 {
                if (try? await session.toolServers())??.first(where: { $0.id == name })?.state == wanted { return true }
                try? await Task.sleep(for: .milliseconds(100))
            }
            return false
        }
        let needsIt = await state(of: "one", is: .needsSignIn)
        await #expect(throws: SignInFailed.self) { try await session.signIn(to: "one", open: SignInServer.refuse) }
        try? await session.signIn(to: "one", open: SignInServer.approve)
        let signedIn = await state(of: "one", is: .ready)
        try? await engine.signIn(to: "two", in: folder, open: SignInServer.approve)
        await session.reconnect("two")
        let reached = await state(of: "two", is: .ready)
        await session.close()
        try #require(needsIt, "a server that wants a sign-in isn't listed so")
        try #require(signedIn, "the running session didn't get the server")
        try #require(reached, "a sign-in made outside the session didn't reach it")
        print("REAL CLI codex sign-in: refused, then done, and one made outside the session reaches it")
    }

    /// A tool server of the test's own asks, called directly, and one that can't start.
    @Test(.timeLimit(.minutes(2)))
    func toolServerQuestionsAreAnswered() async throws {
        let server = Self.repository.appendingPathComponent("scripts/cli/question_server.py").path
        let folder = try LiveCodex.freshFolder("real-questions")
        let connection = try await Self.connection(in: folder, config: [
            #"mcp_servers.questions.command="/usr/bin/python3""#,
            #"mcp_servers.questions.args=["-I", "\#(server)"]"#,
            #"mcp_servers.broken.command="/nonexistent/server""#,
        ])
        let session = try await CodexLiveSession.open(SessionRequest(folder: folder, model: LiveCodex.model,
                                                                     permissionMode: CodexModes.readOnly),
                                                      connection: connection)
        let log = EventLog(session)
        var failure: (any Error)?
        do {
            let thread = try await LiveCodex.first(log, within: .seconds(10), "sessionStarted") {
                if case .sessionStarted(let id, _) = $0 { id } else { nil }
            }
            func ask(_ tool: String, _ answer: (ApprovalRequest) -> ApprovalDecision) async throws -> String {
                let known = Set(await log.events.compactMap(\.approval).map(\.id))
                async let result = connection.request("mcpServer/tool/call", [
                    "threadId": .string(thread), "server": "questions", "tool": .string(tool), "arguments": [:],
                ])
                try #require(await log.wait(timeout: .seconds(30)) {
                    $0.compactMap(\.approval).contains { !known.contains($0.id) }
                }, "\(tool): no card")
                let card = try #require(await log.events.compactMap(\.approval).last)
                try await session.respond(to: card.id, with: answer(card))
                return try await result["content"]?[0]?["text"]?.stringValue ?? ""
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
            print("REAL CLI codex tool questions: form, yes or no, link and a no answered")
        } catch {
            failure = error
        }
        await session.close()
        if let failure { throw failure }
    }

    @Test(.timeLimit(.minutes(2)))
    func aServerThatCannotStartIsReported() async throws {
        let events = try await Self.withConnection { connection in
            _ = try await connection.request("thread/start", [
                "cwd": .string(Self.home.path), "ephemeral": true, "sandbox": "read-only",
                "config": ["mcp_servers": ["shuttle_broken": ["command": "/nonexistent/server"]]],
            ])
            let reading = Task { () -> [EngineEvent] in
                var mapper = CodexEventMapper(threadID: "")
                _ = mapper.map(.notification(method: "turn/started", params: ["turn": ["id": "t"]]))
                for await item in connection.incoming {
                    guard case .notification("mcpServer/startupStatus/updated", let params) = item,
                          params["name"] == "shuttle_broken" else { continue }
                    let events = mapper.map(.notification(method: "mcpServer/startupStatus/updated", params: params))
                    if !events.isEmpty { return events }
                }
                return []
            }
            let timer = Task {
                try? await Task.sleep(for: .seconds(30))
                reading.cancel()
            }
            defer { timer.cancel() }
            return await reading.value
        }
        guard case .notice("server-shuttle_broken", .toolServer, _)? = events.first else {
            throw LiveTestFailure(description: "no notice: \(events)")
        }
        print("REAL CLI codex failed server: reported by name")
    }

    /// Made-up ids: the server only reads the record, so this checks its fields and not what it leads to.
    @Test(.timeLimit(.minutes(2)))
    func theRecordOfABlockIsReadable() async throws {
        let actions: [JSONValue] = [
            ["type": "command", "source": "unifiedExec", "command": "ls", "cwd": "/tmp"],
            ["type": "execve", "source": "unifiedExec", "program": "/bin/ls", "argv": ["ls"], "cwd": "/tmp"],
            ["type": "applyPatch", "cwd": "/tmp", "files": ["/tmp/a"]],
            ["type": "networkAccess", "target": "https://x.com:443", "host": "x.com", "protocol": "https", "port": 443],
            ["type": "networkAccess", "target": "x.com:1080", "host": "x.com", "protocol": "socks5Tcp", "port": 1080],
            ["type": "mcpToolCall", "server": "s", "toolName": "t", "connectorId": nil],
            ["type": "requestPermissions", "reason": nil, "permissions": ["network": ["enabled": true], "fileSystem": nil]],
            ["type": "requestPermissions", "permissions": ["fileSystem": [
                "entries": nil, "read": nil, "write": ["/tmp/a"], "globScanMaxDepth": 1,
            ]]],
            ["type": "requestPermissions", "permissions": ["fileSystem": [
                "read": nil, "write": nil, "globScanMaxDepth": nil,
                "entries": [["access": "write", "path": ["type": "path", "path": "/tmp/a"]]],
            ]]],
        ]
        try await Self.withConnection { connection in
            let answer = try await connection.request("thread/start", ["cwd": .string(Self.home.path), "ephemeral": true])
            let thread = try #require(answer["thread"]?["id"])
            for action in actions {
                let review = try #require(CodexReview([
                    "reviewId": "r", "targetItemId": "e", "turnId": "t", "startedAtMs": 1, "completedAtMs": 2,
                    "decisionSource": "agent", "action": action,
                    "review": ["status": "denied", "riskLevel": "high", "userAuthorization": "low", "rationale": "x"],
                ]))
                #expect(review.canBeAllowed)
                _ = try await connection.request("thread/approveGuardianDeniedAction",
                                                 ["threadId": thread, "event": review.event])
            }
        }
        print("REAL CLI codex blocked action: the record of \(actions.count) kinds of action is taken back")
    }

    private static let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// A connection that asks for everything is told of a started thread; Shuttle's own isn't.
    @Test(.timeLimit(.minutes(1)))
    func unwantedNotificationsAreLeftOut() async throws {
        func methods(_ connection: CodexConnection) async throws -> Set<String> {
            let arrived = Task {
                var methods: Set<String> = []
                for await case .notification(let method, _) in connection.incoming { methods.insert(method) }
                return methods
            }
            _ = try await connection.request("thread/start", ["cwd": .string(Self.home.path), "ephemeral": true])
            try await Task.sleep(for: .seconds(1))
            await connection.close()
            return await arrived.value
        }
        let environment = CodexEngine.serverEnvironment(await CLILocator.shared.environment(),
                                                        codexHome: CodexEngine.defaultCodexHome)
        var executable = LiveCodex.executable
        if executable == nil { executable = await CLILocator.shared.locate("codex") }
        let all = CodexConnection(transport: try ProcessTransport(executable: #require(executable),
                                                                  environment: environment, folder: Self.home))
        _ = try await all.request("initialize", [
            "clientInfo": ["name": "shuttle", "title": "Shuttle", "version": .string(CodexLiveSession.clientVersion)],
            "capabilities": ["experimentalApi": true],
        ])
        try await all.notify("initialized", .null)
        try #require(try await methods(all).contains("thread/started"), "the check has nothing to go by")
        let left = try await Self.withConnection(methods)
        try #require(left.isDisjoint(with: CodexWireDrift.unwanted), "\(left.sorted())")
        print("REAL CLI codex left out: \(CodexWireDrift.unwanted.count) kinds of notifications Shuttle never reads")
    }
}
