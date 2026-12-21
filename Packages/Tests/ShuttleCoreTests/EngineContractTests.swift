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
}
