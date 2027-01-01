import ShuttleCore
import Testing
@testable import ClaudeEngine
@testable import ShuttleUI

@MainActor
struct ModelMenuItemsTests {
    private static let bundled = ReportedClaudeCatalog.catalog
    private static let other = EngineID(rawValue: "other")
    private static let claude = ModelGroup(engine: .claude, title: "Claude", current: bundled.current)
    private static let openAI = ModelGroup(engine: other, title: "OpenAI",
                                           current: ["astra", "sol", "terra", "luna"].map { option($0) })

    private static func option(_ id: String, resolvedID: String? = nil) -> ModelOption {
        ModelOption(id: id, displayName: id, summary: nil, resolvedID: resolvedID, effortLevels: ["low", "high"],
                    supportsFast: false, isRecommended: false)
    }

    @Test func bundledCurrentModelsAreKeyedOneToFour() {
        let items = ModelMenuItems(groups: [Self.claude], current: "opus", engine: .claude, isLocked: false)
        #expect(items.rows.map(\.model.displayName) == ["Opus 5.5", "Fable 5.2", "Sonnet 5.5", "Haiku 5.5"])
        #expect(items.rows.map(\.key) == [1, 2, 3, 4])
        #expect(items.rows.allSatisfy { $0.engine == .claude })
        #expect(items.rows.filter(\.isCurrent).map(\.model.id) == ["opus"])
    }

    @Test func theMenuHasOnlyAgentsThatWorkAndTheSessionsOwn() async {
        let setup = await SetupWorkspace(.ready, .signedOut)
        let (one, two) = (EngineID(rawValue: "one"), EngineID(rawValue: "two"))
        #expect(setup.workspace.menuEngines(for: one).map(\.id) == [one])
        #expect(setup.workspace.menuEngines(for: two).map(\.id) == [one, two])
    }

    @Test func currentRowComesFromTheReportedID() {
        let items = ModelMenuItems(groups: [Self.claude], current: "claude-sonnet-5-5", engine: .claude,
                                   isLocked: false)
        #expect(items.rows.filter(\.isCurrent).map(\.model.displayName) == ["Sonnet 5.5"])
        #expect(items.currentModel?.id == "sonnet")

        let extended = ModelMenuItems(groups: [Self.claude], current: "claude-sonnet-5-5[1m]", engine: .claude,
                                   isLocked: false)
        #expect(extended.currentModel?.id == "sonnet")
    }

    @Test func keysRunAcrossGroupsInRowOrder() {
        let items = ModelMenuItems(groups: [Self.claude, Self.openAI], current: "opus", engine: .claude,
                                   isLocked: false)
        #expect(items.rows.map(\.key) == [1, 2, 3, 4, 5, 6, 7, 8])
        #expect(items.row(forKey: 5)?.model.id == "astra")
        #expect(items.row(forKey: 5)?.engine == Self.other)
        #expect(items.sections.map(\.title) == ["Claude", "OpenAI"])
        #expect(items.sections.map(\.rows.count) == [4, 4])
    }

    @Test func twoGroupsWhenEmpty() {
        let items = ModelMenuItems(groups: [Self.claude, Self.openAI], current: nil, engine: Self.other,
                                   isLocked: false)
        #expect(items.sections.map(\.title) == ["Claude", "OpenAI"])
        #expect(items.sections.map(\.rows.count) == [4, 4])
        #expect(items.rows.allSatisfy { !$0.isCurrent })
    }

    @Test func otherEngineRowCarriesItsEngine() {
        let groups = [ModelGroup(engine: .claude, title: "Claude", current: Self.bundled.current,
                                 more: [Self.option("old")]),
                      ModelGroup(engine: Self.other, title: "OpenAI", current: Self.openAI.current,
                                 more: [Self.option("old")])]
        let items = ModelMenuItems(groups: groups, current: "opus", engine: .claude, isLocked: false)
        #expect(items.row(forKey: 1)?.engine == .claude)
        #expect(items.row(forKey: 5)?.engine == Self.other)
        #expect(items.more.map(\.engine) == [.claude, Self.other])
        #expect(Set(items.more.map(\.id)).count == 2)
    }

    @Test func theCurrentModelIsMatchedInTheSessionsEngineOnly() {
        let groups = [ModelGroup(engine: .claude, title: "Claude", current: [Self.option("shared")]),
                      ModelGroup(engine: Self.other, title: "OpenAI", current: [Self.option("shared")])]
        let items = ModelMenuItems(groups: groups, current: "shared", engine: Self.other, isLocked: false)
        #expect(items.rows.filter(\.isCurrent).map(\.engine) == [Self.other])

        let elsewhere = ModelMenuItems(groups: [Self.claude, Self.openAI], current: "sol", engine: .claude,
                                       isLocked: false)
        #expect(elsewhere.currentModel == nil)
        #expect(elsewhere.rows.allSatisfy { !$0.isCurrent })
    }

    @Test func onlyTheSessionsEngineShowsAGroupWithoutModels() {
        let claude = ModelGroup(engine: .claude, title: "Claude", current: [])
        let other = ModelGroup(engine: Self.other, title: "OpenAI", current: [])
        let items = ModelMenuItems(groups: [claude, other], current: nil, engine: .claude, isLocked: false)
        #expect(items.sections.map(\.title) == ["Claude"])
        #expect(items.rows.isEmpty)
    }

    @Test func lockedAfterFirstMessage() {
        let items = ModelMenuItems(groups: [Self.claude, Self.openAI], current: "sol", engine: Self.other,
                                   isLocked: true)
        #expect(items.sections.map(\.title) == ["OpenAI"])
        #expect(items.rows.map(\.model.id) == ["astra", "sol", "terra", "luna"])
        #expect(items.rows.map(\.key) == [1, 2, 3, 4])
        #expect(items.rows.filter(\.isCurrent).map(\.model.id) == ["sol"])
    }

    @Test func lockingAlsoFiltersMoreModels() {
        let groups = [ModelGroup(engine: .claude, title: "Claude", current: Self.bundled.current,
                                 more: [Self.option("claude-opus-4-8")]),
                      ModelGroup(engine: Self.other, title: "OpenAI", current: [], more: [Self.option("gpt-5")])]
        let open = ModelMenuItems(groups: groups, current: nil, engine: .claude, isLocked: false)
        #expect(open.more.map(\.model.id) == ["claude-opus-4-8", "gpt-5"])
        let locked = ModelMenuItems(groups: groups, current: nil, engine: .claude, isLocked: true)
        #expect(locked.more.map(\.model.id) == ["claude-opus-4-8"])
    }

    @Test func aGroupOfTwelveKeysOnlyTheFirstNine() {
        let group = ModelGroup(engine: .claude, title: "Claude", current: (1...12).map { Self.option("m\($0)") })
        let items = ModelMenuItems(groups: [group], current: nil, engine: .claude, isLocked: false)
        #expect(items.rows.count == 12)
        #expect(items.rows.map(\.key) == [1, 2, 3, 4, 5, 6, 7, 8, 9, nil, nil, nil])
        #expect(items.row(forKey: 9)?.model.id == "m9")
        #expect(items.row(forKey: 10) == nil)
    }

    @Test func keyZeroPicksNothing() {
        let items = ModelMenuItems(groups: [Self.claude], current: nil, engine: .claude, isLocked: false)
        #expect(items.row(forKey: 0) == nil)
        #expect(items.row(forKey: -1) == nil)
        #expect(items.row(forKey: 5) == nil)
    }

    @Test func noRecommendedFallback() {
        let items = ModelMenuItems(groups: [Self.claude], current: nil, engine: .claude, isLocked: false)
        #expect(items.rows.contains { $0.model.isRecommended })
        #expect(items.currentModel == nil)
        #expect(items.rows.allSatisfy { !$0.isCurrent })
        #expect(items.chipTitle(effort: nil, fastMode: nil) == "Model")
    }

    @Test func anUnknownModelChecksNoRowAndKeepsItsName() {
        let items = ModelMenuItems(groups: [Self.claude], current: "claude-mystery-1", engine: .claude, isLocked: false)
        #expect(items.currentModel == nil)
        #expect(items.rows.allSatisfy { !$0.isCurrent })
        #expect(items.chipTitle(effort: "high", fastMode: false) == "claude-mystery-1 · High")
    }

    @Test func aCurrentModelUnderMoreChecksNoRow() {
        let group = ModelGroup(engine: .claude, title: "Claude", current: Self.bundled.current,
                               more: [Self.option("claude-opus-4-8", resolvedID: "claude-opus-4-8")])
        let items = ModelMenuItems(groups: [group], current: "claude-opus-4-8", engine: .claude, isLocked: false)
        #expect(items.currentModel?.id == "claude-opus-4-8")
        #expect(items.rows.allSatisfy { !$0.isCurrent })
        #expect(items.more.map(\.isCurrent) == [true])
    }

    @Test func chipReadsNameEffortAndFast() {
        let items = ModelMenuItems(groups: [Self.claude], current: "claude-opus-5-5", engine: .claude, isLocked: false)
        #expect(items.chipTitle(effort: "high", fastMode: false) == "Opus 5.5 · High")
        #expect(items.chipTitle(effort: "high", fastMode: true) == "Opus 5.5 · High · Fast")
        #expect(items.chipTitle(effort: nil, fastMode: false) == "Opus 5.5")
        #expect(items.chipTitle(effort: "", fastMode: nil) == "Opus 5.5")
        #expect(items.chipTitle(effort: nil, fastMode: true) == "Opus 5.5 · Fast")
        #expect(ModelMenuItems.levelName("xhigh") == "Extra high")
    }

    @Test func digitKeysWithoutModifiersAreModelKeys() {
        #expect(MenuKeyPress(characters: "3", modifiers: []).digit == 3)
        #expect(MenuKeyPress(characters: "3", modifiers: [.numericPad]).digit == 3)
        #expect(MenuKeyPress(characters: "3", modifiers: [.command]).digit == nil)
        #expect(MenuKeyPress(characters: "3", modifiers: [.option]).digit == nil)
        #expect(MenuKeyPress(characters: "0", modifiers: []).digit == 0)
        #expect(MenuKeyPress(characters: "a", modifiers: []).digit == nil)
        #expect(MenuKeyPress(characters: "12", modifiers: []).digit == nil)
        #expect(MenuKeyPress(characters: "3", modifiers: [], isRepeat: true).digit == nil)
    }
}
