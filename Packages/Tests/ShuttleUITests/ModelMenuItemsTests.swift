import ShuttleCore
import Testing
@testable import ClaudeEngine
@testable import ShuttleUI

@MainActor
struct ModelMenuItemsTests {
    private static let bundled = ClaudeEngine().descriptor.bundledCatalog
    private static let claude = ModelGroup(title: "Claude", models: bundled.current)
    private static let openAI = ModelGroup(title: "OpenAI", models: ["astra", "sol", "terra", "luna"].map {
        ModelOption(id: $0, displayName: $0.capitalized, summary: nil, resolvedID: nil, effortLevels: [],
                    supportsFast: false, isRecommended: false)
    })

    private static func option(_ id: String, resolvedID: String? = nil) -> ModelOption {
        ModelOption(id: id, displayName: id, summary: nil, resolvedID: resolvedID, effortLevels: ["low", "high"],
                    supportsFast: false, isRecommended: false)
    }

    @Test func bundledCurrentModelsAreKeyedOneToFour() {
        let items = ModelMenuItems(groups: [Self.claude], current: "opus", lockedTo: nil)
        #expect(items.rows.map(\.model.displayName) == ["Opus 5.5", "Fable 5.2", "Sonnet 5.5", "Haiku 5.5"])
        #expect(items.rows.map(\.key) == [1, 2, 3, 4])
        #expect(items.rows.allSatisfy { $0.group == "Claude" })
        #expect(items.rows.filter(\.isCurrent).map(\.model.id) == ["opus"])
    }

    @Test func currentRowComesFromTheReportedID() {
        let items = ModelMenuItems(groups: [Self.claude], current: "claude-sonnet-5-5", lockedTo: nil)
        #expect(items.rows.filter(\.isCurrent).map(\.model.displayName) == ["Sonnet 5.5"])
        #expect(items.currentModel?.id == "sonnet")

        let extended = ModelMenuItems(groups: [Self.claude], current: "claude-sonnet-5-5[1m]", lockedTo: nil)
        #expect(extended.currentModel?.id == "sonnet")
    }

    @Test func keysRunAcrossGroupsInRowOrder() {
        let items = ModelMenuItems(groups: [Self.claude, Self.openAI], current: "opus", lockedTo: nil)
        #expect(items.rows.map(\.key) == [1, 2, 3, 4, 5, 6, 7, 8])
        #expect(items.row(forKey: 5)?.model.id == "astra")
        #expect(items.row(forKey: 5)?.group == "OpenAI")
        #expect(items.sections.map(\.title) == ["Claude", "OpenAI"])
        #expect(items.sections.map(\.rows.count) == [4, 4])
    }

    @Test func lockedSessionShowsOnlyItsGroup() {
        let items = ModelMenuItems(groups: [Self.claude, Self.openAI], current: "sol", lockedTo: "OpenAI")
        #expect(items.sections.map(\.title) == ["OpenAI"])
        #expect(items.rows.map(\.model.id) == ["astra", "sol", "terra", "luna"])
        #expect(items.rows.map(\.key) == [1, 2, 3, 4])
        #expect(items.rows.filter(\.isCurrent).map(\.model.id) == ["sol"])
    }

    @Test func lockingAlsoFiltersMoreModels() {
        let more = [ModelGroup(title: "Claude", models: [Self.option("claude-opus-4-8")]),
                    ModelGroup(title: "OpenAI", models: [Self.option("gpt-5")])]
        let open = ModelMenuItems(groups: [Self.claude, Self.openAI], more: more, current: nil, lockedTo: nil)
        #expect(open.more.map(\.id) == ["claude-opus-4-8", "gpt-5"])
        let locked = ModelMenuItems(groups: [Self.claude, Self.openAI], more: more, current: nil, lockedTo: "Claude")
        #expect(locked.more.map(\.id) == ["claude-opus-4-8"])
    }

    @Test func aGroupOfTwelveKeysOnlyTheFirstNine() {
        let group = ModelGroup(title: "Claude", models: (1...12).map { Self.option("m\($0)") })
        let items = ModelMenuItems(groups: [group], current: nil, lockedTo: nil)
        #expect(items.rows.count == 12)
        #expect(items.rows.map(\.key) == [1, 2, 3, 4, 5, 6, 7, 8, 9, nil, nil, nil])
        #expect(items.row(forKey: 9)?.model.id == "m9")
        #expect(items.row(forKey: 10) == nil)
    }

    @Test func keyZeroPicksNothing() {
        let items = ModelMenuItems(groups: [Self.claude], current: nil, lockedTo: nil)
        #expect(items.row(forKey: 0) == nil)
        #expect(items.row(forKey: -1) == nil)
        #expect(items.row(forKey: 5) == nil)
    }

    @Test func withNoReportTheRecommendedModelIsCurrent() {
        let items = ModelMenuItems(groups: [Self.claude], current: nil, lockedTo: nil)
        #expect(items.currentModel?.id == "opus")
        #expect(items.rows.filter(\.isCurrent).map(\.model.id) == ["opus"])
    }

    @Test func anUnknownModelChecksNoRowAndKeepsItsName() {
        let items = ModelMenuItems(groups: [Self.claude], current: "claude-mystery-1", lockedTo: nil)
        #expect(items.currentModel == nil)
        #expect(items.rows.allSatisfy { !$0.isCurrent })
        #expect(items.chipTitle(effort: "high", fastMode: false) == "claude-mystery-1 · High")
    }

    @Test func aCurrentModelUnderMoreChecksNoRow() {
        let more = [ModelGroup(title: "Claude", models: [Self.option("claude-opus-4-8", resolvedID: "claude-opus-4-8")])]
        let items = ModelMenuItems(groups: [Self.claude], more: more, current: "claude-opus-4-8", lockedTo: nil)
        #expect(items.currentModel?.id == "claude-opus-4-8")
        #expect(items.rows.allSatisfy { !$0.isCurrent })
    }

    @Test func chipReadsNameEffortAndFast() {
        let items = ModelMenuItems(groups: [Self.claude], current: "claude-opus-5-5", lockedTo: nil)
        #expect(items.chipTitle(effort: "high", fastMode: false) == "Opus 5.5 · High")
        #expect(items.chipTitle(effort: "high", fastMode: true) == "Opus 5.5 · High · Fast")
        #expect(items.chipTitle(effort: nil, fastMode: false) == "Opus 5.5")
        #expect(items.chipTitle(effort: "", fastMode: nil) == "Opus 5.5")
        #expect(items.chipTitle(effort: nil, fastMode: true) == "Opus 5.5 · Fast")
        #expect(ModelMenuItems.levelName("xhigh") == "Xhigh")
    }

    @Test func digitKeysWithoutModifiersAreModelKeys() {
        #expect(MenuKeyPress(characters: "3", modifiers: []).digit == 3)
        #expect(MenuKeyPress(characters: "3", modifiers: [.numericPad]).digit == 3)
        #expect(MenuKeyPress(characters: "3", modifiers: [.command]).digit == nil)
        #expect(MenuKeyPress(characters: "3", modifiers: [.option]).digit == nil)
        #expect(MenuKeyPress(characters: "0", modifiers: []).digit == 0)
        #expect(MenuKeyPress(characters: "a", modifiers: []).digit == nil)
        #expect(MenuKeyPress(characters: "12", modifiers: []).digit == nil)
    }
}
