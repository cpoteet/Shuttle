import Foundation
import ShuttleCore
import Testing

@Suite struct AppControlTests {
    private struct Engine: AgentEngine {
        let descriptor = EngineDescriptor(
            id: EngineID(rawValue: "plain"), displayName: "Plain", cliName: "plain",
            capabilities: EngineCapabilities(acceptsInputMidTurn: false, canInterrupt: false, canStopTasks: false,
                                             changesModelInPlace: false, changesEffortInPlace: false,
                                             permissionModes: [], supportsFastMode: false, attachmentKinds: [],
                                             addsFoldersInPlace: false),
            bundledCatalog: EngineCatalog(current: [], more: [], commands: []))

        struct Unused: Error {}
        func availability() async -> EngineAvailability { .missing(cliName: "plain") }
        func open(_ request: SessionRequest) async throws -> any LiveSession { throw Unused() }
        func sessions(in folders: [URL]) async throws -> [SessionSummary] { [] }
        func history(of sessionID: String, in folder: URL) async throws -> [HistoryEntry] { [] }
        func deleteSession(_ sessionID: String, in folder: URL) async throws {}
        func historyDirectories(for folder: URL) -> [URL] { [] }
        func transcript(_ output: TaskOutput) async throws -> [HistoryEntry] { [] }
        func catalog(in folder: URL) async throws -> EngineCatalog { descriptor.bundledCatalog }
    }

    @Test func anEngineWithoutItSaysNothing() async {
        #expect(await Engine().appControlState() == nil)
        #expect(!SessionRequest(folder: URL(fileURLWithPath: "/tmp")).usesMacApps)
    }
}
