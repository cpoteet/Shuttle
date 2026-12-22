import AppKit
import Foundation
import ShuttleCore
import SwiftUI
import Synchronization
import Testing
@testable import ShuttleUI

@MainActor
@Suite struct SettingsTests {
    private typealias Row = AgentDefaultsItems.Choice

    nonisolated private static func model(_ id: String, efforts: [String], fast: Bool = false,
                                          resolvedID: String? = nil) -> ModelOption {
        ModelOption(id: id, displayName: "Model \(id.uppercased())", summary: nil, resolvedID: resolvedID,
                    effortLevels: efforts, supportsFast: fast, isRecommended: false)
    }

    nonisolated private static let catalog = EngineCatalog(
        current: [model("a", efforts: ["low", "high", "xhigh"], fast: true, resolvedID: "vendor-a-1"),
                  model("b", efforts: ["low", "high"])],
        more: [model("old", efforts: ["low"])],
        commands: [])

    nonisolated private static let modes = [
        PermissionModeOption(id: "ask", name: "Ask first", summary: "Asks before edits and most commands"),
        PermissionModeOption(id: "edit", name: "Edit freely", summary: "Edits files in the workspace without asking"),
    ]

    private static func items(_ defaults: AgentDefaults = AgentDefaults(), catalog: EngineCatalog = catalog,
                              modes: [PermissionModeOption] = modes, supportsFast: Bool = true) -> AgentDefaultsItems {
        AgentDefaultsItems(name: "Agent One", catalog: catalog, modes: modes, supportsFast: supportsFast,
                           defaults: defaults)
    }

    // MARK: - Choices

    @Test func unsetComesFirst() {
        let items = Self.items()
        let unset = Row(value: nil, title: "Agent’s default")
        #expect(items.models == [unset, Row(value: "a", title: "Model A"), Row(value: "b", title: "Model B")])
        #expect(items.moreModels == [Row(value: "old", title: "Model OLD")])
        #expect(items.efforts.first == unset)
        #expect(items.permissionModes == [unset, Row(value: "ask", title: "Ask first"),
                                          Row(value: "edit", title: "Edit freely")])
        #expect(AgentDefaultsItems.fastChoices.map(\.title) == ["Agent’s default", "On", "Off"])
        #expect(AgentDefaultsItems.fastChoices.map(\.value) == [nil, true, false])
        #expect(items.selectedModel == nil && items.modeSummary == nil)
    }

    @Test func effortsFollowTheModel() {
        #expect(Self.items(AgentDefaults(model: "a")).efforts.map(\.title)
            == ["Agent’s default", "Low", "High", "Extra high"])
        #expect(Self.items(AgentDefaults(model: "old")).efforts.map(\.value) == [nil, "low"])
    }

    @Test func effortsWithoutAModelAreShared() {
        #expect(Self.items().efforts.map(\.value) == [nil, "low", "high"])
        #expect(Self.items(AgentDefaults(model: "gone")).efforts.map(\.value) == [nil, "low", "high"])
    }

    @Test func unavailableDefaultIsNamed() {
        let items = Self.items(AgentDefaults(model: "gone", effort: "max", permissionMode: "own"))
        #expect(items.models.last == Row(value: "gone", title: "gone (not available)"))
        #expect(items.efforts.last == Row(value: "max", title: "max (not available)"))
        #expect(items.permissionModes.last == Row(value: "own", title: "own (not available)"))
        #expect(items.selectedModel == "gone")
        #expect(items.modeSummary == nil)

        let listed = Self.items(AgentDefaults(model: "old", effort: "low", permissionMode: "edit"))
        #expect(!(listed.models + listed.moreModels + listed.efforts + listed.permissionModes)
            .contains { $0.title.contains("not available") })
        #expect(listed.modeSummary == "Edits files in the workspace without asking")
    }

    @Test func savedValuesReadPlainBeforeTheCatalogArrives() {
        let saved = AgentDefaults(model: "a", effort: "xhigh", permissionMode: "own")
        let items = Self.items(saved, catalog: .empty)
        #expect(items.models.map(\.title) == ["Agent’s default", "a"])
        #expect(items.moreModels.isEmpty)
        #expect(items.efforts.map(\.title) == ["Agent’s default", "Extra high"])
        #expect(items.permissionModes.map(\.title) == ["Agent’s default", "Ask first", "Edit freely", "own"])
        #expect(Self.items(saved, catalog: .empty, modes: []).permissionModes.map(\.title)
            == ["Agent’s default", "own"])
        #expect(Self.items(catalog: .empty, modes: []).models.map(\.title) == ["Agent’s default"])
    }

    @Test func aModelSavedByItsReportedIDSelectsItsRow() {
        let items = Self.items(AgentDefaults(model: "vendor-a-1"))
        #expect(items.selectedModel == "a")
        #expect(items.models.count == 3)
    }

    @Test func everySelectionHasARow() {
        for catalog in [Self.catalog, .empty] {
            for model in [nil, "a", "vendor-a-1", "old", "gone"] {
                for effort in [nil, "low", "xhigh", "max"] {
                    for mode in [nil, "ask", "own"] {
                        let items = Self.items(AgentDefaults(model: model, effort: effort, permissionMode: mode),
                                               catalog: catalog)
                        #expect((items.models + items.moreModels).filter { $0.value == items.selectedModel }.count == 1)
                        #expect(items.efforts.filter { $0.value == effort }.count == 1)
                        #expect(items.permissionModes.filter { $0.value == mode }.count == 1)
                    }
                }
            }
        }
    }

    // MARK: - Changes

    @Test func changingModelClearsAnUnlistedEffort() {
        let saved = AgentDefaults(model: "a", effort: "xhigh", permissionMode: "ask", fastMode: true)
        #expect(Self.items(saved).choosing(model: "b")
            == AgentDefaults(model: "b", effort: nil, permissionMode: "ask", fastMode: true))
        #expect(Self.items(saved).choosing(model: nil).effort == nil)

        let shared = AgentDefaults(model: "a", effort: "high")
        #expect(Self.items(shared).choosing(model: "b") == AgentDefaults(model: "b", effort: "high"))
        #expect(Self.items(shared).choosing(model: nil) == AgentDefaults(effort: "high"))
        #expect(Self.items(saved, catalog: .empty).choosing(model: nil).effort == "xhigh")
        #expect(Self.items(AgentDefaults(model: "gone", effort: "low")).choosing(model: "gone").effort == "low")
    }

    @Test func fastRowHiddenWhenUnsupported() {
        #expect(Self.items().showsFast)
        #expect(Self.items(AgentDefaults(model: "a")).showsFast)
        #expect(!Self.items(AgentDefaults(model: "b", fastMode: true)).showsFast)
        #expect(Self.items(AgentDefaults(model: "gone")).showsFast)
        #expect(Self.items(AgentDefaults(model: "b"), catalog: .empty).showsFast)
        #expect(!Self.items(AgentDefaults(model: "a"), supportsFast: false).showsFast)
    }

    @Test func noticeKeysMatchTheStoredSwitches() {
        #expect(NoticeStorage.replies == "notifyReplies")
        #expect(NoticeStorage.tasks == "notifyTasks")
    }

    @Test func switchesReadOnWhenUnset() throws {
        let suite = "ShuttleSettingsTests-\(UUID().uuidString)"
        let stored = try #require(UserDefaults(suiteName: suite))
        defer { stored.removePersistentDomain(forName: suite) }
        #expect(NoticeStorage.choices(in: stored) == NoticeChoices(replies: true, tasks: true))
        stored.set(false, forKey: NoticeStorage.replies)
        #expect(NoticeStorage.choices(in: stored) == NoticeChoices(replies: false, tasks: true))
        stored.set(true, forKey: NoticeStorage.replies)
        stored.set(false, forKey: NoticeStorage.tasks)
        #expect(NoticeStorage.choices(in: stored) == NoticeChoices(replies: true, tasks: false))
    }

    // MARK: - From the workspace

    @Test func defaultsMapOneToOne() {
        let core = SessionDefaults(model: "a", effort: "high", permissionMode: "ask", fastMode: false)
        let shown = AgentDefaults(model: "a", effort: "high", permissionMode: "ask", fastMode: false)
        #expect(AgentDefaults(core) == shown)
        #expect(SessionDefaults(AgentDefaults(core)) == core)
        #expect(AgentDefaults(SessionDefaults()) == AgentDefaults())
        #expect(SessionDefaults(AgentDefaults()) == SessionDefaults())
    }

    @Test func pageFollowsTheWorkspace() async throws {
        let storage = FileManager.default.temporaryDirectory.appendingPathComponent("shuttle-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: storage) }
        let own = PermissionModeOption(id: "own", name: "Your own", summary: "From config", isReportedOnly: true)
        let reported = EngineCatalog(current: Self.catalog.current, more: Self.catalog.more, commands: [],
                                     permissionModes: Self.modes + [own])
        let engines = [SettingsFakeEngine(id: "one", name: "Agent One", builtInModes: Self.modes, supportsFast: true,
                                          reported: reported, advisory: Self.advisory, installed: Self.installed),
                       SettingsFakeEngine(id: "two", name: "Agent Two", builtInModes: [Self.modes[0]],
                                          supportsFast: false, reported: nil, advisory: nil)]
        let workspace = Workspace(engines: engines, storage: storage)

        let before = AgentSettings.all(in: workspace)
        #expect(before.map(\.items.name) == ["Agent One", "Agent Two"])
        #expect(before.map(\.items.showsFast) == [true, false])
        #expect(before.map(\.items.models.count) == [1, 1])
        #expect(before[0].items.permissionModes.map(\.value) == [nil, "ask", "edit"])
        #expect(before.allSatisfy { $0.advisory == nil })

        let changed = Mutex(false)
        withObservationTracking { _ = AgentSettings.all(in: workspace) } onChange: { changed.withLock { $0 = true } }
        await workspace.refreshCatalogs()
        #expect(changed.withLock { $0 })
        let after = AgentSettings.all(in: workspace)
        #expect(after[0].items.models.map(\.value) == [nil, "a", "b"])
        #expect(after[0].items.permissionModes.map(\.value) == [nil, "ask", "edit"])
        #expect(after.map(\.advisory) == [Self.advisory, nil])
        #expect(before.allSatisfy { $0.installation == nil })
        #expect(after.map(\.installation) == ["Agent One 1.2.3 · /opt/one · Tested", nil])
        #expect(after.map(\.installationPath) == ["/opt/one", nil])

        after[0].set(AgentDefaults(model: "b", permissionMode: "ask"))
        #expect(AgentSettings.all(in: workspace)[0].items.defaults == AgentDefaults(model: "b", permissionMode: "ask"))
        #expect(AgentSettings.all(in: workspace)[1].items.defaults == AgentDefaults())
        let reopened = Workspace(engines: engines, storage: storage)
        #expect(reopened.defaults(for: engines[0].descriptor.id) == SessionDefaults(model: "b", permissionMode: "ask"))
    }

    @Test func driftShowsForItsOwnAgent() {
        let storage = FileManager.default.temporaryDirectory.appendingPathComponent("shuttle-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: storage) }
        let engines = [SettingsFakeEngine(id: "one", name: "Agent One", builtInModes: Self.modes, supportsFast: true,
                                          reported: nil, advisory: nil),
                       SettingsFakeEngine(id: "two", name: "Agent Two", builtInModes: Self.modes, supportsFast: true,
                                          reported: nil, advisory: nil)]
        let recorder = DriftRecorder(file: nil, now: { Date(timeIntervalSince1970: 1_800_000_000) })
        let workspace = Workspace(engines: engines, storage: storage, drift: recorder)
        #expect(AgentSettings.all(in: workspace).allSatisfy { $0.drift == nil && $0.driftReport == nil })

        recorder.note(engine: EngineID(rawValue: "two"), name: "type:new", reason: .unrecognized, cliVersion: "1.0.0")
        recorder.note(engine: EngineID(rawValue: "two"), name: "system:odd", reason: .unreadable, cliVersion: "1.0.0")
        workspace.refreshDrift()
        let agents = AgentSettings.all(in: workspace)
        #expect(agents.map(\.drift) == [nil, "1 unrecognized message type, 1 unreadable message type"])
        #expect(agents[0].driftReport == nil)
        #expect(agents[1].driftReport?.contains("two 1.0.0: unrecognized type:new, seen 1 time, 2027-01-15") == true)
    }

    // MARK: - Window

    @Test func pageTakesItsOwnHeightUpToTheScreen() {
        let agents = Self.agents(AgentDefaults(model: "a"), AgentDefaults(), advisory: Self.advisory)
        let page = SettingsView(agents: agents, notificationsBlocked: true, onOpenSystemSettings: {})
        func size(limit: CGFloat, offered: CGFloat) -> CGSize {
            NSHostingController(rootView: FittedHeight(limit: limit) { page })
                .sizeThatFits(in: CGSize(width: 520, height: offered))
        }
        let natural = size(limit: 2000, offered: 300)
        #expect(natural.width == 520 && natural.height > 600 && natural.height < 900)
        #expect(size(limit: 2000, offered: 1800) == natural)
        #expect(size(limit: 500, offered: 1800) == CGSize(width: 520, height: 500))
    }

    @Test func aWindowThatGrewIsMovedUpOntoItsScreen() {
        let screen = CGRect(x: 0, y: 64, width: 1470, height: 858)
        let inside = CGRect(x: 475, y: 93, width: 520, height: 541)
        #expect(WindowFit.frame(inside, in: screen) == inside)
        #expect(WindowFit.frame(CGRect(x: 475, y: -100, width: 520, height: 800), in: screen)
            == CGRect(x: 475, y: 64, width: 520, height: 800))
        #expect(WindowFit.frame(CGRect(x: 475, y: -100, width: 520, height: 900), in: screen).maxY == screen.maxY)
    }

    // MARK: - Renders

    private static let advisory = "Agent One 2.1.270 stops working on January 15. Update it with its own updater to "
        + "keep starting sessions from here."

    private static let installed = EngineInstallation(productName: "Agent One",
                                                      executable: URL(fileURLWithPath: "/opt/one"),
                                                      versionOutput: "1.2.3", testedVersion: "1.2.3",
                                                      homebrewPrefixes: [])

    private static func agents(_ first: AgentDefaults, _ second: AgentDefaults, advisory: String?,
                               secondCatalog: EngineCatalog = catalog) -> [AgentSettings] {
        [AgentSettings(id: EngineID(rawValue: "one"), items: items(first), advisory: advisory,
                       installation: "Agent One 2.1.360 · Homebrew · Newer than the last tested version (2.1.352)",
                       installationPath: "/opt/homebrew/bin/one",
                       drift: advisory == nil ? nil : "2 unrecognized message types", driftReport: "report",
                       set: { _ in }),
         AgentSettings(id: EngineID(rawValue: "two"),
                       items: AgentDefaultsItems(name: "Agent Two", catalog: secondCatalog, modes: modes,
                                                 supportsFast: true, defaults: second),
                       advisory: nil, installation: "Agent Two 0.179.0 · Homebrew · Tested",
                       installationPath: "/opt/homebrew/bin/two", set: { _ in })]
    }

    @Test func settingsRender() async throws {
        let full = Self.agents(AgentDefaults(model: "a", effort: "xhigh", permissionMode: "edit", fastMode: true),
                               AgentDefaults(permissionMode: "ask"), advisory: Self.advisory)
        let odd = Self.agents(AgentDefaults(model: "gone", effort: "max", permissionMode: "own"),
                              AgentDefaults(model: "saved-model"), advisory: nil, secondCatalog: .empty)
        let plain = Self.agents(AgentDefaults(model: "a", permissionMode: "edit"), AgentDefaults(permissionMode: "ask"),
                                advisory: nil)
        let height = try await Self.render("settings") {
            SettingsView(agents: plain, notificationsBlocked: false, onOpenSystemSettings: {})
        }
        #expect(height > 400 && height <= 770)
        try await Self.render("settings-warnings") {
            SettingsView(agents: full, notificationsBlocked: true, onOpenSystemSettings: {})
        }
        let small = NSHostingController(rootView: SettingsView(agents: full, notificationsBlocked: true,
                                                               onOpenSystemSettings: {}))
            .sizeThatFits(in: CGSize(width: 520, height: 500))
        #expect(small == CGSize(width: 520, height: 500))
        try await Self.render("settings-unavailable") {
            SettingsView(agents: odd, notificationsBlocked: false, onOpenSystemSettings: {})
        }
        try await Self.render("sidebar-foot") {
            SidebarFooter(advisories: [Self.advisory], onAddProject: {}, onSettings: {}).frame(width: 256)
        }
        try await Self.render("sidebar-foot-plain") {
            SidebarFooter(advisories: [], onAddProject: {}, onSettings: {}).frame(width: 256)
        }
    }

    @Test func sidebarShowsTheFoot() async throws {
        let storage = FileManager.default.temporaryDirectory.appendingPathComponent("shuttle-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: storage) }
        let workspace = Workspace(engines: [], storage: storage)
        _ = workspace.addProject(storage.appendingPathComponent("Shuttle"))
        _ = workspace.addProject(storage.appendingPathComponent("dotfiles"))
        let height = try await Self.render("sidebar") {
            SidebarView(workspace: workspace, advisories: [Self.advisory]).frame(width: 256, height: 420)
        }
        #expect(height == 420)
    }

    /// Hosts the view in both modes and gives its height; writes PNGs only when `SHUTTLE_RENDERS` names a folder.
    @discardableResult
    private static func render(_ name: String, _ view: () -> some View) async throws -> CGFloat {
        let out = ProcessInfo.processInfo.environment["SHUTTLE_RENDERS"].map { URL(fileURLWithPath: $0) }
        var height: CGFloat = 0
        for (suffix, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let host = NSHostingView(rootView: view().background(Color(nsColor: .windowBackgroundColor)))
            let window = NSWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: appearance)
            window.contentView = host
            window.setContentSize(host.fittingSize)
            host.layoutSubtreeIfNeeded()
            let size = host.fittingSize
            #expect(size.width > 0 && size.height > 0)
            height = max(height, size.height)
            guard let out else { continue }
            window.orderFront(nil)
            defer { window.orderOut(nil) }
            try await Task.sleep(for: .seconds(1))
            try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            let rep = try #require(NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: 0, bitsPerPixel: 0))
            rep.size = size
            host.cacheDisplay(in: host.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?
                .write(to: out.appendingPathComponent("\(name)-\(suffix).png"))
        }
        return height
    }
}

private struct SettingsFakeEngine: AgentEngine {
    struct Refused: Error {}

    let descriptor: EngineDescriptor
    let reported: EngineCatalog?
    let sentence: String?
    let installed: EngineInstallation?

    init(id: String, name: String, builtInModes: [PermissionModeOption], supportsFast: Bool, reported: EngineCatalog?,
         advisory: String?, installed: EngineInstallation? = nil) {
        self.installed = installed
        descriptor = EngineDescriptor(
            id: EngineID(rawValue: id), displayName: name, cliName: id,
            capabilities: EngineCapabilities(acceptsInputMidTurn: false, canInterrupt: false, canStopTasks: false,
                                             changesModelInPlace: false, changesEffortInPlace: false,
                                             canUndoFiles: false, permissionModes: builtInModes,
                                             supportsFastMode: supportsFast, attachmentKinds: [],
                                             addsFoldersInPlace: false),
            bundledCatalog: .empty)
        self.reported = reported
        sentence = advisory
    }

    func availability() async -> EngineAvailability { .missing(cliName: descriptor.cliName) }
    func open(_ request: SessionRequest) async throws -> any LiveSession { throw Refused() }
    func sessions(in folders: [URL]) async throws -> [SessionSummary] { [] }
    func history(of sessionID: String, in folder: URL) async throws -> [HistoryEntry] { [] }
    func deleteSession(_ sessionID: String, in folder: URL) async throws {}
    func historyDirectories(for folder: URL) -> [URL] { [] }
    func transcript(_ output: TaskOutput) async throws -> [HistoryEntry] { throw Refused() }
    func catalog(in folder: URL) async throws -> EngineCatalog {
        guard let reported else { throw Refused() }
        return reported
    }
    func advisory() async -> String? { sentence }
    func installation() async -> EngineInstallation? { installed }
}
