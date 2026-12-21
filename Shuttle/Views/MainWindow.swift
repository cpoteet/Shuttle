import AppKit
import ShuttleCore
import ShuttleUI
import SwiftUI

// See docs/notes/implementation-notes.md#main-window
struct MainWindow: View {
    let workspace: Workspace
    let intake: AttachmentIntake
    /// Owned by the app delegate: a window's `nextResponder` doesn't retain it.
    let pasteFallback: ComposerPasteFallback

    @AppStorage(ThreadDensity.storageKey) private var density = ThreadDensity.defaultValue
    @AppStorage(activityPanelKey) private var activityPanelShown = true
    @State private var shown: ShownSession?
    @State private var reload = 0
    @State private var drafts = ComposerDrafts()

    private struct ShownSession {
        let ref: SessionRef
        let controller: SessionController
    }

    private struct LoadKey: Equatable {
        let ref: SessionRef?
        let reload: Int
    }

    var body: some View {
        NavigationSplitView {
            SidebarView(workspace: workspace, onDeleteFinished: { reload &+= 1 })
                .navigationSplitViewColumnWidth(min: 200, ideal: 256, max: 400)
        } detail: {
            detail
                .navigationTitle(title)
                .navigationSubtitle(projectName)
                .toolbar {
                    TasksToolbarItem(isOn: $activityPanelShown, controller: shownController)
                }
        }
        .frame(minWidth: 900, minHeight: 520)
        .background(WindowReader { window in
            pasteFallback.install(in: window)
            pasteFallback.target = pasteTarget
        })
        .task { await workspace.refresh() }
        .task(id: LoadKey(ref: workspace.selection, reload: reload)) {
            await load(workspace.selection)
        }
    }

    @ViewBuilder
    private var detail: some View {
        if let shown, shown.ref == workspace.selection {
            SessionDetail(workspace: workspace, ref: shown.ref, controller: shown.controller, density: density,
                          drafts: drafts, intake: intake, engines: workspace.engineDescriptors)
                .id(shown.ref)
        } else if workspace.selection == nil {
            Text("Choose a session or press ⌘N.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Color.clear
        }
    }

    private var shownController: SessionController? {
        guard let shown, shown.ref == workspace.selection else { return nil }
        return shown.controller
    }

    private var title: String {
        guard let selection = workspace.selection else { return "Shuttle" }
        return workspace.sessions[selection.projectID]?.first { $0.ref == selection }?.title ?? "Shuttle"
    }

    private var projectName: String {
        guard let selection = workspace.selection else { return "" }
        return workspace.projects.first { $0.id == selection.projectID }?.name ?? ""
    }

    private func pasteTarget() -> ComposerPasteTarget? {
        guard let shown, shown.ref == workspace.selection, shown.controller.canSend else { return nil }
        let controller = shown.controller
        return ComposerPasteTarget(draft: drafts.draft(for: shown.ref.sessionID), intake: intake) { folder in
            Task { await controller.addExtraFolder(folder) }
        }
    }

    private func load(_ ref: SessionRef?) async {
        guard let ref else {
            shown = nil
            return
        }
        if shown?.ref != ref { shown = nil }
        let controller = await workspace.controller(for: ref)
        guard !Task.isCancelled, workspace.selection == ref else { return }
        shown = ShownSession(ref: ref, controller: controller)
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
    let ref: SessionRef
    let controller: SessionController
    let density: ThreadDensity
    let drafts: ComposerDrafts
    let intake: AttachmentIntake
    let engines: [EngineDescriptor]

    private static let threadMinWidth: CGFloat = 420

    @AppStorage(activityPanelKey) private var activityPanelShown = true
    @State private var focusedTaskID: String?
    @State private var openTask: TaskItem?
    @State private var openMenu: ComposerMenu?
    @State private var approvalKeys = ApprovalKeyRouter()
    private let folderActions = SystemFolderActions()

    private var model: SessionModel { controller.model }
    private var draftKey: String { ref.sessionID }
    private var capabilities: EngineCapabilities? { engines.first { $0.id == ref.engine }?.capabilities }

    private var catalog: EngineCatalog {
        model.catalog ?? workspace.catalog(for: ref.engine, folder: controller.request.folder)
    }

    var body: some View {
        GeometryReader { proxy in
            let docksPanel = proxy.size.width >= Self.threadMinWidth + ActivityPanel.width
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    ThreadView(controller: controller, density: density, onShowTask: showTask)
                        .frame(minHeight: 120)
                    composer
                        .layoutPriority(1)
                }
                .frame(minWidth: Self.threadMinWidth, maxWidth: .infinity, maxHeight: .infinity)
                if activityPanelShown && docksPanel {
                    activityPanel
                }
            }
            .overlay(alignment: .trailing) {
                if activityPanelShown && !docksPanel {
                    activityPanel
                }
            }
        }
        .focusedSceneValue(\.composerActions, controller.canSend ? ComposerActions(addFiles: addFiles) : nil)
        .sheet(item: $openTask) { task in
            TaskOutputSheet(task: task, currentTask: { currentTask(task.id) }, loadTranscript: loadTranscript,
                            onClose: { openTask = nil })
        }
    }

    // MARK: - Activity

    private var activityPanel: some View {
        ActivityPanel(model: model, usage: AgentUsage.groups(for: engines, planUsage: workspace.planUsage),
                      reportsBackgroundTasks: capabilities?.reportsBackgroundTasks ?? true,
                      canStop: capabilities?.canStopTasks ?? false, focusedTaskID: $focusedTaskID,
                      onStop: stopTask, onOpen: { openTask = $0 }, onClose: { activityPanelShown = false })
    }

    private func showTask(_ id: String) {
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

    private var composer: some View {
        VStack(spacing: 0) {
            ApprovalSlot(controller: controller, keys: approvalKeys)
            MessageBox(controller: controller, catalog: catalog, intake: intake, drafts: drafts, draftKey: draftKey,
                       approvalKeys: approvalKeys, onRoute: route, onExtraFolder: addExtraFolder) {
                PlusMenu(menu: $openMenu, modes: permissionModes, permissionMode: permissionMode,
                         commands: catalog.commands, onAddFiles: addFiles, onAddFolder: chooseExtraFolder,
                         onPickCommand: { drafts.draft(for: draftKey).insert($0) }, onPickMode: setPermissionMode)
            } bar: {
                ComposerBar {
                    FolderMenu(menu: $openMenu, items: folderItems, actions: folderActions,
                               onChangeFolder: changeFolder, onAddFolder: addExtraFolder)
                } mode: {
                    PermissionModeMenu(menu: $openMenu, modes: permissionModes, permissionMode: permissionMode,
                                       onPickMode: setPermissionMode)
                } context: {
                    ContextMeterPlaceholder()
                } model: {
                    ModelChip(menu: $openMenu, workspace: workspace, ref: ref, controller: controller, engines: engines,
                              catalog: catalog, onChangeEngine: changeEngine)
                }
            }
            .disabled(!controller.canSend)
        }
        .padding(EdgeInsets(top: 12, leading: 24, bottom: 18, trailing: 24))
        .frame(maxWidth: .infinity)
    }

    // MARK: - Menus

    private var permissionModes: [PermissionModeOption] {
        catalog.modes(fallback: capabilities?.permissionModes ?? [])
    }

    private var permissionMode: String? {
        model.permissionMode ?? controller.request.permissionMode
    }

    private var folderItems: FolderMenuItems {
        FolderMenuItems(folder: controller.request.folder, extraFolders: model.extraFolders,
                        recentFolders: workspace.recentFolders)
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
            chooseExtraFolder()
        case .newSession:
            workspace.selection = workspace.newSession(like: ref)
        }
    }

    private func setPermissionMode(_ mode: String) {
        Task { await controller.setPermissionMode(mode) }
    }

    private func addFiles() {
        let draft = drafts.draft(for: draftKey)
        Task {
            let urls = await folderActions.chooseFiles()
            await draft.add(fileURLs: urls, intake: intake, onExtraFolder: addExtraFolder)
        }
    }

    private func chooseExtraFolder() {
        Task {
            guard let folder = await folderActions.chooseFolder(prompt: "Add Folder") else { return }
            await controller.addExtraFolder(folder)
        }
    }

    private func addExtraFolder(_ folder: URL) {
        Task { await controller.addExtraFolder(folder) }
    }

    private func changeFolder(to folder: URL) {
        let new = workspace.changeFolder(of: ref, to: folder)
        drafts.move(from: draftKey, to: new.sessionID)
    }

    private func changeEngine(to engine: EngineID, model: String) {
        let new = workspace.changeEngine(of: ref, to: engine, model: model)
        drafts.move(from: draftKey, to: new.sessionID)
    }
}

/// Reads the thread's items only while a card shows, so streaming doesn't rebuild the whole composer.
private struct ApprovalSlot: View {
    let controller: SessionController
    let keys: ApprovalKeyRouter

    var body: some View {
        if let request = controller.model.pendingApprovals.first {
            ApprovalView(request: request, agentName: controller.agentName, call: toolCall(for: request),
                         keys: keys) { decision in
                Task { await controller.respond(to: request.id, with: decision) }
            }
            .padding(.bottom, 10)
        }
    }

    private func toolCall(for request: ApprovalRequest) -> ToolCall? {
        guard let id = request.toolCallID else { return nil }
        for item in controller.model.items.reversed() {
            if case .tool(let call, _) = item, call.id == id { return call }
        }
        return nil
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

private struct TasksToolbarItem: ToolbarContent {
    @Binding var isOn: Bool
    let controller: SessionController?

    var body: some ToolbarContent {
        if #available(macOS 26.0, *) {
            ToolbarItem(placement: .primaryAction) { chip }
                .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .primaryAction) { chip }
        }
    }

    private var chip: some View {
        TasksCount(isOn: $isOn, controller: controller)
    }
}

/// Reads the running tasks in its own body, so task events don't rebuild the window.
private struct TasksCount: View {
    @Binding var isOn: Bool
    let controller: SessionController?

    var body: some View {
        TasksToolbarChip(isOn: $isOn, running: controller?.model.runningTasks.count ?? 0)
    }
}

/// Reports the hosting window once, when the view first lands in one.
private struct WindowReader: NSViewRepresentable {
    let onWindow: (NSWindow) -> Void

    func makeNSView(context: Context) -> WindowReportingView {
        WindowReportingView(onWindow: onWindow)
    }

    func updateNSView(_ view: WindowReportingView, context: Context) {}
}

private final class WindowReportingView: NSView {
    private let onWindow: (NSWindow) -> Void
    private weak var reported: NSWindow?

    init(onWindow: @escaping (NSWindow) -> Void) {
        self.onWindow = onWindow
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window, window !== reported else { return }
        reported = window
        onWindow(window)
    }
}
