import AppKit
import ShuttleCore
import ShuttleUI
import SwiftUI

// See docs/notes/implementation-notes.md#main-window
struct MainWindow: View {
    let workspace: Workspace
    let notices: InAppNotices
    let intake: AttachmentIntake
    let drafts: ComposerDrafts
    let commands: CommandRuns
    let search: SessionSearch
    /// Owned by the app delegate: a window's `nextResponder` doesn't retain it.
    let pasteFallback: ComposerPasteFallback

    @Environment(\.openSettings) private var openSettings
    @AppStorage(ThreadDensity.storageKey) private var density = ThreadDensity.defaultValue
    @AppStorage(activityPanelKey) private var activityPanelShown = true
    @State private var shown: ShownSession?
    /// See docs/notes/implementation-notes.md#switching-sessions
    @State private var isSwitchSlow = false
    @State private var reload = 0
    @State private var details = PanelDetails()
    @State private var ribbon = RibbonOnce()
    /// The finished checklists whose way into the message box is over.
    @State private var arrivals = 0
    /// Those whose list has folded away.
    @State private var folds = 0
    @State private var fullScreenTitle = FullScreenTitle()

    private struct ShownSession {
        let ref: SessionRef
        let controller: SessionController
        let fadesIn: Bool
    }

    private struct LoadKey: Equatable {
        let ref: SessionRef?
        let reload: Int
    }

    var body: some View {
        NavigationSplitView {
            SidebarView(workspace: workspace, notices: notices, advisories: advisories,
                        onDeleteFinished: { reload &+= 1 }, onSettings: { openSettings() },
                        onFork: { drafts.fill(workspace.fork($0)) }, onSearch: { search.opened() })
                .foregroundStyle(ShuttleTheme.text)
                .navigationSplitViewColumnWidth(min: 200, ideal: 256, max: 400)
        } detail: {
            detail
                .foregroundStyle(ShuttleTheme.text)
                .buttonBorderShape(.capsule)
                .background { ShuttleTheme.window.ignoresSafeArea() }
                .modifier(SessionTitle(workspace: workspace))
                .plainToolbar(hasThread: shown != nil && workspace.selection != nil)
                .toolbar {
                    ActivityToolbarItem(isActivityOn: $activityPanelShown, details: details,
                                        controller: shownController,
                                        isSwitching: shown?.ref != workspace.selection, place: shownPlace)
                }
        }
        .searchWindow(search)
        .asksAboutTrust(in: workspace)
        .environment(\.fullScreenTitle, fullScreenTitle)
        .frame(minWidth: 900, minHeight: 520)
        .background(WindowReader { window in
            pasteFallback.install(in: window)
            pasteFallback.target = pasteTarget
            fullScreenTitle.install(in: window)
        })
        .task { await workspace.refresh() }
        .onChange(of: workspace.selection, initial: true) { old, selection in
            details.closeAll()
            if arrivals != workspace.setupsFinished { (arrivals, folds) = (workspace.setupsFinished, workspace.setupsFinished) }
            if old != selection { search.closed() }
            if let selection { notices.dismiss(selection) } else { openStart(after: old) }
            if let old, old != selection { leave(old) }
        }
        .task(id: LoadKey(ref: workspace.selection, reload: reload + workspace.controllerChanges)) {
            await load(workspace.selection)
        }
    }

    @ViewBuilder
    private var detail: some View {
        if let shown, workspace.selection != nil {
            SessionDetail(workspace: workspace, notices: notices, ref: shown.ref, controller: shown.controller,
                          density: density, drafts: drafts, commands: commands, details: details, intake: intake,
                          engines: workspace.engineDescriptors, isLeaving: shown.ref != workspace.selection,
                          hidesThread: isSwitchSlow, fadesIn: shown.fadesIn, ribbon: ribbon,
                          isArriving: workspace.setupsFinished > arrivals, isFolding: workspace.setupsFinished > folds)
                .id(shown.ref)
                .overlay { SetupLayer(workspace: workspace, ref: shown.ref, controller: shown.controller, drafts: drafts,
                                      ribbon: ribbon) }
                .task(id: workspace.setupsFinished) {
                    guard workspace.setupsFinished > arrivals else { return }
                    try? await Task.sleep(for: .seconds(Arrival.begin))
                    folds = workspace.setupsFinished
                    try? await Task.sleep(for: .seconds(Arrival.end - Arrival.begin))
                    arrivals = workspace.setupsFinished
                }
        } else {
            Color.clear
        }
    }

    private var shownController: SessionController? {
        workspace.selection == nil ? nil : shown?.controller
    }

    private func shownPlace() -> SetupPlace {
        shown.map { workspace.setupPlace(of: $0.ref, controller: $0.controller, drafts: drafts) } ?? .none
    }

    private var advisories: [String] {
        workspace.shownEngines.compactMap { workspace.advisories[$0.id] }
    }

    private func pasteTarget() -> ComposerPasteTarget? {
        guard let shown, shown.ref == workspace.selection, shown.controller.canSend,
              shownPlace() == .none else { return nil }
        let draft = drafts.draft(for: shown.ref.sessionID)
        return ComposerPasteTarget(draft: draft, intake: intake,
                                   onExtraFolder: folderIntake(for: shown.controller, draft: draft,
                                                               hasNoFolder: workspace.isNoFolder(shown.ref)).take)
    }

    private func openStart(after old: SessionRef?) {
        guard let place = drafts.start else { return workspace.openStart(in: old?.projectID) }
        workspace.openStart(at: place)
        if let new = workspace.selection { drafts.openedStart(as: new.sessionID) }
    }

    private func leave(_ ref: SessionRef) {
        guard workspace.isUnusedStart(ref), drafts.draft(for: ref.sessionID).isUntouched else { return }
        workspace.dropStart(ref)
    }

    private func load(_ ref: SessionRef?) async {
        guard let ref else {
            shown = nil
            return
        }
        let slow = Task {
            try? await Task.sleep(for: .milliseconds(150))
            if !Task.isCancelled, workspace.selection == ref, shown?.ref != ref { isSwitchSlow = true }
        }
        let controller = await workspace.controller(for: ref)
        slow.cancel()
        guard !Task.isCancelled, workspace.selection == ref else { return }
        let replacesAnother = shown.map { $0.ref != ref } ?? false
        let fadesIn = replacesAnother && !isSwitchSlow
        workspace.threadShown(controller, of: ref)
        isSwitchSlow = false
        shown = ShownSession(ref: ref, controller: controller, fadesIn: fadesIn)
    }
}

private struct ContextReadingKey: Equatable {
    let controller: ObjectIdentifier
    let model: String?
}

/// Reads the session list in its own body: it changes every other second while an agent works.
private struct SessionTitle: ViewModifier {
    let workspace: Workspace

    func body(content: Content) -> some View {
        content.navigationTitle(title).navigationSubtitle(projectName)
    }

    private var title: String {
        guard let selection = workspace.selection else { return AppIdentity.current.name }
        return workspace.sessions[selection.projectID]?.first { $0.ref == selection }?.title
            ?? AppIdentity.current.name
    }

    private var projectName: String {
        guard let selection = workspace.selection, !workspace.needsFolder(selection) else { return "" }
        return workspace.sections.first { $0.id == selection.projectID }?.label ?? ""
    }
}

private extension Workspace {
    func folderPlace(of ref: SessionRef) -> FolderMenuItems.Place {
        needsFolder(ref) ? .unchosen : isNoFolder(ref) ? .noFolder : .folder
    }
}

private extension View {
    // See docs/notes/implementation-notes.md#title
    func plainToolbar(hasThread: Bool) -> some View {
        toolbarBackgroundVisibility(hasThread ? .automatic : .hidden, for: .windowToolbar)
    }
}

@MainActor
private func folderIntake(for controller: SessionController, draft: ComposerDraft, hasNoFolder: Bool) -> FolderIntake {
    FolderIntake(draft: draft, hasNoFolder: hasNoFolder) { folder in
        Task { await controller.addExtraFolder(folder) }
    }
}

struct ComposerActions {
    let addFiles: () -> Void
}

extension FocusedValues {
    @Entry var composerActions: ComposerActions?
}

private let activityPanelKey = "activityPanelShown"

private struct SessionDetail: View {
    let workspace: Workspace
    let notices: InAppNotices
    let ref: SessionRef
    let controller: SessionController
    let density: ThreadDensity
    let drafts: ComposerDrafts
    let commands: CommandRuns
    let details: PanelDetails
    let intake: AttachmentIntake
    let engines: [EngineDescriptor]
    /// Another session is loading: this one still shows, but nothing can reach it.
    let isLeaving: Bool
    let hidesThread: Bool
    let fadesIn: Bool
    let ribbon: RibbonOnce
    let isArriving: Bool
    /// The checklist still lies over the panel's place.
    let isFolding: Bool

    @AppStorage(activityPanelKey) private var activityPanelShown = true
    @State private var focusedTaskID: String?
    @State private var openMenu: ComposerMenu?
    @State private var approvalKeys = ApprovalKeyRouter()
    @State private var flight = SendFlight()
    private let folderActions = SystemFolderActions()

    private var model: SessionModel { controller.model }
    private var draftKey: String { ref.sessionID }
    private var capabilities: EngineCapabilities? { engines.first { $0.id == ref.engine }?.capabilities }

    private var sideChatNote: String { engines.first { $0.id == ref.engine }?.sideChatNote ?? "" }

    private var hasNoFolder: Bool { workspace.isNoFolder(ref) }

    private var commandFolder: URL {
        hasNoFolder ? FileManager.default.homeDirectoryForCurrentUser : controller.workFolder
    }

    private var isStart: Bool { !workspace.hasSavedHistory(ref) }

    private var catalog: EngineCatalog {
        let catalog = model.catalog ?? workspace.catalog(for: ref.engine, folder: controller.request.folder)
        return hasNoFolder ? catalog.withoutFolderCommands : catalog
    }

    var body: some View {
        let place = workspace.setupPlace(of: ref, controller: controller, drafts: drafts)
        let isSettingUp = place == .checklist || place == .blank
        SessionLayout(content: isSettingUp || isFolding ? .none : panelContent, moves: !isLeaving, isStart: isStart, isArriving: isArriving,
                      flight: flight) {
            ThreadView(controller: controller, density: density, skillNames: catalog.mentionableNames,
                       flight: flight, onShowTask: showTask,
                       onOpenFile: { details.show(.file($0, folder: controller.workFolder)) },
                       folderThread: workspace.sections.first { $0.id == ref.projectID }?.thread ?? .navy,
                       otherSessions: otherSessions, isStart: isStart, forks: forks, edit: place == .threadRow ? nil : drafts.edit(for: draftKey),
                       intake: intake, target: workspace.threadTarget.flatMap { $0.ref == ref ? $0 : nil },
                       onTarget: workspace.wentTo)
                .runsCommands(commands, showingIn: details, session: draftKey, folder: commandFolder)
                .signsIn(to: ToolServersSource(workspace: workspace, ref: ref, controller: controller)) {
                    openMenu = .plus(.toolServers)
                }
                .fadesUnderTitle()
                .overlay {
                    if !isSettingUp { StartSlot(isStart: isStart, isSessionLeaving: isLeaving, place: workspace.folderPlace(of: ref),
                              name: workspace.projects.first { $0.id == ref.projectID }?.chosenName,
                              controller: controller, ribbon: ribbon) {
                        openMenu = .folder
                    } }
                }
                .opacity(isLeaving && hidesThread ? 0 : 1)
                .fadesIn(fadesIn)
                .overlay(alignment: .top) { NoticePill(notices: notices, workspace: workspace) }
        } composer: {
            Group {
                switch place {
                case .none: composer
                case .threadRow: setupRow
                case .blank, .checklist: EmptyView()
                }
            }
            .disabled(isLeaving)
        } panel: {
            if details.current == nil {
                activityPanel
            } else {
                DetailPanel(details: details, density: density, currentTask: currentTask, loadTranscript: loadTranscript,
                            sideChat: SideChatPanel(chat: controller.sideChat, note: sideChatNote, onAddToChat: addToChat,
                                                    onContinue: continueSideChat),
                            onClose: closePanel)
                    .runsCommands(commands, showingIn: details, session: draftKey, folder: commandFolder, isInPanel: true)
                    .disabled(isLeaving)
            }
        }
        .task(id: ContextReadingKey(controller: ObjectIdentifier(controller), model: model.model)) {
            // Going through the list asks nothing.
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled, workspace.isShown(ref.engine) { await controller.loadSavedContext() }
        }
        .onChange(of: isLeaving) { flight.end() }
        .namesModels(from: catalog)
        .panelBack(in: details)
        .opensLocalFiles(in: controller.model.folders, pictures: controller.pictures)
        .allowsHitTesting(!isLeaving)
        .focusedSceneValue(\.composerActions,
                           controller.canSend && !isLeaving && place == .none ? ComposerActions(addFiles: addFiles) : nil)
    }

    private var otherSessions: OtherSessions {
        OtherSessions(isLinked: { workspace.session(for: $0, near: ref) != nil },
                      onOpen: { if let session = workspace.session(for: $0, near: ref) { workspace.open(session) } },
                      isPaused: workspace.isFamilyPaused(ref), onContinue: { workspace.continueFamily(of: ref) })
    }

    // MARK: - Forks

    private var forks: ThreadForks {
        let origin = workspace.origin(ofFork: ref)
        return ThreadForks(origin: origin.map { ForkedPart(title: $0.title, after: $0.after) }, onFork: fork,
                           onOpenOrigin: { if let origin { workspace.open(origin.ref) } })
    }

    private func fork(_ place: ForkPlace) {
        switch place {
        case .before(let messageID): drafts.fill(workspace.fork(ref, before: messageID))
        case .after(let turnID): workspace.fork(ref, before: model.messageOpening(after: turnID))
        }
    }

    // MARK: - Panel

    private var panelContent: PanelContent {
        if details.current != nil { return .detail }
        return activityPanelShown ? .activity : .none
    }

    private var activityPanel: some View {
        ActivityPanel(model: model, usage: usage,
                      reportsBackgroundTasks: capabilities?.reportsBackgroundTasks ?? true,
                      canStop: capabilities?.canStopTasks ?? false, focusedTaskID: $focusedTaskID,
                      onStop: stopTask, onOpen: { details.show(.task($0)) }, onClose: closePanel,
                      commands: RunningCommands(runs: commands, session: draftKey) { details.show(.command($0)) })
    }

    private var usage: [AgentUsage] {
        AgentUsage.groups(for: engines.filter { $0.id == ref.engine }, planUsage: workspace.planUsage)
    }

    private func closePanel() {
        activityPanelShown = details.close(isActivityOn: activityPanelShown)
    }

    // MARK: - Side chat

    private func openSideChat(asking question: String) {
        details.show(.sideChat)
        controller.sideChat.send(question)
    }

    private func addToChat(_ exchange: SideExchange) {
        drafts.draft(for: draftKey).append(paragraph: SideChatText.quoted(exchange))
    }

    private func continueSideChat() {
        let exchanges = controller.sideChat.exchanges
        let new = workspace.copySession(ref, title: SideChatText.title(exchanges))
        drafts.draft(for: new.sessionID).append(paragraph: SideChatText.opening(exchanges))
    }

    private func showTask(_ id: String) {
        details.closeAll()
        activityPanelShown = true
        focusedTaskID = id
    }

    private func stopTask(_ id: String) {
        Task { await controller.stopTask(id: id) }
    }

    private func currentTask(_ id: String) -> TaskItem? {
        model.tasks.first { $0.id == id }
    }

    private func loadTranscript(_ output: TaskOutput) async -> SessionController? {
        await workspace.transcriptController(for: output, of: ref)
    }

    @ViewBuilder private var setupRow: some View {
        if let engine = engines.first(where: { $0.id == ref.engine }), let agent = SetupAgent(engine, in: workspace) {
            SetupThreadRow(agent: agent, actions: .of(workspace))
                .padding(EdgeInsets(top: 12, leading: 24, bottom: 18, trailing: 24))
                .frame(maxWidth: .infinity)
        }
    }

    /// A message waits in the box while it can't go anywhere.
    private var onNeedsFolder: (() -> Void)? {
        if workspace.waitsForSetup(ref) { return { workspace.beginSetup() } }
        return workspace.needsFolder(ref) ? { openMenu = .folder } : nil
    }

    private var composer: some View {
        VStack(spacing: 0) {
            ApprovalSlot(controller: controller, keys: approvalKeys)
            MessageBox(controller: controller, catalog: catalog, intake: intake, drafts: drafts, draftKey: draftKey,
                       approvalKeys: approvalKeys, flight: flight,
                       onNeedsFolder: onNeedsFolder, onRoute: route, onExtraFolder: folders.take) {
                PlusMenu(menu: $openMenu, commands: catalog.commands,
                         toolServers: ToolServersSource(workspace: workspace, ref: ref, controller: controller),
                         onAddFiles: addFiles,
                         onAddFolder: chooseExtraFolder,
                         onPickCommand: { drafts.draft(for: draftKey).insert($0) })
            } bar: {
                ComposerBar {
                    FolderChip(menu: $openMenu, workspace: workspace, ref: ref, controller: controller,
                               actions: folderActions, onChangeFolder: changeFolder, onAddFolder: folders.take,
                               onRemoveFolder: removeExtraFolder)
                } mode: {
                    PermissionModeMenu(menu: $openMenu, modes: permissionModes,
                                       permissionMode: controller.permissionMode, onPickMode: setPermissionMode)
                    if model.hasMacApps { MacAppsChip(agentName: controller.agentName) { openMenu = .plus() } }
                } context: {
                    ContextMeter(menu: $openMenu, usage: model.contextUsage)
                } model: {
                    ModelChip(menu: $openMenu, workspace: workspace, ref: ref, controller: controller,
                              engines: workspace.menuEngines(for: ref.engine), catalog: catalog, onChangeEngine: changeEngine)
                }
            }
            .disabled(!controller.canSend)
        }
        .padding(EdgeInsets(top: 12, leading: 24, bottom: 18, trailing: 24))
        .frame(maxWidth: .infinity)
    }

    // MARK: - Menus

    private var permissionModes: [PermissionModeOption] {
        controller.permissionModes(in: catalog)
    }

    // MARK: - Actions

    private func route(_ route: CommandRoute) {
        switch route {
        case .send:
            break
        case .openModelPicker:
            openMenu = .model
        case .setModel(let value):
            Task { await controller.setModel(value) }
        case .toggleFast:
            let isOn = model.fastMode ?? false
            Task { await controller.setFastMode(!isOn) }
        case .openPermissionModes:
            openMenu = .permissionModes
        case .openCommandList:
            openMenu = .plus(.slashCommands)
        case .addFolder:
            folders.command(choose: chooseExtraFolder)
        case .newSession:
            workspace.selection = workspace.newSession(like: ref)
        case .openToolServers:
            openMenu = .plus(.toolServers)
        case .openSideChat(let question):
            openSideChat(asking: question)
        }
    }

    private func setPermissionMode(_ mode: String) {
        Task { await controller.setPermissionMode(mode) }
    }

    private func addFiles() {
        let draft = drafts.draft(for: draftKey)
        let folders = folders
        Task {
            let urls = await folderActions.chooseFiles()
            await draft.add(fileURLs: urls, intake: intake, onExtraFolder: folders.take)
        }
    }

    private func chooseExtraFolder() {
        let folders = folders
        Task {
            guard let folder = await folderActions.chooseFolder(prompt: "Add Folder") else { return }
            folders.take(folder)
        }
    }

    private var folders: FolderIntake {
        folderIntake(for: controller, draft: drafts.draft(for: draftKey), hasNoFolder: hasNoFolder)
    }

    private func removeExtraFolder(_ folder: URL) {
        Task { await controller.removeExtraFolder(folder) }
    }

    private func changeFolder(to folder: URL) {
        finish(workspace.changeFolder(of: ref, to: folder))
    }

    private func changeEngine(to engine: EngineID, model: String) {
        finish(workspace.changeEngine(of: ref, to: engine, model: model))
    }

    private func finish(_ change: SessionSwitch) {
        switch change {
        case .switched(let new):
            drafts.move(from: draftKey, to: new.sessionID)
        case .refused(let reason):
            // A folder panel may outlast this session's time on screen.
            drafts.draft(for: workspace.selection?.sessionID ?? draftKey).show(reason)
        }
    }
}

/// Reads the thread's items only while a card shows, so streaming doesn't rebuild the whole composer.
private struct ApprovalSlot: View {
    let controller: SessionController
    let keys: ApprovalKeyRouter

    private final class Host {
        weak var window: NSWindow?
    }

    @State private var host = Host()

    var body: some View {
        ApprovalStage(request: controller.model.pendingApprovals.first) { request in
            ApprovalView(request: request, agentName: controller.agentName, call: toolCall(for: request),
                         folder: controller.request.hasNoFolder ? nil : controller.workFolder,
                         keys: keys, chooseFolder: chooseFolder) { decision in
                Task { await controller.respond(to: request.id, with: decision) }
            }
            .background(WindowReader { [host] in host.window = $0 })
            .padding(.bottom, 10)
        }
    }

    private func chooseFolder() async -> URL? {
        guard let window = host.window else { return nil }
        return await SystemFolderActions().chooseFolder(prompt: "Choose", on: window)
    }

    private func toolCall(for request: ApprovalRequest) -> ToolCall? {
        guard let id = request.toolCallID else { return nil }
        for item in controller.model.items.reversed() {
            if case .tool(let call, _) = item, call.id == id { return call }
        }
        return nil
    }
}

/// The start, which stays a moment after the first message to leave.
private struct StartSlot: View {
    let isStart: Bool
    let isSessionLeaving: Bool
    let place: FolderMenuItems.Place
    let name: String?
    let controller: SessionController
    let ribbon: RibbonOnce
    let onChangeFolder: () -> Void

    @State private var isHere: Bool

    init(isStart: Bool, isSessionLeaving: Bool, place: FolderMenuItems.Place, name: String?,
         controller: SessionController, ribbon: RibbonOnce, onChangeFolder: @escaping () -> Void) {
        self.isStart = isStart
        self.isSessionLeaving = isSessionLeaving
        self.place = place
        self.name = name
        self.controller = controller
        self.ribbon = ribbon
        self.onChangeFolder = onChangeFolder
        _isHere = State(initialValue: isStart)
    }

    var body: some View {
        Group {
            if isStart || isHere {
                SessionStart(place: place, folder: controller.request.folder, name: name,
                             agentName: controller.agentName, problem: SessionStart.problem(in: controller.model),
                             ribbon: ribbon, isLeaving: !isStart, counts: !isSessionLeaving,
                             onChangeFolder: onChangeFolder)
            }
        }
        .task(id: isStart) {
            if !isStart { try? await Task.sleep(for: SessionStart.leavingTime) }
            if !Task.isCancelled { isHere = isStart }
        }
    }
}

/// Reads the thread's items in its own body, so streaming doesn't rebuild the whole composer.
private struct FolderChip: View {
    @Binding var menu: ComposerMenu?
    let workspace: Workspace
    let ref: SessionRef
    let controller: SessionController
    let actions: any FolderActions
    let onChangeFolder: (URL) -> Void
    let onAddFolder: (URL) -> Void
    let onRemoveFolder: (URL) -> Void

    var body: some View {
        FolderMenu(menu: $menu, items: items, actions: actions, onChangeFolder: onChangeFolder,
                   onAddFolder: onAddFolder, onRemoveFolder: onRemoveFolder,
                   onNoFolder: { onChangeFolder(workspace.noFolder.folder) })
    }

    private var items: FolderMenuItems {
        FolderMenuItems(folder: controller.workFolder, label: workspace.folderLabel(of: ref),
                        place: workspace.folderPlace(of: ref), extraFolders: controller.model.extraFolders,
                        recentFolders: workspace.recentFolders, isUnsent: !workspace.hasSavedHistory(ref),
                        thread: { workspace.thread(of: $0 == controller.workFolder ? controller.request.folder : $0) },
                        chosenName: { workspace.chosenName(of: $0) })
    }
}

private struct ModelChip: View {
    @Binding var menu: ComposerMenu?
    let workspace: Workspace
    let ref: SessionRef
    let controller: SessionController
    let engines: [EngineDescriptor]
    /// The session's own.
    let catalog: EngineCatalog
    let onChangeEngine: (EngineID, String) -> Void

    private var model: SessionModel { controller.model }

    var body: some View {
        ModelPicker(menu: $menu, items: items, effort: model.effort, fastMode: model.fastMode,
                    fastUnavailableReason: model.fastUnavailableReason,
                    onPickModel: pick,
                    onPickEffort: { level in Task { await controller.setEffort(level) } },
                    onSetFast: { on in Task { await controller.setFastMode(on) } })
    }

    private var items: ModelMenuItems {
        ModelMenuItems(groups: engines.map(group), current: model.model ?? controller.request.model,
                       engine: ref.engine, isLocked: workspace.hasSavedHistory(ref))
    }

    private func group(for engine: EngineDescriptor) -> ModelGroup {
        let catalog = engine.id == ref.engine
            ? catalog : workspace.catalog(for: engine.id, folder: controller.request.folder)
        return ModelGroup(engine: engine.id, title: engine.displayName, current: catalog.current, more: catalog.more)
    }

    private func pick(_ row: ModelMenuItems.Row) {
        if row.engine == ref.engine {
            Task { await controller.setModel(row.model.id) }
        } else {
            onChangeEngine(row.engine, row.model.id)
        }
    }
}

private struct ActivityToolbarItem: ToolbarContent {
    @Binding var isActivityOn: Bool
    let details: PanelDetails
    let controller: SessionController?
    let isSwitching: Bool
    let place: () -> SetupPlace

    var body: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) { sideChat }
            .sharedBackgroundVisibility(.hidden)
        ToolbarItem(placement: .primaryAction) { activity }
            .sharedBackgroundVisibility(.hidden)
    }

    private var sideChat: some View {
        NotInSetup(place: place) { place in
            SideChatToolbarChip(details: details)
                .disabled(controller == nil || isSwitching || place == .threadRow)
        }
    }

    private var activity: some View {
        NotInSetup(place: place) { _ in
            ActivityCount(isActivityOn: $isActivityOn, details: details, controller: controller)
        }
    }
}

/// Reads the place in its own body, so the window isn't drawn again with it.
private struct NotInSetup<Content: View>: View {
    let place: () -> SetupPlace
    @ViewBuilder let content: (SetupPlace) -> Content

    var body: some View {
        let place = place()
        if place != .checklist, place != .blank { content(place) }
    }
}

/// Reads the running tasks and the open detail in its own body, so neither rebuilds the window.
private struct ActivityCount: View {
    @Binding var isActivityOn: Bool
    let details: PanelDetails
    let controller: SessionController?

    var body: some View {
        ActivityToolbarChip(isOn: Binding(get: { isActivityOn && details.current == nil },
                                          set: { _ in isActivityOn = details.toggleActivity(isShown: isActivityOn) }),
                            running: controller?.model.runningTasks.count ?? 0)
    }
}
