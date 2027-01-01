import AppKit
import ShuttleCore
import SwiftUI
import Testing
@testable import ShuttleUI

@MainActor
@Suite(.serialized) struct SettingsPaneTests {
    private static func agent(_ id: String, advisory: String? = nil, update: Bool = false,
                              drift: String? = nil) -> AgentSettings {
        AgentSettings(id: EngineID(rawValue: id),
                      items: AgentDefaultsItems(name: "Agent \(id)", catalog: .empty, modes: [], supportsFast: true,
                                                defaults: AgentDefaults()),
                      advisory: advisory, installation: "Agent \(id) 1.0.0 · Homebrew · Tested",
                      installationPath: "/opt/homebrew/bin/\(id)",
                      update: update ? CLIUpdate(id: EngineID(rawValue: id), text: "New", command: "brew") : nil,
                      drift: drift, driftReport: drift, set: { _ in })
    }

    private static func one(_ id: String) -> SettingsPane { .agent(EngineID(rawValue: id)) }

    // MARK: - Rows

    @Test func rowsInOrder() {
        let rows = SettingsPaneRow.all(agents: [Self.agent("one"), Self.agent("two")], notificationsBlocked: false)
        #expect(rows.map(\.pane) == [.appearance, .notifications, .toolServers, Self.one("one"), Self.one("two")])
        #expect(rows.map(\.title) == ["Appearance", "Notifications", "MCP servers", "Agent one", "Agent two"])
        #expect(rows.allSatisfy { $0.sign == nil })
    }

    @Test func anAdvisoryComesBeforeAnUpdate() {
        let agents = [Self.agent("one", advisory: "Old", update: true), Self.agent("two", update: true)]
        let rows = SettingsPaneRow.all(agents: agents, notificationsBlocked: false)
        #expect(rows.map(\.sign) == [nil, nil, nil, .warning, .update])
        #expect(SettingsSign.warning.label == "Warning" && SettingsSign.update.label == "Update available")
    }

    @Test func driftHasNoSign() {
        let rows = SettingsPaneRow.all(agents: [Self.agent("one", drift: "2 unrecognized")], notificationsBlocked: false)
        #expect(rows.map(\.sign) == [nil, nil, nil, nil])
    }

    /// A copy Homebrew didn't install is named by its path, which stands beside the line already.
    @Test func thePathIsThereOnce() {
        func line(_ installation: String) -> String? {
            AgentSettings(id: EngineID(rawValue: "one"),
                          items: AgentDefaultsItems(name: "One", catalog: .empty, modes: [], supportsFast: true, defaults: AgentDefaults()),
                          advisory: nil, installation: installation, installationPath: "~/bin/one", set: { _ in }).statusLine
        }
        #expect(line("One 1.0.0 · ~/bin/one · Tested") == "Tested")
        #expect(line("One 1.0.0 · Homebrew · Tested") == "Homebrew · Tested")
    }

    // MARK: - Agents that don't work

    @Test func aHiddenAgentIsOnlyThereToSetUp() async throws {
        let prefix = "/opt/shuttle-fake-brew"
        let setup = await SetupWorkspace(.ready, .signedOut) { setup in
            for engine in [setup.one, setup.two] {
                engine.setAdvisory("Old")
                engine.setInstallation(EngineInstallation(
                    productName: "Agent", executable: URL(fileURLWithPath: "\(prefix)/Caskroom/agent/1/agent"),
                    versionOutput: "1.0.0", testedVersion: nil, homebrewPrefixes: [prefix]))
            }
        }
        let agents = AgentSettings.all(in: setup.workspace)
        #expect(agents.map { $0.setup != nil } == [false, true])
        guard case .signIn(let signedOut) = agents[1].setup else { return #expect(Bool(false)) }
        #expect(signedOut.map(\.name) == ["Agent two"])
        let rows = SettingsPaneRow.all(agents: agents, notificationsBlocked: false)
        #expect(rows.map(\.title) == ["Appearance", "Notifications", "MCP servers", "Agent one", "Set up Agent two"])
        #expect(rows.map(\.sign) == [nil, nil, nil, .warning, nil])
        #expect(AgentToolServers.all(in: setup.workspace).map(\.id.rawValue) == ["one"])
    }

    @Test func withoutAnAgentThereAreNoServers() async {
        let setup = await SetupWorkspace(.notInstalled, .signedOut)
        let rows = SettingsPaneRow.all(agents: AgentSettings.all(in: setup.workspace), notificationsBlocked: false)
        #expect(rows.map(\.title) == ["Appearance", "Notifications", "Set up Agent one", "Set up Agent two"])
        #expect(SettingsPane.toolServers.shown(in: rows) == .appearance)
        #expect(AgentToolServers.all(in: setup.workspace).isEmpty)
    }

    @Test func blockedNotificationsWarn() {
        #expect(SettingsPaneRow.all(agents: [], notificationsBlocked: true).map(\.sign) == [nil, .warning])
    }

    @Test func anUnknownAgentOpensAppearance() {
        let rows = SettingsPaneRow.all(agents: [Self.agent("one")], notificationsBlocked: false)
        #expect(Self.one("gone").shown(in: rows) == .appearance)
        #expect(Self.one("one").shown(in: rows) == Self.one("one"))
        #expect(SettingsPane.notifications.shown(in: rows) == .notifications)
    }

    @Test func movingStopsAtTheEnds() {
        let rows = SettingsPaneRow.all(agents: [Self.agent("one")], notificationsBlocked: false)
        #expect(SettingsPane.appearance.moved(by: 1, in: rows) == .notifications)
        #expect(SettingsPane.notifications.moved(by: 1, in: rows) == .toolServers)
        #expect(Self.one("one").moved(by: 1, in: rows) == Self.one("one"))
        #expect(SettingsPane.appearance.moved(by: -1, in: rows) == .appearance)
        #expect(Self.one("gone").moved(by: 1, in: rows) == .notifications)
    }

    // MARK: - The lines under the titles

    @Test func theLineSaysWhatIsInEffect() {
        #expect(AppearancePane.detail(theme: .system, isDark: true)
            == "Shuttle matches your Mac, which is dark right now.")
        #expect(AppearancePane.detail(theme: .system, isDark: false)
            == "Shuttle matches your Mac, which is light right now.")
        #expect(AppearancePane.detail(theme: .light, isDark: true) == "Shuttle stays light, whatever your Mac does.")
        #expect(AppearancePane.detail(theme: .dark, isDark: false) == "Shuttle stays dark, whatever your Mac does.")
    }

    @Test func theLineAboutNotifications() {
        func detail(_ replies: Bool, _ tasks: Bool, blocked: Bool = false) -> String {
            NotificationsPane.detail(choices: NoticeChoices(replies: replies, tasks: tasks), isBlocked: blocked)
        }
        for (replies, tasks) in [(true, true), (true, false), (false, true)] {
            #expect(detail(replies, tasks) == "Shuttle tells you when something needs a look.")
        }
        #expect(detail(false, false) == "Shuttle won’t notify you.")
        #expect(detail(true, true, blocked: true) == "Your choices here wait until macOS allows notifications.")
    }

    // MARK: - In a window

    @MainActor final class Shown {
        @MainActor @Observable final class Model { var pane = SettingsPane.appearance }

        struct Root: View {
            let model: Model
            let agents: [AgentSettings]

            var body: some View {
                SettingsView(agents: agents, notificationsBlocked: false, onOpenSystemSettings: {},
                             pane: Binding(get: { model.pane }, set: { model.pane = $0 }))
                    .frame(width: 800, height: 628)
            }
        }

        let model = Model()
        let scratch: ScratchDefaults
        let window: NSWindow

        init(agents: [AgentSettings]) throws {
            scratch = try ScratchDefaults()
            window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 800, height: 628), styleMask: [.titled],
                              backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: .aqua)
            window.contentView = NSHostingView(rootView: Root(model: model, agents: agents)
                .defaultAppStorage(scratch.defaults))
            window.makeKeyAndOrderFront(nil)
        }

        func texts(until isReady: ([String]) -> Bool) async throws -> [String] {
            try await AccessibilityText.read(in: window.contentView!, until: isReady)
        }

        func press(_ code: UInt16, _ character: Int) {
            let key = String(UnicodeScalar(character)!)
            window.sendEvent(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [.function, .numericPad],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code)!)
        }

        func close() {
            window.orderOut(nil)
            window.contentView = nil
            scratch.remove()
        }
    }

    @Test func theLineFollowsTheMac() async throws {
        let shown = try Shown(agents: [])
        defer { shown.close() }
        let light = "Shuttle matches your Mac, which is light right now."
        let dark = "Shuttle matches your Mac, which is dark right now."
        #expect(try await shown.texts { $0.contains(light) }.contains(light))
        shown.window.appearance = NSAppearance(named: .darkAqua)
        #expect(try await shown.texts { $0.contains(dark) }.contains(dark))
    }

    @Test func aRowOpensItsPaneAndSaysItsNotice() async throws {
        let shown = try Shown(agents: [Self.agent("one", advisory: "Agent one is old.")])
        defer { shown.close() }
        let texts = try await shown.texts { $0.contains("Agent one") }
        #expect(texts.contains("Agents") && texts.contains("Warning") && !texts.contains("Agent one is old."))
        #expect(try await AccessibilityText.press("Agent one", in: shown.window.contentView!))
        #expect(shown.model.pane == Self.one("one"))
        #expect(try await shown.texts { $0.contains("Agent one is old.") }.contains("Agent one is old."))
    }

    @Test func withoutAgentsThereAreTwoRows() async throws {
        #expect(SettingsPaneRow.all(agents: [], notificationsBlocked: false).map(\.pane)
            == [.appearance, .notifications])
        let shown = try Shown(agents: [])
        defer { shown.close() }
        shown.model.pane = Self.one("gone")
        let texts = try await shown.texts { $0.contains("Theme") }
        #expect(!texts.contains("Agents") && texts.contains { $0.hasPrefix("Shuttle matches your Mac") })
    }

    @Test func theArrowsMoveAtOnce() async throws {
        let shown = try Shown(agents: [Self.agent("one")])
        defer { shown.close() }
        _ = try await shown.texts { $0.contains("Agents") }
        for (code, character, pane) in [(UInt16(125), NSDownArrowFunctionKey, SettingsPane.notifications),
                                        (125, NSDownArrowFunctionKey, .toolServers),
                                        (125, NSDownArrowFunctionKey, Self.one("one")),
                                        (126, NSUpArrowFunctionKey, .toolServers)] {
            shown.press(code, character)
            for _ in 0..<100 where shown.model.pane != pane { try await Task.sleep(for: .milliseconds(10)) }
            #expect(shown.model.pane == pane)
        }
    }

    @Test func theOpenRowIsPalerWithoutTheFocus() async throws {
        let shown = try Shown(agents: [])
        defer { shown.close() }
        let host = try #require(shown.window.contentView)
        func row() throws -> [Int] {
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let scale = bitmap.pixelsWide / Int(host.bounds.width)
            var pixel = [0, 0, 0, 0]
            bitmap.getPixel(&pixel, atX: 185 * scale, y: 68 * scale)
            return Array(pixel.prefix(3))
        }
        _ = try await shown.texts { $0.contains("Theme") }
        let focused = try row()
        shown.window.makeFirstResponder(nil)
        try await Task.sleep(for: .milliseconds(300))
        let unfocused = try row()
        #expect(focused[2] + 20 < unfocused[2], "\(focused) \(unfocused)")
    }

    @Test func aThemeIsStoredWhenChosen() async throws {
        let shown = try Shown(agents: [])
        defer { shown.close() }
        #expect(try await AccessibilityText.press("Dark", in: shown.window.contentView!))
        let line = "Shuttle stays dark, whatever your Mac does."
        #expect(try await shown.texts { $0.contains(line) }.contains(line))
        #expect(AppTheme.stored(in: shown.scratch.defaults) == .dark)
    }

    @Test func eachMenuIsReadOnce() async throws {
        let shown = try Shown(agents: [Self.agent("one")])
        defer { shown.close() }
        shown.model.pane = Self.one("one")
        let texts = try await shown.texts { $0.contains("Default") }
        // The menus' own names don't show from inside the process, so any found here would be a second reading.
        #expect(Set(texts).isDisjoint(with: ["Model", "Effort", "Fast mode", "Permission mode"]))
        #expect(texts.filter { $0 == "Default" }.count == 4)
    }

    @Test func eachSwitchIsReadOnce() async throws {
        let shown = try Shown(agents: [])
        defer { shown.close() }
        shown.model.pane = .notifications
        for title in ["When a reply finishes", "When a background task finishes or needs approval"] {
            _ = try await shown.texts { $0.contains(title) }
            #expect(try await AccessibilityText.elements(named: title, in: shown.window.contentView!) == 1, "\(title)")
        }
    }

    @Test func theSegmentsReadAsAPicker() async throws {
        let shown = try Shown(agents: [])
        defer { shown.close() }
        let texts = try await shown.texts { $0.contains("Answers only") }
        #expect(texts.contains("Show tool activity") && texts.contains("Full") && texts.contains("Summary"))
        #expect(try await AccessibilityText.press("Answers only", in: shown.window.contentView!))
        let line = "Only the last answer to each message."
        #expect(try await shown.texts { $0.contains(line) }.contains(line))
        #expect(shown.scratch.defaults.string(forKey: ThreadDensity.storageKey) == "answersOnly")
    }

    // MARK: - The pictures

    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func picturesKeepTheirOwnColors(_ appearance: NSAppearance.Name) throws {
        func panel(_ theme: AppTheme, x: Int) throws -> [Int] {
            let host = NSHostingView(rootView: ThemePicture(theme).frame(width: 170, height: 108))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 170, height: 108), styleMask: [.borderless],
                                  backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: appearance)
            window.colorSpace = .sRGB
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let scale = bitmap.pixelsWide / 170
            var pixel = [0, 0, 0, 0]
            bitmap.getPixel(&pixel, atX: x * scale, y: 90 * scale)
            return Array(pixel.prefix(3))
        }
        func near(_ found: [Int], _ hex: Int) -> Bool {
            zip(found, [hex >> 16, (hex >> 8) & 0xFF, hex & 0xFF]).allSatisfy { abs($0 - $1) <= 2 }
        }
        let light = try panel(.light, x: 40), dark = try panel(.dark, x: 40), system = try panel(.system, x: 40)
        #expect(near(light, 0xFBF4E6), "\(light)")
        #expect(near(dark, 0x202838), "\(dark)")
        #expect(near(system, 0xFBF4E6), "\(system)")
        let right = try panel(.system, x: 153)
        #expect(near(right, 0x191F2C), "\(right)")
    }
}
