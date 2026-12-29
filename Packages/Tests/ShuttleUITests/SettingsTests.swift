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

    /// An agent named "Claude" whose `opus` reports as `claude-opus-5-6`.
    private static func claudeItems(_ defaults: AgentDefaults = AgentDefaults(), inEffect: SessionDefaults?,
                                    mode: PermissionModeOption? = nil) -> AgentDefaultsItems {
        let opus = ModelOption(id: "opus", displayName: "Opus 5.6", summary: nil, resolvedID: "claude-opus-5-6",
                               effortLevels: ["low", "medium"], supportsFast: true, isRecommended: true)
        return AgentDefaultsItems(name: "Claude", catalog: EngineCatalog(current: [opus], more: [], commands: []),
                                  modes: modes, supportsFast: true, defaults: defaults, inEffect: inEffect,
                                  modeInEffect: mode)
    }

    // MARK: - Choices

    @Test func unsetComesFirst() {
        let items = Self.items()
        let unset = Row(value: nil, title: "Default")
        #expect(items.models == [unset, Row(value: "a", title: "Model A"), Row(value: "b", title: "Model B")])
        #expect(items.moreModels == [Row(value: "old", title: "Model OLD")])
        #expect(items.efforts.first == unset)
        #expect(items.permissionModes == [unset, Row(value: "ask", title: "Ask first"),
                                          Row(value: "edit", title: "Edit freely")])
        #expect(items.fastChoices.map(\.title) == ["Default", "On", "Off"])
        #expect(items.fastChoices.map(\.value) == [nil, true, false])
        #expect(items.selectedModel == nil && items.modeSummary == nil)
    }

    @Test func unsetRowsNameTheValueInEffect() {
        let inEffect = SessionDefaults(model: "claude-opus-5-6", effort: "medium", permissionMode: "default",
                                       fastMode: false)
        let manual = PermissionModeOption(id: "default", name: "Manual", summary: "Asks before edits")
        let items = Self.claudeItems(inEffect: inEffect, mode: manual)
        #expect(items.models.first == Row(value: nil, title: "Default (Opus 5.6)"))
        #expect(items.efforts.first == Row(value: nil, title: "Default (Medium)"))
        #expect(items.fastChoices.first?.title == "Default (Off)")
        #expect(items.fastChoices.map(\.value) == [nil, true, false])
        #expect(items.permissionModes.first == Row(value: nil, title: "Default (Manual)"))

        let fast = Self.claudeItems(inEffect: SessionDefaults(fastMode: true))
        #expect(fast.fastChoices.first?.title == "Default (On)")
        #expect(fast.models.first?.title == "Default")
        #expect(fast.efforts.first?.title == "Default")
        #expect(fast.permissionModes.first?.title == "Default")
    }

    @Test func unsetRowsWithoutAReading() {
        let items = Self.claudeItems(inEffect: nil)
        #expect(items.models.first == Row(value: nil, title: "Default"))
        #expect(items.efforts.first == Row(value: nil, title: "Default"))
        #expect(items.fastChoices.map(\.title) == ["Default", "On", "Off"])
        #expect(items.permissionModes.first == Row(value: nil, title: "Default"))
    }

    @Test func aModelTheCatalogLacksShowsItsID() {
        let items = Self.claudeItems(inEffect: SessionDefaults(model: "claude-new-1", permissionMode: "new-mode"))
        #expect(items.models.first == Row(value: nil, title: "Default (claude-new-1)"))
        #expect(items.permissionModes.first == Row(value: nil, title: "Default (new-mode)"))
    }

    @Test func theValueInEffectIsNotAChoice() {
        let inEffect = SessionDefaults(model: "claude-opus-5-6", effort: "medium", permissionMode: "ask",
                                       fastMode: true)
        let items = Self.claudeItems(inEffect: inEffect, mode: Self.modes[0])
        #expect(items.selectedModel == nil && items.modeSummary == nil)
        #expect(items.defaults == AgentDefaults())
        #expect(items.choosing(model: nil) == AgentDefaults())
        #expect(items.models.map(\.value) == [nil, "opus"])
        #expect(items.permissionModes.map(\.value) == [nil, "ask", "edit"])
    }

    @Test func effortsFollowTheModel() {
        #expect(Self.items(AgentDefaults(model: "a")).efforts.map(\.title)
            == ["Default", "Low", "High", "Extra high"])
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
        #expect(items.models.map(\.title) == ["Default", "a"])
        #expect(items.moreModels.isEmpty)
        #expect(items.efforts.map(\.title) == ["Default", "Extra high"])
        #expect(items.permissionModes.map(\.title) == ["Default", "Ask first", "Edit freely", "own"])
        #expect(Self.items(saved, catalog: .empty, modes: []).permissionModes.map(\.title)
            == ["Default", "own"])
        #expect(Self.items(catalog: .empty, modes: []).models.map(\.title) == ["Default"])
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

    @Test func theShownWordsAreTheChoices() {
        let inEffect = SessionDefaults(model: "claude-opus-5-6", effort: "medium")
        let unset = Self.claudeItems(inEffect: inEffect)
        #expect(AgentDefaultsItems.title(of: unset.selectedModel, in: unset.models) == "Default (Opus 5.6)")
        for model in [nil, "a", "vendor-a-1", "old", "gone"] {
            for effort in [nil, "low", "max"] {
                let items = Self.items(AgentDefaults(model: model, effort: effort))
                let listed = items.models + items.moreModels
                #expect(AgentDefaultsItems.title(of: items.selectedModel, in: listed)
                    == listed.first { $0.value == items.selectedModel }?.title)
                #expect(!AgentDefaultsItems.title(of: effort, in: items.efforts).isEmpty)
            }
        }
        #expect(AgentDefaultsItems.title(of: true, in: Self.items().fastChoices) == "On")
        #expect(AgentDefaultsItems.title(of: "nowhere", in: Self.items().efforts).isEmpty)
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
        let scratch = try ScratchDefaults()
        defer { scratch.remove() }
        let stored = scratch.defaults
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

    @Test func pageShowsTheValuesInEffect() async throws {
        let storage = FileManager.default.temporaryDirectory.appendingPathComponent("shuttle-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: storage) }
        let own = PermissionModeOption(id: "own", name: "Your own", summary: "From config", isReportedOnly: true)
        let reported = EngineCatalog(current: Self.catalog.current, more: [], commands: [],
                                     permissionModes: Self.modes + [own])
        let engines = [("one", "own"), ("two", "unlisted")].map { id, mode in
            SettingsFakeEngine(id: id, name: "Agent \(id)", builtInModes: Self.modes, supportsFast: true,
                               reported: reported, advisory: nil,
                               inEffect: SessionDefaults(model: "vendor-a-1", effort: "xhigh", permissionMode: mode,
                                                         fastMode: false))
        }
        let workspace = Workspace(engines: engines, storage: storage)
        await workspace.refreshCatalogs()
        #expect(AgentSettings.all(in: workspace).map(\.items.models.first?.title)
            == ["Default", "Default"])

        await workspace.refreshDefaultsInEffect()
        let items = AgentSettings.all(in: workspace).map(\.items)
        #expect(items[0].models.first?.title == "Default (Model A)")
        #expect(items[0].efforts.first?.title == "Default (Extra high)")
        #expect(items[0].fastChoices.first?.title == "Default (Off)")
        #expect(items[0].permissionModes.map(\.title)
            == ["Default (Your own)", "Ask first", "Edit freely"])
        #expect(items[1].permissionModes.first?.title == "Default (Named by the engine)")
    }

    @Test func theLogoComesFromItsEngine() {
        let storage = FileManager.default.temporaryDirectory.appendingPathComponent("shuttle-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: storage) }
        let logo = EngineLogo(svg: "<svg/>")
        let engines = [SettingsFakeEngine(id: "one", name: "Agent One", builtInModes: Self.modes, supportsFast: true,
                                          reported: nil, advisory: nil, logo: logo),
                       SettingsFakeEngine(id: "two", name: "Agent Two", builtInModes: Self.modes, supportsFast: true,
                                          reported: nil, advisory: nil)]
        #expect(AgentSettings.all(in: Workspace(engines: engines, storage: storage)).map(\.logo) == [logo, nil])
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

    @Test func anUpdateShowsForItsOwnAgent() async {
        let storage = FileManager.default.temporaryDirectory.appendingPathComponent("shuttle-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: storage) }
        let installed = EngineInstallation(
            productName: "Agent Two", executable: URL(fileURLWithPath: "/opt/shuttle-fake-brew/Caskroom/two/1/agent"),
            versionOutput: "1.0.0", testedVersion: nil, homebrewPrefixes: ["/opt/shuttle-fake-brew"])
        let engines = [SettingsFakeEngine(id: "one", name: "Agent One", builtInModes: Self.modes, supportsFast: true,
                                          reported: nil, advisory: nil),
                       SettingsFakeEngine(id: "two", name: "Agent Two", builtInModes: Self.modes, supportsFast: true,
                                          reported: nil, advisory: nil, installed: installed)]
        let releases = HomebrewReleases { request in
            (Data(#"{"version": "1.1.0"}"#.utf8), URLResponse(url: request.url!, mimeType: nil,
                                                              expectedContentLength: 0, textEncodingName: nil))
        }
        let workspace = Workspace(engines: engines, storage: storage, releases: releases)
        let changed = Mutex(false)
        withObservationTracking { _ = AgentSettings.all(in: workspace) } onChange: { changed.withLock { $0 = true } }
        await workspace.appBecameActive()
        #expect(changed.withLock { $0 })
        #expect(AgentSettings.all(in: workspace).map(\.update?.text) == [nil, "Agent Two 1.1.0 is available"])
    }

    // MARK: - The agent's pane

    @Test func theInstallationIsTwoLines() {
        let agents = Self.agents(AgentDefaults(), AgentDefaults(), advisory: nil)
        #expect(agents.map(\.productLine) == ["Agent One 2.1.360", "Agent Two 0.179.0"])
        #expect(agents.map(\.statusLine)
            == ["Homebrew · Newer than the last tested version (2.1.352)", "Homebrew · Tested"])
        let bare = AgentSettings(id: EngineID(rawValue: "x"), items: Self.items(), advisory: nil, set: { _ in })
        #expect(bare.productLine == nil && bare.statusLine == nil)
    }

    private static func height(of agent: AgentSettings, width: CGFloat = 592) -> CGFloat {
        NSHostingController(rootView: AgentPane(agent: agent))
            .sizeThatFits(in: CGSize(width: width, height: 10_000)).height
    }

    @Test func theFullestPaneFits() {
        let full = Self.agents(AgentDefaults(model: "a", effort: "xhigh", permissionMode: "edit", fastMode: true),
                               AgentDefaults(), advisory: Self.advisory)
        let height = Self.height(of: full[0])
        #expect(height > 500 && height <= 628, "\(height)")
    }

    @Test func aLongValueLeavesItsLabelWhole() {
        func pane(_ mode: String) -> AgentSettings {
            Self.agents(AgentDefaults(model: "a", permissionMode: mode), AgentDefaults(), advisory: nil)[0]
        }
        let long = pane(String(repeating: "permission-", count: 11))
        #expect(Self.height(of: long) == Self.height(of: pane("own")))
        #expect(NSHostingController(rootView: AgentPane(agent: long))
            .sizeThatFits(in: CGSize(width: 592, height: 10_000)).width == 592)
    }

    // MARK: - Renders

    private static let advisory = "Agent One 2.1.270 stops working on January 15. Update it with its own updater to "
        + "keep starting sessions from here."

    private static let release = ShuttleRelease(installed: CLIVersion(2026, 12, 1), latest: CLIVersion(2026, 12, 3))

    private static let updates = [
        CLIUpdate(id: EngineID(rawValue: "one"), text: "Claude Code 2.1.355 is available",
                  command: "brew upgrade --cask claude-code@latest"),
        CLIUpdate(id: EngineID(rawValue: "two"), text: "Codex 0.180.0 is available",
                  command: "brew upgrade --cask codex"),
    ]

    private static let installed = EngineInstallation(productName: "Agent One",
                                                      executable: URL(fileURLWithPath: "/opt/one"),
                                                      versionOutput: "1.2.3", testedVersion: "1.2.3",
                                                      homebrewPrefixes: [])

    private static func agents(_ first: AgentDefaults, _ second: AgentDefaults, advisory: String?,
                               secondCatalog: EngineCatalog = catalog) -> [AgentSettings] {
        [AgentSettings(id: EngineID(rawValue: "one"), items: items(first), advisory: advisory,
                       installation: "Agent One 2.1.360 · Homebrew · Newer than the last tested version (2.1.352)",
                       installationPath: "/opt/homebrew/bin/one", update: advisory == nil ? nil : updates[0],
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
        func page(_ agents: [AgentSettings], _ pane: SettingsPane, blocked: Bool = false) -> some View {
            SettingsView(agents: agents, notificationsBlocked: blocked, onOpenSystemSettings: {}, pane: .constant(pane))
                .frame(width: 800, height: 628)
        }
        let one = SettingsPane.agent(EngineID(rawValue: "one")), two = SettingsPane.agent(EngineID(rawValue: "two"))
        try await Self.render("settings-appearance") { page(plain, .appearance) }
        try await Self.render("settings-notifications") { page(full, .notifications, blocked: true) }
        try await Self.render("settings-agent") { page(plain, one) }
        try await Self.render("settings-agent-full") { page(full, one) }
        try await Self.render("settings-agent-unavailable") { page(odd, one) }
        try await Self.render("settings-agent-second") { page(odd, two) }
        try await Self.render("sidebar-foot") {
            SidebarFooter(advisories: [Self.advisory], onAddProject: {}, onSettings: {}).frame(width: 256)
        }
        try await Self.render("sidebar-foot-plain") {
            SidebarFooter(advisories: [], onAddProject: {}, onSettings: {}).frame(width: 256)
        }
        for width in [200, 256, 400] as [CGFloat] {
            let withoutUpdates = try await Self.render("sidebar-foot-\(Int(width))") {
                SidebarFooter(advisories: [Self.advisory], onAddProject: {}, onSettings: {}).frame(width: width)
            }
            let withUpdates = try await Self.render("sidebar-foot-updates-\(Int(width))") {
                SidebarFooter(updates: Self.updates, advisories: [Self.advisory], onAddProject: {}, onSettings: {})
                    .frame(width: width)
            }
            #expect(withUpdates > withoutUpdates)
            let withRelease = try await Self.render("sidebar-foot-release-\(Int(width))") {
                SidebarFooter(release: Self.release, updates: Self.updates, advisories: [], onAddProject: {},
                              onSettings: {}).frame(width: width)
            }
            #expect(withRelease > withoutUpdates)
        }
    }

    @Test func sidebarShowsAShuttleUpdate() async throws {
        let storage = FileManager.default.temporaryDirectory.appendingPathComponent("shuttle-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: storage) }
        let releases = ShuttleReleases(app: AppIdentity(bundleIdentifier: "com.siolon.Shuttle"), version: "2026.12.1") {
            let url = try #require($0.url)
            let answer = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            return (Data(#"{"tag_name": "2026.12.3"}"#.utf8), answer)
        }
        let workspace = Workspace(engines: [], storage: storage, shuttleReleases: releases)
        for name in ["storefront", "api", "web-app"] {
            _ = workspace.addProject(storage.appendingPathComponent(name))
        }
        await workspace.appBecameActive()
        #expect(workspace.shuttleRelease == Self.release)
        try await Self.render("sidebar-release") { SidebarView(workspace: workspace).frame(width: 256, height: 420) }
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
    let inEffect: SessionDefaults?

    init(id: String, name: String, builtInModes: [PermissionModeOption], supportsFast: Bool, reported: EngineCatalog?,
         advisory: String?, installed: EngineInstallation? = nil, inEffect: SessionDefaults? = nil,
         logo: EngineLogo? = nil) {
        self.installed = installed
        self.inEffect = inEffect
        descriptor = EngineDescriptor(
            id: EngineID(rawValue: id), displayName: name, cliName: id,
            capabilities: EngineCapabilities(acceptsInputMidTurn: false, canInterrupt: false, canStopTasks: false,
                                             changesModelInPlace: false, changesEffortInPlace: false,
                                             permissionModes: builtInModes,
                                             supportsFastMode: supportsFast, attachmentKinds: [],
                                             addsFoldersInPlace: false),
            bundledCatalog: .empty, logo: logo)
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
    func defaultsInEffect(model: String?) async -> SessionDefaults? { inEffect }
    func modeOption(for id: String) -> PermissionModeOption? {
        PermissionModeOption(id: id, name: "Named by the engine", summary: "", isReportedOnly: true)
    }
}
