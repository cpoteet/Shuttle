import AppKit
import ShuttleCore
import SwiftUI
import Testing
@testable import ShuttleUI

/// Part of the other menu tests, so that they take turns: the app has one open menu at a time.
extension ComposerMenuTests {
    /// The + menu's MCP servers in a window, on a workspace whose agent lists three and never opens.
    @MainActor @Suite(.serialized)
    struct ToolServersMenuTests {
        private struct ListingEngine: AgentEngine {
            let descriptor: EngineDescriptor

            init(canBeGivenMacApps: Bool = true) {
                descriptor = EngineDescriptor(
                    id: EngineID(rawValue: "lists"), displayName: "Lists", cliName: "lists",
                    capabilities: EngineCapabilities(acceptsInputMidTurn: false, canInterrupt: false,
                                                     canStopTasks: false, changesModelInPlace: false, changesEffortInPlace: false,
                                                     permissionModes: [], supportsFastMode: false, attachmentKinds: [],
                                                     addsFoldersInPlace: false, canBeGivenMacApps: canBeGivenMacApps),
                    bundledCatalog: .empty)
            }

            func availability() async -> EngineAvailability { .missing(cliName: "lists") }
            func open(_ request: SessionRequest) async throws -> any LiveSession { throw ToolServersUnknown() }
            func sessions(in folders: [URL]) async throws -> [SessionSummary] {
                [SessionSummary(id: "saved", engine: descriptor.id, folder: folders[0], title: "Saved",
                                updatedAt: .now)]
            }
            func history(of sessionID: String, in folder: URL) async throws -> [HistoryEntry] { [] }
            func deleteSession(_ sessionID: String, in folder: URL) async throws {}
            func historyDirectories(for folder: URL) -> [URL] { [] }
            func transcript(_ output: TaskOutput) async throws -> [HistoryEntry] { [] }
            func catalog(in folder: URL) async throws -> EngineCatalog { .empty }
            func toolServers(in folder: URL) async throws -> ToolServerList {
                ToolServerList(servers: [
                    ToolServer(id: "own", name: "Own", source: .user, toolCount: 2, startsOn: true),
                    ToolServer(id: "mail", name: "Mail", source: .account, toolCount: 9, startsOn: false),
                    ToolServer(id: "fixed", name: "Fixed", source: .plugin, startsOn: true, canSwitch: false),
                ])
            }
        }

        @Observable final class MenuState { var menu: ComposerMenu? }

        private struct Host: View {
            @Bindable var state: MenuState
            let source: ToolServersSource

            var body: some View {
                VStack {
                    Spacer()
                    PlusMenu(menu: $state.menu, commands: [], toolServers: source, onAddFiles: {}, onAddFolder: {},
                             onPickCommand: { _ in })
                }
                .frame(width: 700, height: 500)
            }
        }

        private static func press(_ character: Int, _ code: UInt16, in window: NSWindow) -> Bool {
            let text = String(UnicodeScalar(character).map(Character.init) ?? " ")
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                               windowNumber: window.windowNumber, context: nil, characters: text,
                                               charactersIgnoringModifiers: text, isARepeat: false, keyCode: code) else {
                return false
            }
            return MenuPanelController.handle(event)
        }

        private func wait(until condition: () -> Bool) async {
            for _ in 0..<300 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
        }

        @Test(arguments: [true, false])
        func theMacAppsAreAChoiceOnlyForAnAgentThatNeedsIt(canBeGiven: Bool) async throws {
            let storage = FileManager.default.temporaryDirectory.appending(path: "ShuttleAppsMenu-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: storage) }
            let engine = ListingEngine(canBeGivenMacApps: canBeGiven)
            let workspace = Workspace(engines: [engine], storage: storage)
            let project = workspace.addProject(storage)
            await workspace.refresh()
            let ref = SessionRef(engine: engine.descriptor.id, sessionID: "saved", projectID: project.id)
            let controller = await workspace.controller(for: ref)
            let source = ToolServersSource(workspace: workspace, ref: ref, controller: controller)
            let apps = MacAppsState()
            #expect(apps.choice(of: source) == (canBeGiven ? MacAppsChoice(state: nil, isOn: false) : nil))
            apps.toggle(source)
            if canBeGiven { await wait { controller.model.usesMacApps } } else { await Task.yield() }
            #expect(controller.model.usesMacApps == canBeGiven)
        }

        @Test(.timeLimit(.minutes(1)))
        func theKeysTurnServersOnAndOffAndTheMenuStays() async throws {
            let storage = FileManager.default.temporaryDirectory.appending(path: "ShuttleServersMenu-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: storage) }
            let engine = ListingEngine()
            let workspace = Workspace(engines: [engine], storage: storage)
            let project = workspace.addProject(storage)
            await workspace.refresh()
            let ref = SessionRef(engine: engine.descriptor.id, sessionID: "saved", projectID: project.id)
            let controller = await workspace.controller(for: ref)
            let state = MenuState()
            let source = ToolServersSource(workspace: workspace, ref: ref, controller: controller)
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 700, height: 500), styleMask: [.titled],
                                  backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: Host(state: state, source: source))
            window.orderFrontRegardless()
            defer { window.close() }

            #expect(workspace.toolServers(of: ref.engine, in: storage) == nil, "read before anyone looked")
            state.menu = .plus(.toolServers)
            await wait { workspace.toolServers(of: ref.engine, in: storage) != nil }
            await wait { (window.childWindows?.first?.frame.width ?? 0) > 500 }
            let panel = try #require(window.childWindows?.first)
            #expect(panel.frame.width == 252 + 6 + ToolServersList.width)
            try await Task.sleep(for: .milliseconds(100))

            // On: Fixed, Own. Available: Mail.
            let down = (NSDownArrowFunctionKey, UInt16(125)), space = (32, UInt16(49)), confirm = (13, UInt16(36))
            #expect(Self.press(down.0, down.1, in: window))
            #expect(Self.press(space.0, space.1, in: window))
            try await Task.sleep(for: .milliseconds(100))
            #expect(controller.model.toolServerChoices == nil, "a plugin's own can't be switched")
            #expect(Self.press(down.0, down.1, in: window))
            #expect(Self.press(space.0, space.1, in: window))
            await wait { controller.model.toolServerChoices?["own"] == false }
            #expect(controller.model.toolServerChoices?["own"] == false)
            #expect(Self.press(down.0, down.1, in: window), "the rows stay where they were")
            #expect(Self.press(confirm.0, confirm.1, in: window))
            await wait { controller.model.toolServerChoices?["mail"] == true }
            #expect(controller.model.toolServerChoices?["mail"] == true)
            #expect(state.menu == .plus(.toolServers))
            #expect(workspace.serverDefaults(for: ref.engine) == ToolServerChoices(), "this session only")

            // Out of the submenu, and on to the Mac's apps.
            #expect(Self.press(NSLeftArrowFunctionKey, 123, in: window))
            #expect(Self.press(down.0, down.1, in: window))
            #expect(Self.press(space.0, space.1, in: window))
            await wait { controller.model.usesMacApps }
            #expect(controller.model.usesMacApps && state.menu == .plus())
        }
    }
}
