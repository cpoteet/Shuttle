import AppKit
import ShuttleCore
import ShuttleUI
import SwiftUI

// See docs/notes/implementation-notes.md#main-window
struct MainWindow: View {
    let workspace: Workspace
    let engine: EngineDescriptor

    @AppStorage(ThreadDensity.storageKey) private var density = ThreadDensity.defaultValue
    @State private var shown: ShownSession?
    @State private var reload = 0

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
            SidebarView(workspace: workspace, newSessionEngine: engine.id,
                        newSessionPermissionMode: Self.newSessionPermissionMode, onDeleteFinished: { reload &+= 1 })
                .navigationSplitViewColumnWidth(min: 200, ideal: 256, max: 400)
        } detail: {
            detail
                .navigationTitle(title)
                .navigationSubtitle(projectName)
        }
        .frame(minWidth: 900, minHeight: 520)
        .background(WindowReader { window in
            window.setFrameUsingName(Self.frameName)
            window.setFrameAutosaveName(Self.frameName)
        })
        .task { await workspace.refresh() }
        .task(id: LoadKey(ref: workspace.selection, reload: reload)) {
            await load(workspace.selection)
        }
    }

    private static let frameName = "ShuttleMain"
    private static let newSessionPermissionMode = "auto"

    @ViewBuilder
    private var detail: some View {
        if let shown, shown.ref == workspace.selection {
            SessionDetail(controller: shown.controller, density: density,
                          permissionModes: shown.ref.engine == engine.id ? engine.capabilities.permissionModes : [])
                .id(shown.ref)
        } else if workspace.selection == nil {
            Text("Choose a session or press ⌘N.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Color.clear
        }
    }

    private var title: String {
        guard let selection = workspace.selection else { return "Shuttle" }
        return workspace.sessions[selection.projectID]?.first { $0.ref == selection }?.title ?? "Shuttle"
    }

    private var projectName: String {
        guard let selection = workspace.selection else { return "" }
        return workspace.projects.first { $0.id == selection.projectID }?.name ?? ""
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

private struct SessionDetail: View {
    let controller: SessionController
    let density: ThreadDensity
    let permissionModes: [PermissionModeOption]

    private var model: SessionModel { controller.model }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                ThreadView(controller: controller, density: density)
                Divider()
                VStack(spacing: 8) {
                    if let request = model.pendingApprovals.first {
                        DevApprovalCard(request: request) { decision in
                            Task { await controller.respond(to: request.id, with: decision) }
                        }
                        .id(request.id)
                    }
                    DevControlsBar(controller: controller, permissionModes: permissionModes)
                    MessageField(controller: controller)
                }
                .padding()
            }
            .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            DevActivityView(controller: controller)
        }
    }
}

private struct MessageField: View {
    let controller: SessionController

    @State private var draft = ""

    var body: some View {
        HStack {
            TextField("Message", text: $draft)
                .onSubmit(send)
            Button("Send", action: send)
                .disabled(!canSubmit)
        }
        .disabled(!controller.canSend)
    }

    private var trimmedDraft: String {
        draft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canSubmit: Bool {
        controller.canSend && !trimmedDraft.isEmpty
    }

    private func send() {
        guard canSubmit else { return }
        let text = trimmedDraft
        draft = ""
        Task { await controller.send(text) }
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
