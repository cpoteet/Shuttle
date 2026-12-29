import Foundation
import ShuttleCore
import Testing
@testable import CodexEngine

@Suite struct CodexCatalogTests {
    @Test func theToolServersHaveACommand() {
        #expect(CodexCatalog.commandTable.first { $0.name == "mcp" }?.action == .openToolServers)
    }

    @Test func currentIsNewestPerFamily() throws {
        let page = try MapperHarness.result("codex-model-list", line: 5)
        let catalog = CodexCatalog.catalog(models: page, skills: nil)
        #expect(catalog.current.map(\.id) == ["gpt-6.3-astra", "gpt-6.2-sol", "gpt-6.1-terra", "gpt-6-luna"])
        #expect(catalog.more.map(\.id) == ["gpt-6.2-astra", "gpt-6.1-sol", "gpt-6-astra", "gpt-6-sol", "gpt-5.6-luna"])

        let withHidden = try MapperHarness.result("codex-model-list", line: 9)
        let visible = CodexCatalog.catalog(models: withHidden, skills: nil)
        #expect(visible.current.map(\.id) == catalog.current.map(\.id))
        #expect(visible.more.map(\.id) == catalog.more.map(\.id))
    }

    @Test func pagesAreJoinedInOrder() throws {
        let pages: JSONValue = .array([try MapperHarness.result("codex-model-list", line: 11),
                                       try MapperHarness.result("codex-model-list", line: 13)])
        let catalog = CodexCatalog.catalog(models: pages, skills: nil)
        #expect(catalog.current.map(\.id) == ["gpt-6.3-astra", "gpt-6.2-sol", "gpt-6.1-terra"])
        #expect(catalog.more.map(\.id) == ["gpt-6.2-astra"])
    }

    @Test func modelOptionFields() throws {
        let catalog = CodexCatalog.catalog(models: try MapperHarness.result("codex-model-list", line: 5), skills: nil)
        let astra = try #require(catalog.current.first)
        #expect(astra.displayName == "GPT-6.3-Astra")
        #expect(astra.summary == "Our most capable and intuitive model.")
        #expect(astra.resolvedID == "gpt-6.3-astra")
        #expect(astra.effortLevels == ["low", "medium", "high", "xhigh", "max", "ultra", "persistent"])
        #expect(astra.isRecommended)
        #expect(astra.defaultEffort == "low")
        let luna = try #require(catalog.current.last)
        #expect(!luna.isRecommended && luna.defaultEffort == "medium")
    }

    @Test func fastFromServiceTiers() throws {
        let catalog = CodexCatalog.catalog(models: try MapperHarness.result("codex-model-list", line: 5), skills: nil)
        let all = catalog.current + catalog.more
        #expect(all.allSatisfy { $0.supportsFast })

        let plain: JSONValue = ["data": [
            ["id": "gpt-9-nova", "model": "gpt-9-nova", "displayName": "GPT-9-Nova", "hidden": false,
             "serviceTiers": [], "supportedReasoningEfforts": "not-a-list"],
        ]]
        let model = try #require(CodexCatalog.catalog(models: plain, skills: nil).current.first)
        #expect(!model.supportsFast)
        #expect(model.effortLevels.isEmpty)
    }

    @Test func skillsBecomeCommands() throws {
        let skills = try MapperHarness.result("codex-skills", line: 5)
        let catalog = CodexCatalog.catalog(models: .array([]), skills: skills)
        let byName = Dictionary(uniqueKeysWithValues: catalog.commands.map { ($0.name, $0) })
        #expect(byName["echo-word"]?.group == .skill)
        #expect(byName["create-statusline"]?.group == .skill)
        #expect(byName["documents:documents"]?.group == .plugin)
        #expect(byName["plan:plan"]?.group == .plugin)
        #expect(byName["echo-word"]?.summary == "Scratch skill for a capture test. Use only when explicitly invoked.")
        #expect(byName["echo-word"]?.action == nil)
        #expect(catalog.commands.count == CodexCatalog.commandTable.count + 10)

        let found = CodexCatalog.skills(from: skills)
        #expect(found.first?.name == "echo-word")
        #expect(found.first?.path.hasSuffix("/.codex/skills/echo-word/SKILL.md") == true)
    }

    @Test func disabledSkillsAreLeftOut() {
        let skills: JSONValue = ["data": [["cwd": "/x", "skills": [
            ["name": "on", "description": "On", "path": "/a", "enabled": true],
            ["name": "off", "description": "Off", "path": "/b", "enabled": false],
            ["name": "model", "description": "Shadows a Shuttle command", "path": "/c", "enabled": true],
            ["name": "clear", "description": "Shadows an alias", "path": "/d", "enabled": true],
        ]]]]
        let names = CodexCatalog.catalog(models: .array([]), skills: skills).commands.map(\.name)
        #expect(names.contains("on") && !names.contains("off"))
        #expect(names.filter { $0 == "model" }.count == 1 && !names.contains("clear"))
    }

    /// Return takes the first match, and `new` also matches by its alias `clear`.
    @Test func theFirstCommandMatchingCIsCompact() {
        let first = CodexCatalog.commandTable.first { ([$0.name] + $0.aliases).contains { $0.hasPrefix("c") } }
        #expect(first?.name == "compact")
    }

    @Test func commandTableMapsShuttleActionsAndMethods() {
        let table = Dictionary(uniqueKeysWithValues: CodexCatalog.commandTable.map { ($0.name, $0) })
        #expect(table["model"]?.action == .chooseModel)
        #expect(table["fast"]?.action == .toggleFast)
        #expect(table["permissions"]?.action == .openPermissionModes)
        #expect(table["new"]?.action == .newSession)
        #expect(table["new"]?.aliases == ["clear"])
        #expect(table["add-dir"]?.action == .addFolder)
        #expect(table["btw"]?.action == .openSideChat)
        #expect(table["compact"]?.summary == "Summarize the conversation to free context")
        #expect(table["review"]?.summary == "Review the current changes")
        #expect(table["compact"]?.action == nil && table["review"]?.action == nil)
        #expect(CodexCatalog.commandTable.allSatisfy { $0.group == .command })
    }

    @Test func modesComeFromProfilesAndCollaborationModes() throws {
        let profiles = try MapperHarness.result("codex-permission-profiles-and-modes", line: 6)
        let modes = try MapperHarness.result("codex-permission-profiles-and-modes", line: 8)
        let catalog = CodexCatalog.catalog(models: .array([]), skills: nil, profiles: profiles,
                                           collaborationModes: modes)
        #expect(catalog.permissionModes.map(\.id) == ["read-only", "workspace", "auto-review", "full-access", "plan"])
        #expect(CodexCatalog.catalog(models: .array([]), skills: nil).permissionModes.count == 5)
        let online = CodexCatalog.catalog(models: .array([]), skills: nil, workspaceDefaults: ["network_access": true])
        #expect(online.permissionModes[1].summary.contains("uses the internet"))
    }
}
