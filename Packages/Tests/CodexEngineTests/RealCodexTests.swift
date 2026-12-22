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
            #expect(mode == CodexModes.workspace)
            try await live.session.perform(.setEffort("medium"))
            try await live.session.perform(.setModel(LiveCodex.model))
            try await live.session.perform(.interrupt)
            #expect(await !live.log.events.contains { if case .turnStarted = $0 { true } else { false } },
                    "a turn started")
            print("REAL CLI codex thread: \(usage.windows.count) usage windows, settings taken")
        }
    }
}
