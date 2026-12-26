import Foundation
import Testing
@testable import ShuttleCore

@MainActor
final class WorkspaceDefaultsTests {
    private let storage = FileManager.default.temporaryDirectory
        .appending(path: "ShuttleWorkspaceDefaultsTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    private let folderA = URL(fileURLWithPath: "/tmp/shuttle-defaults/a", isDirectory: true)
    private let folderB = URL(fileURLWithPath: "/tmp/shuttle-defaults/b", isDirectory: true)
    private let engine = AgentsFakeEngine(id: .fake, displayName: "A", bundledCatalog: catalog)
    private let other = AgentsFakeEngine(id: .otherFake, displayName: "B", bundledCatalog: catalog)

    private static let catalog = EngineCatalog(
        current: [model("big", efforts: ["low", "high"], fast: true), model("small", efforts: ["low"], fast: false)],
        more: [model("old", efforts: ["max"], fast: false)], commands: [])

    private static func model(_ id: String, efforts: [String], fast: Bool) -> ModelOption {
        ModelOption(id: id, displayName: id, summary: nil, resolvedID: "agent-\(id)", effortLevels: efforts,
                    supportsFast: fast, isRecommended: false)
    }

    deinit {
        try? FileManager.default.removeItem(at: storage)
    }

    private func makeWorkspace(_ engines: [any AgentEngine]? = nil) -> Workspace {
        Workspace(engines: engines ?? [engine, other], storage: storage)
    }

    private func waitUntil(_ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(2)
        while !condition() && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    /// The request a session made with `defaults` opens with.
    private func launched(_ defaults: SessionDefaults, on engine: AgentsFakeEngine) async throws -> SessionRequest {
        let workspace = makeWorkspace([engine])
        let project = workspace.addProject(folderA)
        workspace.setDefaults(defaults, for: engine.descriptor.id)
        let opened = engine.requests.count
        _ = workspace.newSession(in: project.id, engine: engine.descriptor.id)
        await waitUntil { engine.requests.count > opened }
        workspace.terminateAllNow()
        try #require(engine.requests.count == opened + 1)
        return engine.requests[opened]
    }

    private func settings(_ request: SessionRequest) -> SessionDefaults {
        SessionDefaults(model: request.model, effort: request.effort, permissionMode: request.permissionMode,
                        fastMode: request.fastMode)
    }

    @Test func newSessionTakesDefaults() async throws {
        let defaults = SessionDefaults(model: "big", effort: "high", permissionMode: "ro", fastMode: true)
        #expect(settings(try await launched(defaults, on: engine)) == defaults)

        let workspace = makeWorkspace()
        let ref = workspace.newSession(in: try #require(workspace.projects.first).id, engine: .fake)
        let controller = await workspace.controller(for: ref)
        #expect(controller.model.permissionMode == "ro")
        #expect(controller.model.effort == "high")
        workspace.terminateAllNow()
    }

    @Test func unsetDefaultsSendNothing() async throws {
        #expect(settings(try await launched(SessionDefaults(), on: engine)) == SessionDefaults())
        let workspace = makeWorkspace()
        workspace.setDefaults(SessionDefaults(permissionMode: "ro"), for: .otherFake)
        #expect(workspace.defaults(for: .fake) == SessionDefaults())
    }

    @Test func changeEngineAppliesTargetDefaults() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        workspace.setDefaults(SessionDefaults(model: "big", effort: "high", permissionMode: "a-mode"), for: .fake)
        workspace.setDefaults(SessionDefaults(model: "small", effort: "high", permissionMode: "ro", fastMode: true),
                              for: .otherFake)

        for (picked, effort, fast) in [("big", "high" as String?, true as Bool?), ("small", nil, nil)] {
            let old = workspace.newSession(in: project.id, engine: .fake)
            let controller = await workspace.controller(for: old)
            await controller.startOrWaitForOpen()
            await controller.addExtraFolder(folderB)
            let opened = other.requests.count
            let new = try #require(workspace.changeEngine(of: old, to: .otherFake, model: picked).ref)
            let shown = await workspace.controller(for: new).model.permissionMode
            #expect(shown == "ro")
            await waitUntil { other.requests.count > opened }
            let request = try #require(other.requests.last)
            #expect(settings(request) == SessionDefaults(model: picked, effort: effort, permissionMode: "ro",
                                                         fastMode: fast))
            #expect(request.extraFolders == [folderB])
        }
        workspace.terminateAllNow()
    }

    @Test func unlistedDefaultModelIsNotSent() async throws {
        let gone = SessionDefaults(model: "gone", effort: "low", permissionMode: "ro", fastMode: true)
        #expect(settings(try await launched(gone, on: engine))
            == SessionDefaults(effort: "low", permissionMode: "ro", fastMode: true))

        let older = SessionDefaults(model: "old", effort: "max")
        #expect(settings(try await launched(older, on: engine)) == older)

        let unknown = AgentsFakeEngine(id: .fake)
        #expect(settings(try await launched(gone, on: unknown))
            == SessionDefaults(model: "gone", permissionMode: "ro", fastMode: true))
    }

    @Test func effortNotListedByPickedModelIsNotSent() async throws {
        #expect(settings(try await launched(SessionDefaults(model: "small", effort: "high"), on: engine))
            == SessionDefaults(model: "small"))
        #expect(settings(try await launched(SessionDefaults(effort: "high"), on: engine)) == SessionDefaults())
        #expect(settings(try await launched(SessionDefaults(effort: "low"), on: engine))
            == SessionDefaults(effort: "low"))
    }

    @Test func fastModeIsNotTurnedOnForAModelWithoutIt() async throws {
        #expect(settings(try await launched(SessionDefaults(model: "small", fastMode: true), on: engine))
            == SessionDefaults(model: "small"))
        let off = SessionDefaults(model: "small", fastMode: false)
        #expect(settings(try await launched(off, on: engine)) == off)
    }

    @Test func defaultModeIsAlwaysSent() async throws {
        let listed = AgentsFakeEngine(id: .fake, bundledCatalog: EngineCatalog(
            current: [], more: [], commands: [],
            permissionModes: [PermissionModeOption(id: "ws", name: "Workspace", summary: "Edits files")]))
        for engine in [engine, listed] {
            #expect(try await launched(SessionDefaults(permissionMode: "gone-mode"), on: engine).permissionMode
                == "gone-mode")
        }
    }

    @Test func historySessionIgnoresDefaults() async throws {
        engine.list("saved", in: folderA)
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        workspace.setDefaults(SessionDefaults(model: "big", effort: "high", permissionMode: "ro", fastMode: true),
                              for: .fake)
        await workspace.refresh()
        let ref = SessionRef(engine: .fake, sessionID: "saved", projectID: project.id)
        #expect(settings(await workspace.controller(for: ref).request) == SessionDefaults())
    }

    @Test func clearKeepsTheSessionsOwnSettings() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        workspace.setDefaults(SessionDefaults(model: "big", effort: "high", permissionMode: "ro"), for: .fake)
        let ref = workspace.newSession(in: project.id, engine: .fake)
        await workspace.controller(for: ref).setPermissionMode("ws")
        workspace.setDefaults(SessionDefaults(model: "small", permissionMode: "plan"), for: .fake)

        let own = SessionDefaults(model: "big", effort: "high", permissionMode: "ws")
        let cleared = workspace.newSession(like: ref)
        #expect(settings(await workspace.controller(for: cleared).request) == own)
        let moved = try #require(workspace.changeFolder(of: ref, to: folderB).ref)
        #expect(settings(await workspace.controller(for: moved).request) == own)
        workspace.terminateAllNow()
    }

    // MARK: - The mode of a copied session

    enum Route: CaseIterable { case clear, changeFolder }

    /// The mode a copy of a saved session opens in; history shows "looser", the agent's config "config", and an opened
    /// one reports "live".
    private func copiedMode(_ route: Route, opened: Bool, resumeMode: String?, defaultMode: String?,
                            picked: String? = nil) async throws -> String? {
        engine.list("saved", in: folderA)
        engine.setHistory([.event(.permissionModeChanged("looser"))], of: "saved")
        engine.setResumeMode(resumeMode)
        engine.setModeInEffect("config")
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        workspace.setDefaults(SessionDefaults(permissionMode: defaultMode), for: .fake)
        await workspace.refresh()
        let ref = SessionRef(engine: .fake, sessionID: "saved", projectID: project.id)
        workspace.selection = ref
        let controller = await workspace.controller(for: ref)
        await waitUntil { controller.permissionMode == resumeMode ?? "config" }
        #expect(controller.permissionMode == resumeMode ?? "config")
        if opened {
            await controller.start()
            engine.opened[0].emit(.permissionModeChanged("live"))
            await waitUntil { controller.model.permissionMode == "live" }
            #expect(controller.model.permissionMode == "live")
        }
        if let picked { await controller.setPermissionMode(picked) }
        let before = engine.requests.count
        switch route {
        case .clear: _ = workspace.newSession(like: ref)
        case .changeFolder: _ = try #require(workspace.changeFolder(of: ref, to: folderB).ref)
        }
        await waitUntil { engine.requests.count > before }
        workspace.terminateAllNow()
        try #require(engine.requests.count == before + 1)
        #expect(engine.requests[before].resumeSessionID == nil)
        if picked == nil { #expect(controller.request.permissionMode == nil) }
        return engine.requests[before].permissionMode
    }

    @Test(arguments: Route.allCases, [false, true])
    func aCopyTakesTheModeTheAgentResumesIn(route: Route, opened: Bool) async throws {
        #expect(try await copiedMode(route, opened: opened, resumeMode: "ws", defaultMode: "ro") == "ws")
    }

    @Test(arguments: Route.allCases)
    func aCopyTakesTheModeBeneathTheAnsweredOne(route: Route) async throws {
        engine.list("saved", in: folderA)
        engine.setResumeMode("plan", beneath: "ro")
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        await workspace.refresh()
        let ref = SessionRef(engine: .fake, sessionID: "saved", projectID: project.id)
        workspace.selection = ref
        let controller = await workspace.controller(for: ref)
        let copy = switch route {
        case .clear: workspace.newSession(like: ref)
        case .changeFolder: try #require(workspace.changeFolder(of: ref, to: folderB).ref)
        }
        let request = await workspace.controller(for: copy).request
        #expect(request.permissionMode == "plan" && request.previousPermissionMode == "ro")

        // Change folder moves the selection, which drops the unopened session's controller.
        guard route == .clear else { return workspace.terminateAllNow() }
        await controller.setPermissionMode("ws")
        let picked = await workspace.controller(for: workspace.newSession(like: ref)).request
        #expect(picked.permissionMode == "ws" && picked.previousPermissionMode == "plan")
        workspace.terminateAllNow()
    }

    @Test(arguments: [false, true])
    func pickingTheAnsweredModeAgainKeepsTheOneBeneath(opened: Bool) async throws {
        engine.list("saved", in: folderA)
        engine.setResumeMode("plan", beneath: "ro")
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        await workspace.refresh()
        let ref = SessionRef(engine: .fake, sessionID: "saved", projectID: project.id)
        workspace.selection = ref
        let controller = await workspace.controller(for: ref)
        if opened { await controller.start() }
        await controller.setPermissionMode("plan")
        #expect(controller.request.permissionMode == "plan" && controller.request.previousPermissionMode == "ro")
        let copy = await workspace.controller(for: workspace.newSession(like: ref)).request
        #expect(copy.permissionMode == "plan" && copy.previousPermissionMode == "ro")
        workspace.terminateAllNow()
    }

    @Test(arguments: Route.allCases, [false, true])
    func aCopyPrefersThePickedMode(route: Route, opened: Bool) async throws {
        #expect(try await copiedMode(route, opened: opened, resumeMode: "ws", defaultMode: "ro", picked: "plan")
            == "plan")
    }

    @Test(arguments: Route.allCases, [false, true])
    func aCopyFallsBackToTheDefaultMode(route: Route, opened: Bool) async throws {
        #expect(try await copiedMode(route, opened: opened, resumeMode: nil, defaultMode: "ro") == "ro")
    }

    @Test(arguments: Route.allCases, [false, true])
    func aCopyWithNothingKnownSendsNoMode(route: Route, opened: Bool) async throws {
        #expect(try await copiedMode(route, opened: opened, resumeMode: nil, defaultMode: nil) == nil)
    }

    @Test func theModeBeforeThePickedOneIsSavedAndCopiedWithIt() async throws {
        engine.list("saved", in: folderA)
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        await workspace.refresh()
        let ref = SessionRef(engine: .fake, sessionID: "saved", projectID: project.id)
        workspace.selection = ref
        let controller = await workspace.controller(for: ref)
        await controller.setPermissionMode("ro")
        await controller.setPermissionMode("plan")

        let reloaded = makeWorkspace()
        #expect(await reloaded.controller(for: ref).request.previousPermissionMode == "ro")
        let cleared = await reloaded.controller(for: reloaded.newSession(like: ref)).request
        #expect(cleared.permissionMode == "plan" && cleared.previousPermissionMode == "ro")
        let moved = try #require(reloaded.changeFolder(of: ref, to: folderB).ref)
        #expect(await reloaded.controller(for: moved).request.previousPermissionMode == "ro")
        workspace.terminateAllNow()
        reloaded.terminateAllNow()
    }

    @Test func aWrongTypedPreviousModeReadsAsNone() throws {
        let saved = Data(#"{"permissionMode": "plan", "previousPermissionMode": 7}"#.utf8)
        let request = try JSONDecoder().decode(SessionSettings.self, from: saved).request(folder: folderA)
        #expect(request.permissionMode == "plan" && request.previousPermissionMode == nil)
    }

    @Test func droppedFoldersAreSavedButNotCopied() async throws {
        engine.list("saved", in: folderA)
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        await workspace.refresh()
        let ref = SessionRef(engine: .fake, sessionID: "saved", projectID: project.id)
        workspace.selection = ref
        let controller = await workspace.controller(for: ref)
        await controller.addExtraFolder(folderB)
        await controller.removeExtraFolder(folderB)

        let reloaded = makeWorkspace()
        let again = await reloaded.controller(for: ref)
        #expect(again.request.droppedFolders == [folderB])
        let cleared = reloaded.newSession(like: ref)
        #expect(await reloaded.controller(for: cleared).request.droppedFolders == [])

        await again.send("hi")
        #expect(engine.requests.last { $0.resumeSessionID == "saved" }?.droppedFolders == [folderB])
        #expect(await makeWorkspace().controller(for: ref).request.droppedFolders == [])
        workspace.terminateAllNow()
        reloaded.terminateAllNow()
    }

    @Test func settingsWithoutDroppedFoldersReadAsNone() throws {
        let settings = try JSONDecoder().decode(SessionSettings.self, from: Data(#"{"model": "big"}"#.utf8))
        #expect(settings.model == "big")
        #expect(settings.request(folder: folderA).droppedFolders == [])
    }

    @Test func defaultsSurviveRelaunch() async throws {
        let defaults = SessionDefaults(model: "big", effort: "high", permissionMode: "ro", fastMode: false)
        makeWorkspace().setDefaults(defaults, for: .fake)
        #expect(makeWorkspace().defaults(for: .fake) == defaults)
        #expect(makeWorkspace().defaults(for: .otherFake) == SessionDefaults())

        makeWorkspace().setDefaults(SessionDefaults(), for: .fake)
        #expect(makeWorkspace().defaults(for: .fake) == SessionDefaults())
        #expect(try !storedText().contains("\"fake\""))
    }

    @Test func defaultsOfAnUnknownEngineAreKept() async throws {
        let defaults = SessionDefaults(permissionMode: "ro")
        makeWorkspace().setDefaults(defaults, for: .otherFake)

        let without = makeWorkspace([engine])
        without.setDefaults(SessionDefaults(effort: "low"), for: .fake)
        _ = without.addProject(folderA)

        #expect(makeWorkspace().defaults(for: .otherFake) == defaults)
        #expect(makeWorkspace().defaults(for: .fake) == SessionDefaults(effort: "low"))
    }

    @Test(arguments: [#"["odd"]"#, #"7"#, #"{"fake": 7}"#, #"{"fake": {"permissionMode": 7}}"#])
    func wrongTypedDefaultsReadAsNone(value: String) throws {
        let project = makeWorkspace().addProject(folderA)
        try store(defaults: value)
        let workspace = makeWorkspace()
        #expect(workspace.projects == [project])
        #expect(workspace.defaults(for: .fake) == SessionDefaults())
    }

    @Test func aWrongTypedDefaultCostsNoOther() throws {
        _ = makeWorkspace().addProject(folderA)
        try store(defaults: #"{"fake": {"model": 7, "permissionMode": "ro"}, "other-fake": {"effort": "low"}, "x": 1}"#)
        let workspace = makeWorkspace()
        #expect(workspace.defaults(for: .fake) == SessionDefaults(permissionMode: "ro"))
        #expect(workspace.defaults(for: .otherFake) == SessionDefaults(effort: "low"))
    }

    // MARK: - Values in effect

    private static let general = SessionDefaults(model: "agent-big", effort: "high", permissionMode: "ask",
                                                 fastMode: true)

    @Test func effortFollowsTheChosenModel() async {
        let forSmall = SessionDefaults(model: "agent-small", effort: "low", permissionMode: "x", fastMode: false)
        engine.setInEffect([nil: Self.general, "small": forSmall])
        let workspace = makeWorkspace()
        #expect(workspace.defaultsInEffect.isEmpty)
        await workspace.refreshDefaultsInEffect()
        #expect(workspace.defaultsInEffect == [.fake: Self.general])
        #expect(engine.inEffectModels == [nil])

        workspace.setDefaults(SessionDefaults(model: "small"), for: .fake)
        await workspace.refreshDefaultsInEffect(of: .fake)
        #expect(Set(engine.inEffectModels.dropFirst()) == [nil, "small"])
        var expected = Self.general
        expected.effort = "low"
        #expect(workspace.defaultsInEffect == [.fake: expected])
        #expect(other.inEffectModels == [nil])
    }

    @Test func aModelThatIsNotSentIsNotAskedAbout() async {
        engine.setInEffect([nil: Self.general])
        let workspace = makeWorkspace()
        workspace.setDefaults(SessionDefaults(model: "gone"), for: .fake)
        await workspace.refreshDefaultsInEffect(of: .fake)
        #expect(Set(engine.inEffectModels) == [nil])
        #expect(workspace.defaultsInEffect[.fake] == Self.general)
    }

    @Test func aFailedReadShowsNoValue() async {
        engine.setInEffect([nil: Self.general, "small": SessionDefaults(effort: "low")])
        let workspace = makeWorkspace()
        await workspace.refreshDefaultsInEffect()

        engine.holdInEffect()
        workspace.setDefaults(SessionDefaults(model: "small"), for: .fake)
        var withoutEffort = Self.general
        withoutEffort.effort = nil
        #expect(workspace.defaultsInEffect[.fake] == withoutEffort)
        engine.releaseInEffect()
        await waitUntil { workspace.defaultsInEffect[.fake]?.effort == "low" }
        #expect(workspace.defaultsInEffect[.fake]?.effort == "low")

        engine.setInEffect([:])
        await workspace.refreshDefaultsInEffect()
        #expect(workspace.defaultsInEffect[.fake] == nil)
    }

    @Test func onlyAModelChangeRereads() async {
        engine.setInEffect([nil: Self.general])
        let workspace = makeWorkspace()
        workspace.setDefaults(SessionDefaults(effort: "low", permissionMode: "ro", fastMode: true), for: .fake)
        await workspace.refreshDefaultsInEffect(of: .otherFake)
        #expect(engine.inEffectModels.isEmpty)
        workspace.setDefaults(SessionDefaults(model: "big"), for: .fake)
        await waitUntil { engine.inEffectModels.count == 2 }
        #expect(Set(engine.inEffectModels) == [nil, "big"])
    }

    @Test func anOlderReadingNeverReplacesANewerOne() async {
        engine.setInEffect([nil: SessionDefaults(model: "older")])
        engine.holdInEffect()
        let workspace = makeWorkspace()
        let older = Task { await workspace.refreshDefaultsInEffect(of: .fake) }
        await waitUntil { engine.heldInEffect == 1 }
        engine.setInEffect([nil: SessionDefaults(model: "newer")])
        let newer = Task { await workspace.refreshDefaultsInEffect(of: .fake) }
        await waitUntil { engine.heldInEffect == 2 }
        engine.releaseNewestInEffect()
        await newer.value
        await waitUntil { workspace.defaultsInEffect[.fake]?.model == "newer" }
        #expect(workspace.defaultsInEffect[.fake]?.model == "newer")
        #expect(engine.heldInEffect == 1)
        engine.releaseInEffect()
        await older.value
        #expect(workspace.defaultsInEffect[.fake]?.model == "newer")
    }

    @Test func aReadingArrivesAfterItsCallerIsCancelled() async {
        engine.setInEffect([nil: Self.general])
        engine.holdInEffect()
        let workspace = makeWorkspace()
        let caller = Task { await workspace.refreshDefaultsInEffect(of: .fake) }
        await waitUntil { engine.inEffectModels.count == 1 }
        caller.cancel()
        engine.releaseInEffect()
        await waitUntil { workspace.defaultsInEffect[.fake] != nil }
        #expect(workspace.defaultsInEffect[.fake] == Self.general)
    }

    @Test func aModeIsNamedByTheCatalogThenTheEngine() {
        let listed = PermissionModeOption(id: "ws", name: "Workspace", summary: "Edits files")
        let agent = AgentsFakeEngine(id: .fake, bundledCatalog: EngineCatalog(current: [], more: [], commands: [],
                                                                              permissionModes: [listed]))
        let workspace = makeWorkspace([agent])
        #expect(workspace.modeOption(for: "ws", engine: .fake) == listed)
        #expect(workspace.modeOption(for: "other", engine: .fake) == nil)
        #expect(workspace.modeOption(for: "ws", engine: .otherFake) == nil)
    }

    private var file: URL { storage.appending(path: "workspace.json") }

    private func storedText() throws -> String { try String(contentsOf: file, encoding: .utf8) }

    private func store(defaults: String) throws {
        var object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        object["defaults"] = try JSONSerialization.jsonObject(with: Data(defaults.utf8), options: .fragmentsAllowed)
        try JSONSerialization.data(withJSONObject: object).write(to: file)
    }
}
