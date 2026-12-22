import Foundation
import Testing
@testable import ShuttleCore

struct CatalogTests {
    private static func option(_ id: String, resolvedID: String?) -> ModelOption {
        ModelOption(id: id, displayName: id, summary: nil, resolvedID: resolvedID, effortLevels: [],
                    supportsFast: false, isRecommended: false)
    }

    private static let catalog = EngineCatalog(
        current: [option("opus", resolvedID: "claude-opus-5-5"), option("sonnet", resolvedID: "claude-sonnet-5-5")],
        more: [option("claude-opus-4-8", resolvedID: "claude-opus-4-8")],
        commands: [])

    @Test func modelMatchingUsesResolvedID() {
        #expect(Self.catalog.model(matching: "claude-opus-5-5")?.id == "opus")
    }

    @Test func modelMatchingFallsBackToID() {
        #expect(Self.catalog.model(matching: "claude-opus-4-8")?.id == "claude-opus-4-8")
        #expect(Self.catalog.model(matching: "sonnet")?.id == "sonnet")
    }

    @Test func modelMatchingAcceptsASuffixedID() {
        #expect(Self.catalog.model(matching: "claude-sonnet-5-5[1m]")?.id == "sonnet")
    }

    @Test func modelMatchingNeverTakesALongerID() {
        #expect(Self.catalog.model(matching: "claude-opus-5") == nil)
        #expect(Self.catalog.model(matching: nil) == nil)
        #expect(Self.catalog.model(matching: "") == nil)
    }

    @Test func modelMatchingNeedsABoundaryAfterTheResolvedID() {
        let older = EngineCatalog(current: [], more: [Self.option("claude-opus-5", resolvedID: "claude-opus-5")], commands: [])
        #expect(older.model(matching: "claude-opus-5-5") == nil)
        #expect(older.model(matching: "claude-opus-55") == nil)
        #expect(older.model(matching: "claude-opus-5[1m]")?.id == "claude-opus-5")
        #expect(Self.catalog.model(matching: "claude-opus-4-8-20260101") == nil)
    }

    @Test func withoutFolderCommandsLeavesOutOnlyAddingFolders() {
        func command(_ name: String, _ action: CommandAction?, isAvailable: Bool = true) -> SlashCommand {
            SlashCommand(name: name, summary: "", argumentHint: nil, aliases: [], isAvailable: isAvailable,
                         action: action)
        }
        let kept = [command("clear", .newSession), command("compact", nil), command("memory", nil, isAvailable: false)]
        let modes = [PermissionModeOption(id: "ask", name: "Ask", summary: "")]
        let catalog = EngineCatalog(current: Self.catalog.current, more: Self.catalog.more,
                                    commands: [command("add-dir", .addFolder)] + kept
                                        + [command("folder", .addFolder, isAvailable: false)],
                                    permissionModes: modes)
        #expect(catalog.withoutFolderCommands == EngineCatalog(current: Self.catalog.current, more: Self.catalog.more,
                                                               commands: kept, permissionModes: modes))
    }

    private static func levelled(_ id: String, _ levels: [String]) -> ModelOption {
        ModelOption(id: id, displayName: id, summary: nil, resolvedID: "resolved-" + id, effortLevels: levels,
                    supportsFast: false, isRecommended: false)
    }

    @Test func effortLevelsOfAModel() {
        let catalog = EngineCatalog(current: [Self.levelled("a", ["low", "high"])],
                                    more: [Self.levelled("b", ["medium"])], commands: [])
        #expect(catalog.effortLevels(forModel: "a") == ["low", "high"])
        #expect(catalog.effortLevels(forModel: "resolved-b") == ["medium"])
    }

    @Test func effortLevelsSharedByEveryCurrentModel() {
        let catalog = EngineCatalog(current: [Self.levelled("a", ["low", "medium", "high", "max"]),
                                              Self.levelled("b", ["max", "high", "low"])],
                                    more: [Self.levelled("c", ["high"])], commands: [])
        #expect(catalog.effortLevels(forModel: nil) == ["low", "high", "max"])

        let oneWithout = EngineCatalog(current: [Self.levelled("a", ["low"]), Self.levelled("b", [])], more: [],
                                       commands: [])
        #expect(oneWithout.effortLevels(forModel: nil) == [])
        #expect(EngineCatalog.empty.effortLevels(forModel: nil) == [])
    }

    @Test func effortLevelsOfAnUnknownModelAreEmpty() {
        let catalog = EngineCatalog(current: [Self.levelled("a", ["low", "high"])], more: [], commands: [])
        #expect(catalog.effortLevels(forModel: "gone") == [])
    }
}
