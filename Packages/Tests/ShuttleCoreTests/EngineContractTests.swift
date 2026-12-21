import Foundation
import Testing
@testable import ShuttleCore

struct EngineContractTests {
    private static let readOnly = PermissionModeOption(id: "read-only", name: "Read only", summary: "Reads files")
    private static let workspace = PermissionModeOption(id: "workspace", name: "Workspace", summary: "Edits files")

    private static func roundTrip<Value: Codable>(_ value: Value) throws -> Value {
        try JSONDecoder().decode(Value.self, from: JSONEncoder().encode(value))
    }

    @Test func catalogModesFallBackToDescriptor() {
        let reportsNone = EngineCatalog(current: [], more: [], commands: [])
        #expect(reportsNone.modes(fallback: [Self.readOnly]) == [Self.readOnly])

        let reportsOwn = EngineCatalog(current: [], more: [], commands: [], permissionModes: [Self.workspace])
        #expect(reportsOwn.modes(fallback: [Self.readOnly]) == [Self.workspace])
    }

    @Test func taskOutputConversationRoundTrips() throws {
        let outputs: [TaskOutput] = [
            .conversation("01a2b3c4-d5e6-7f80-9a1b-2c3d4e5f6a7b"),
            .log(URL(filePath: "/tmp/task.output")),
            .transcript(URL(filePath: "/tmp/agent.jsonl")),
        ]
        for output in outputs {
            #expect(try Self.roundTrip(output) == output)
        }
    }

    @Test func slashCommandGroupRoundTripsThroughStore() throws {
        let command = SlashCommand(name: "superpowers:brainstorm", summary: "Brainstorm", argumentHint: nil,
                                   aliases: [], isAvailable: true, group: .plugin)
        #expect(try Self.roundTrip(StoredCommand(command)).command.group == .plugin)

        let savedBefore = Data(#"{"name":"review","summary":"Review","aliases":[],"isAvailable":true}"#.utf8)
        #expect(try JSONDecoder().decode(StoredCommand.self, from: savedBefore).command.group == nil)

        let unknown = Data(#"{"name":"review","summary":"Review","group":"macro"}"#.utf8)
        #expect(try JSONDecoder().decode(StoredCommand.self, from: unknown).command.group == nil)
    }

    @Test func modelDefaultEffortRoundTripsThroughStore() throws {
        let model = ModelOption(id: "gpt-6.3-astra", displayName: "GPT-6.3 Astra", summary: nil,
                                resolvedID: "gpt-6.3-astra", effortLevels: ["low", "medium", "high"],
                                supportsFast: true, isRecommended: true, defaultEffort: "medium")
        #expect(try Self.roundTrip(StoredModel(model)).option == model)

        let savedBefore = Data(#"{"id":"opus","effortLevels":["low","high"]}"#.utf8)
        #expect(try JSONDecoder().decode(StoredModel.self, from: savedBefore).option.defaultEffort == nil)
    }

    @Test func capabilityDefaultsKeepTodaysBehavior() {
        let capabilities = EngineCapabilities(acceptsInputMidTurn: false, canInterrupt: false, canStopTasks: false,
                                              changesModelInPlace: false, changesEffortInPlace: false,
                                              canUndoFiles: false, permissionModes: [], supportsFastMode: false,
                                              attachmentKinds: [], addsFoldersInPlace: false)
        #expect(capabilities.reportsBackgroundTasks == true)
        #expect(capabilities.reportsPlanUsage == true)
        #expect(capabilities.assignsSessionIDs == false)
    }

    @Test func descriptorDeletedHistoryNoteDefaultsToTrash() {
        let capabilities = EngineCapabilities(acceptsInputMidTurn: false, canInterrupt: false, canStopTasks: false,
                                              changesModelInPlace: false, changesEffortInPlace: false,
                                              canUndoFiles: false, permissionModes: [], supportsFastMode: false,
                                              attachmentKinds: [], addsFoldersInPlace: false)
        let descriptor = EngineDescriptor(id: EngineID(rawValue: "fake"), displayName: "Fake", cliName: "fake",
                                          capabilities: capabilities, bundledCatalog: .empty)
        #expect(descriptor.deletedHistoryNote == "Its history moves to the Trash.")
    }

    @Test func contextFractionIsClamped() {
        #expect(ContextUsage(usedTokens: 38_215, windowTokens: 1_000_000).fraction == 0.038215)
        #expect(ContextUsage(usedTokens: 300, windowTokens: 200).fraction == 1)
        #expect(ContextUsage(usedTokens: -5, windowTokens: 200).fraction == 0)
        #expect(ContextUsage(usedTokens: 300, windowTokens: 0).fraction == 0)
    }

    @Test func contextUsageRoundTrips() throws {
        let breakdown = ContextBreakdown(
            categories: [
                ContextBreakdown.Category(id: "messages", name: "Messages", tokens: 12_000, kind: .used),
                ContextBreakdown.Category(id: "tools", name: "Tools (deferred)", tokens: 9_000, kind: .deferred),
                ContextBreakdown.Category(id: "buffer", name: "Buffer", tokens: 33_000, kind: .buffer),
                ContextBreakdown.Category(id: "free", name: "Free space", tokens: 146_000, kind: .free),
            ],
            lists: [ContextBreakdown.ItemList(id: "memory", title: "Memory files", items: [
                ContextBreakdown.Item(name: "/tmp/NOTES.md", detail: "Project", tokens: 400),
                ContextBreakdown.Item(name: "/tmp/OTHER.md", detail: nil, tokens: 90),
            ])])
        let usage = ContextUsage(usedTokens: 21_000, windowTokens: 200_000, autoCompactTokens: 167_000,
                                 breakdown: breakdown)
        #expect(try Self.roundTrip(usage) == usage)

        let totalsOnly = ContextUsage(usedTokens: 1, windowTokens: 2)
        #expect(totalsOnly.autoCompactTokens == nil)
        #expect(totalsOnly.breakdown == nil)
        #expect(try Self.roundTrip(totalsOnly) == totalsOnly)
    }

    @Test func engineAnswersDefaultToNil() async throws {
        let engine: any AgentEngine = SuspendFakeEngine()
        #expect(await engine.advisory() == nil)
        #expect(await engine.resumeSettings(of: "s1", in: suspendFolder) == nil)
        #expect(try await engine.sessions(in: suspendFolder).isEmpty)
        #expect(engine.modeOption(for: "ask") == nil)
    }
}
