import Foundation
import ShuttleCore
import Testing
@testable import CodexEngine

// No turn is started, so none of the plan is used; see docs/notes/implementation-notes.md#cli-checks
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["SHUTTLE_REAL_CLI"] == "1"))
struct RealCodexTests {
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

    /// Asked for more than it may have. A server that ignored the instruction's field would take a number there too.
    @Test(.timeLimit(.minutes(2)))
    func aNoFolderThreadOpensReadOnly() async throws {
        for (asked, expected) in [(CodexModes.fullAccess, CodexModes.readOnly), (CodexModes.plan, CodexModes.plan)] {
            let opened = try await Self.openedWithoutAFolder(asked)
            try #require(opened.mode == expected)
            try #require(CodexModes.id(for: opened.answer, ignoringPlan: true) == CodexModes.readOnly,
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
        print("REAL CLI codex no folder: opens read-only and asking, also under Plan, instruction read")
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
}
