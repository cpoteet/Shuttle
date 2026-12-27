// Copied from Clarc (https://github.com/ttnear/Clarc), Clarc/Views/Sidebar/ProjectSidebarView.swift and RenameProjectSheet in ProjectListView.swift, Apache License 2.0. Changed: Workspace data, session refs as selection, rename sheet, delete confirmation, running-session refusals, menu commands, reordering, no pin, completed filter or session id copy.

import AppKit
import ShuttleCore
import SwiftUI

public struct SidebarActions {
    public let newSession: () -> Void
    public let focusSearch: () -> Void
}

extension FocusedValues {
    @Entry public var sidebarActions: SidebarActions?
}

public struct SidebarView: View {
    private let workspace: Workspace
    private let notices: InAppNotices
    private let advisories: [String]
    private let onDeleteFinished: () -> Void
    private let onSettings: () -> Void
    private let onFork: (SessionRef) -> Void

    @AppStorage("sidebarExpandedProjects") private var expandedProjectsJSON = "[]"
    /// By session id.
    @AppStorage("sidebarOpenParents") private var openParentsJSON = "[]"

    @State private var searchText = ""
    @State private var searchFocusRequest = 0
    @State private var limits: [UUID: Int] = [:]
    @State private var familyLimits: [String: Int] = [:]
    @State private var finishedLimit = SidebarSessions.short
    @State private var renaming: SidebarSession?
    @State private var renameText = ""
    @State private var deleting: SidebarSession?
    @State private var refusal: String?
    @State private var failure: String?
    @State private var lastAddedProjectID: UUID?
    @State private var folderDrag = FolderDrag()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(workspace: Workspace, notices: InAppNotices = InAppNotices(), advisories: [String] = [],
                onDeleteFinished: @escaping () -> Void = {}, onSettings: @escaping () -> Void = {},
                onFork: @escaping (SessionRef) -> Void = { _ in }) {
        self.workspace = workspace
        self.notices = notices
        self.advisories = advisories
        self.onDeleteFinished = onDeleteFinished
        self.onSettings = onSettings
        self.onFork = onFork
    }

    public var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 10) {
                newSessionRow
                searchRow
            }
            .padding(.horizontal, 10)
            .padding(.top, 8)
            .padding(.bottom, 8)

            sectionList

            Hairline()
            SidebarFooter(updates: workspace.updates, advisories: advisories, onAddProject: addProject,
                          onSettings: onSettings)
        }
        .background { SidebarSurface() }
        .focusedSceneValue(\.sidebarActions, SidebarActions(newSession: newSession,
                                                            focusSearch: { searchFocusRequest &+= 1 }))
        .onChange(of: chosenProjectID, initial: true) { _, id in
            if let id { setExpanded(id, true) }
        }
        .onChange(of: shownSelection, initial: true) { _, shown in
            if let parent = shown.parent { setOpen(parent.sessionID, true) }
        }
        .onChange(of: workspace.links) { old, new in
            for (child, link) in new where old[child] == nil { openParent(of: child, link: link) }
        }
        .sheet(item: $renaming) { session in
            RenameSessionSheet(title: $renameText) {
                workspace.rename(session.ref, to: renameText)
            }
        }
        .alert(deletionTitle, isPresented: isPresent($deleting), presenting: deleting) { session in
            Button("Delete", role: .destructive) { delete(session) }
            Button("Cancel", role: .cancel) {}
        } message: { session in
            Text(verbatim: deletionNote(for: session.ref))
        }
        .alert(refusal ?? "", isPresented: isPresent($refusal)) {
            Button("OK", role: .cancel) {}
        }
        .alert("Couldn’t delete the session.", isPresented: isPresent($failure), presenting: failure) { _ in
            Button("OK", role: .cancel) {}
        } message: { message in
            Text(verbatim: message)
        }
    }

    // MARK: - Rows

    private var newSessionRow: some View {
        Button(action: newSession) {
            HStack(spacing: 8) {
                Image(systemName: "plus")
                    .frame(width: 14)
                Text("New session")
                Spacer(minLength: 0)
            }
            .font(.system(size: TypeSize.body, weight: .medium))
            .foregroundStyle(ActivityPalette.text)
            .padding(.horizontal, 10)
            .frame(height: 30)
        }
        .buttonStyle(SidebarRowStyle(shape: Self.controlShape))
        .help("New session (⌘N)")
    }

    private var searchRow: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.symbol(12, .medium))
                .foregroundStyle(ActivityPalette.value)
                .frame(width: 14)
                .accessibilityHidden(true)
            SidebarSearchField(text: $searchText, focusRequest: searchFocusRequest)
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(ActivityPalette.searchField, in: Self.controlShape)
        .contentShape(Self.controlShape)
        .onTapGesture { searchFocusRequest &+= 1 }
    }

    private static let controlShape = Corner.shape(Corner.row)

    private var sectionList: some View {
        let grouped = workspace.filtered(searchText)
        let searching = !searchText.allSatisfy(\.isWhitespace)
        let visibleSections = searching
            ? workspace.sections.filter { !(grouped[$0.id] ?? []).isEmpty }
            : workspace.sections

        return List(selection: selectionBinding) {
            if !searching {
                StatusArea(workspace: workspace, notices: notices, finishedLimit: finishedLimit,
                           onFinishedLimit: { finishedLimit = $0 }, menu: sessionContextMenu)
            }
            if searching && visibleSections.isEmpty {
                Text("No matching sessions")
                    .foregroundStyle(ActivityPalette.secondary)
                    .selectionDisabled()
            }
            ForEach(visibleSections) { project in
                let isExpanded = searching || expandedProjects.contains(project.id)
                let dropArea = dropArea(project.id, isLast: project.id == visibleSections.last?.id)
                SectionHeader(project: project, workspace: workspace, isExpanded: isExpanded,
                              followsStatusArea: !searching && project.id == visibleSections.first?.id,
                              canMove: !searching, dropArea: dropArea,
                              onToggle: { if !searching { toggleExpanded(project.id) } },
                              onNewSession: { startSession(in: project.id) })
                    .selectionDisabled()
                    .contextMenu { projectContextMenu(project, canMove: !searching) }
                if isExpanded {
                    SectionRows(sessions: grouped[project.id] ?? [], workspace: workspace, searching: searching,
                                limit: limits[project.id] ?? SidebarSessions.short,
                                folds: folds, onLimit: { limits[project.id] = $0 },
                                onFamilyLimit: { familyLimits[$0.sessionID] = $1 },
                                onToggle: { toggleOpen($0.sessionID) }, dropArea: dropArea,
                                menu: sessionContextMenu)
                }
            }
        }
        .listStyle(.sidebar)
        .environment(\.defaultMinListRowHeight, 1)
        .environment(\.sidebarRowSize, .small)
        .scrollContentBackground(.hidden)
        .plainSelection()
        .overlay {
            FolderDropFloor(drag: folderDrag, landing: {
                let ids = workspace.sections.map(\.id)
                return folderDrag.dragged.flatMap { ids.contains($0) && ids.last != $0 ? .end : nil }
            }, onDrop: dropFolder)
        }
    }

    // MARK: - Folder order

    private func dropArea(_ id: UUID, isLast: Bool) -> FolderDropArea {
        FolderDropArea(id: id, isLast: isLast, drag: folderDrag, landing: { row, y in
            guard let dragged = folderDrag.dragged else { return nil }
            return FolderOrder.landing(of: dragged, over: id, row: row, y: y, in: folderBlocks)
        }, onDrop: dropFolder)
    }

    private var folderBlocks: [FolderOrder.Block] {
        let expanded = expandedProjects
        return workspace.sections.map { section in
            guard expanded.contains(section.id) else { return FolderOrder.Block(id: section.id, rows: 0) }
            let list = SidebarSessions(workspace.sessions[section.id] ?? [], in: workspace,
                                       limit: limits[section.id] ?? SidebarSessions.short, folds: folds)
            return FolderOrder.Block(id: section.id, rows: list.rowCount)
        }
    }

    private func dropFolder() -> Bool {
        guard let drop = folderDrag.drop() else { return false }
        moveFolder(drop.id, to: drop.landing)
        return true
    }

    private func moveFolder(_ id: UUID, to landing: FolderOrder.Landing) {
        withAnimation(Motion.move.move(reduceMotion: reduceMotion)) { workspace.moveSection(id, before: landing.next) }
    }

    // MARK: - Context menus

    @ViewBuilder
    private func sessionContextMenu(_ session: SidebarSession) -> some View {
        Button("Rename") {
            renameText = session.title
            renaming = session
        }
        Button("Fork") { onFork(session.ref) }
            .disabled(workspace.isDeleting(session.ref) || !workspace.hasSavedHistory(session.ref))
        switch workspace.status(of: session.ref) {
        case .finished, .failed: Button("Mark as Read") { workspace.markRead(session.ref) }
        case .idle: Button("Mark as Unread") { workspace.markUnread(session.ref) }
        case .approval, .question, .working: EmptyView()
        }
        if let (app, url) = workspace.companionLink(to: session.ref),
           NSWorkspace.shared.urlForApplication(toOpen: url) != nil {
            Button("Open in \(app.name)") { open(session.ref, at: url) }
                .disabled(workspace.isDeleting(session.ref))
        }
        Divider()
        Button("Delete…", role: .destructive) {
            if workspace.canDelete(session.ref) {
                deleting = session
            } else if !workspace.isDeleting(session.ref) {
                refusal = Self.stopBeforeDeleting
            }
        }
        .disabled(workspace.isDeleting(session.ref))
    }

    @ViewBuilder
    private func projectContextMenu(_ project: Project, canMove: Bool) -> some View {
        Button("New Session") { startSession(in: project.id) }
        if canMove {
            let ids = workspace.sections.map(\.id)
            Divider()
            moveButton("Move Up", project.id, to: FolderOrder.up(project.id, in: ids))
            moveButton("Move Down", project.id, to: FolderOrder.down(project.id, in: ids))
        }
        if project.id != Project.noFolderID {
            Divider()
            Button("Remove project from sidebar") {
                guard workspace.canRemoveProject(project.id) else {
                    refusal = Self.stopBeforeRemoving
                    return
                }
                Task {
                    do {
                        try await workspace.removeProject(project.id)
                    } catch {
                        refusal = Self.stopBeforeRemoving
                    }
                }
            }
        }
    }

    private func moveButton(_ title: LocalizedStringKey, _ id: UUID, to landing: FolderOrder.Landing?) -> some View {
        Button(title) { if let landing { moveFolder(id, to: landing) } }
            .disabled(landing == nil)
    }

    // MARK: - Actions

    private static let stopBeforeDeleting = "Stop the session before deleting it."
    private static let stopBeforeOpening = "Wait for the session to finish, or stop it, before opening it in another app."
    private static let stopBeforeRemoving = "Stop the session before removing the project."

    private var deletionTitle: String {
        "Delete “\(deleting?.title ?? "")”?"
    }

    private func deletionNote(for ref: SessionRef) -> String {
        guard workspace.hasSavedHistory(ref) else { return "It has no saved history." }
        return workspace.engineDescriptors.first { $0.id == ref.engine }?.deletedHistoryNote ?? ""
    }

    private func newSession() {
        if let section = SidebarSessions.newSessionSection(selected: chosenProjectID, lastAdded: lastAddedProjectID,
                                                           projects: workspace.projects.map(\.id)) {
            startSession(in: section)
        } else {
            searchText = ""
            workspace.openStart()
        }
    }

    /// The selected session's, once it has one.
    private var chosenProjectID: UUID? {
        workspace.selection.flatMap { workspace.needsFolder($0) ? nil : $0.projectID }
    }

    private func addProject() {
        guard let folder = Self.chooseFolder() else { return }
        let project = workspace.addProject(folder)
        lastAddedProjectID = project.id
        setExpanded(project.id, true)
        Task { await workspace.refresh() }
    }

    private func startSession(in projectID: UUID) {
        searchText = ""
        setExpanded(projectID, true)
        workspace.selection = workspace.newSession(in: projectID, engine: workspace.newSessionEngine)
    }

    private func delete(_ session: SidebarSession) {
        Task {
            do {
                try await workspace.delete(session.ref)
            } catch is SessionIsRunning {
                if !workspace.isDeleting(session.ref) { refusal = Self.stopBeforeDeleting }
            } catch {
                failure = error.localizedDescription
            }
            onDeleteFinished()
        }
    }

    private func open(_ ref: SessionRef, at url: URL) {
        Task {
            do {
                try await workspace.releaseForCompanion(ref)
                NSWorkspace.shared.open(url)
            } catch {
                refusal = Self.stopBeforeOpening
            }
        }
    }

    private static func chooseFolder() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Add Project"
        guard panel.runModal() == .OK else { return nil }
        return panel.url
    }

    private var selectionBinding: Binding<SessionRef?> {
        Binding(
            get: { workspace.selection },
            set: { ref in
                guard let ref, ref != workspace.selection else { return }
                workspace.selection = ref
            }
        )
    }

    private func isPresent<Value>(_ value: Binding<Value?>) -> Binding<Bool> {
        Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
    }

    // MARK: - Expansion

    private var expandedProjects: Set<UUID> {
        Set(Self.strings(in: expandedProjectsJSON).compactMap(UUID.init(uuidString:)))
    }

    private func setExpanded(_ id: UUID, _ expanded: Bool) {
        var set = expandedProjects
        guard set.contains(id) != expanded else { return }
        if expanded { set.insert(id) } else { set.remove(id) }
        if let json = Self.json(set.map(\.uuidString)) { expandedProjectsJSON = json }
    }

    private static func strings(in json: String) -> [String] {
        (try? JSONDecoder().decode([String].self, from: Data(json.utf8))) ?? []
    }

    private static func json(_ strings: [String]) -> String? {
        (try? JSONEncoder().encode(strings.sorted())).flatMap { String(data: $0, encoding: .utf8) }
    }

    private func toggleExpanded(_ id: UUID) {
        withAnimation(Motion.move.move(reduceMotion: reduceMotion)) {
            setExpanded(id, !expandedProjects.contains(id))
        }
    }

    // MARK: - Open parents

    private var folds: SidebarSessions.Folds {
        SidebarSessions.Folds(open: Set(Self.strings(in: openParentsJSON)), limits: familyLimits)
    }

    private func setOpen(_ id: String, _ isOpen: Bool) {
        var open = folds.open
        guard open.contains(id) != isOpen else { return }
        if isOpen { open.insert(id) } else { open.remove(id) }
        if let json = Self.json(Array(open)) { openParentsJSON = json }
    }

    private func toggleOpen(_ id: String) {
        withAnimation(Motion.move.move(reduceMotion: reduceMotion)) { setOpen(id, !folds.open.contains(id)) }
    }

    private func openParent(of child: String, link: SessionLink) {
        let row = workspace.sessions.values.joined().first { $0.ref.sessionID == child }
        setOpen(row?.parent?.sessionID ?? link.parentID, true)
    }

    /// Changes when the selected session, opened again or not, may be hidden in a closed parent.
    private struct ShownSelection: Equatable {
        let ref: SessionRef?
        let parent: SessionRef?
        let openCount: Int
    }

    private var shownSelection: ShownSelection {
        let ref = workspace.selection
        let row = ref.flatMap { ref in workspace.sessions[ref.projectID]?.first { $0.ref == ref } }
        return ShownSelection(ref: ref, parent: row?.parent, openCount: workspace.openCount)
    }
}

// MARK: - Section rows

private extension SidebarSessions {
    @MainActor
    init(_ sessions: [SidebarSession], in workspace: Workspace, limit: Int, folds: Folds, isSearching: Bool = false) {
        self.init(sessions, limit: limit, isSearching: isSearching, folds: folds) {
            $0 == workspace.selection || workspace.isActive($0)
        }
    }
}

/// Its own view, so a session that starts working redraws only its section.
private struct SectionRows<RowMenu: View>: View {
    let sessions: [SidebarSession]
    let workspace: Workspace
    let searching: Bool
    let limit: Int
    let folds: SidebarSessions.Folds
    let onLimit: (Int) -> Void
    let onFamilyLimit: (SessionRef, Int) -> Void
    let onToggle: (SessionRef) -> Void
    let dropArea: FolderDropArea
    let menu: (SidebarSession) -> RowMenu

    var body: some View {
        let list = SidebarSessions(sessions, in: workspace, limit: limit, folds: folds,
                                   isSearching: searching)
        let count = list.rowCount

        if sessions.isEmpty {
            Text("No sessions yet")
                .font(.system(size: TypeSize.body))
                .foregroundStyle(ActivityPalette.secondary)
                .padding(.leading, SidebarMetrics.icon + SidebarMetrics.iconGap)
                .frame(maxWidth: .infinity, minHeight: SidebarMetrics.folderRow, maxHeight: SidebarMetrics.folderRow,
                       alignment: .leading)
                .folderRowDrop(dropArea, row: 1, of: count)
                .sidebarRow()
                .selectionDisabled()
        }
        ForEach(Array(list.lines.enumerated()), id: \.element.id) { index, line in
            switch line {
            case .session(let session):
                row(SessionRow(session: session, workspace: workspace), index + 1, of: count)
            case .parent(let session, let isOpen, let inside):
                let fold = SessionFold(isOpen: isOpen, inside: inside) { onToggle(session.ref) }
                row(SessionRow(session: session, workspace: workspace, fold: fold), index + 1, of: count)
            case .child(let session):
                row(SessionRow(session: session, workspace: workspace, isChild: true), index + 1, of: count)
            case .more(let parent, let limit):
                LengthRow(title: "Show more", isChild: true, dropArea: dropArea, row: index + 1, count: count) {
                    onFamilyLimit(parent, limit)
                }
            case .fewer(let parent, let limit):
                LengthRow(title: "Show fewer", isChild: true, dropArea: dropArea, row: index + 1, count: count) {
                    onFamilyLimit(parent, limit)
                }
            }
        }
        LengthRows(list: list, onLimit: onLimit, dropArea: dropArea)
    }

    private func row(_ row: SessionRow, _ index: Int, of count: Int) -> some View {
        row
            .folderRowDrop(dropArea, row: index, of: count)
            .sidebarRow()
            .listRowBackground(SelectedRowFill(workspace: workspace, ref: row.session.ref))
            .tag(row.session.ref)
            .contextMenu { menu(row.session) }
    }
}

struct LengthRows: View {
    let list: SidebarSessions
    let onLimit: (Int) -> Void
    var dropArea: FolderDropArea?

    var body: some View {
        let count = list.rowCount
        if let more = list.moreLimit {
            LengthRow(title: "Show more", dropArea: dropArea, row: list.fewerLimit == nil ? count : count - 1,
                      count: count) { onLimit(more) }
        }
        if let fewer = list.fewerLimit {
            LengthRow(title: "Show fewer", dropArea: dropArea, row: count, count: count) { onLimit(fewer) }
        }
    }
}

private struct LengthRow: View {
    let title: LocalizedStringKey
    var isChild = false
    let dropArea: FolderDropArea?
    let row: Int
    let count: Int
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: TypeSize.small))
                .foregroundStyle(ActivityPalette.secondary)
                .padding(.leading, isChild ? 2 * SidebarMetrics.indent : SidebarMetrics.indent)
                .frame(maxWidth: .infinity, minHeight: SidebarMetrics.folderRow, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .folderRowDrop(dropArea, row: row, of: count)
        .sidebarRow()
        .selectionDisabled()
    }
}

// MARK: - Section header

private struct SectionHeader: View {
    let project: Project
    let workspace: Workspace
    let isExpanded: Bool
    let followsStatusArea: Bool
    let canMove: Bool
    let dropArea: FolderDropArea
    let onToggle: () -> Void
    let onNewSession: () -> Void

    @State private var isHovering = false

    var body: some View {
        if project.id == Project.noFolderID {
            header(newSession: "New session without a folder")
        } else {
            header(newSession: "New session in \(project.name)")
                .help(project.folder.path(percentEncoded: false))
        }
    }

    private func header(newSession: String) -> some View {
        VStack(spacing: 0) {
            if followsStatusArea { StatusAreaDivider(workspace: workspace) }
            row(newSession: newSession)
                .padding(.top, SidebarMetrics.folderGap)
                .folderHeadingDrop(dropArea, isClosed: !isExpanded)
        }
        .sidebarRow()
    }

    private func row(newSession: String) -> some View {
        HStack(spacing: 4) {
            Button(action: onToggle) {
                HStack(spacing: SidebarMetrics.iconGap) {
                    ThreadMark(thread: project.thread ?? .navy)
                    Text(verbatim: project.name)
                        .font(.heading(TypeSize.body))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Image(systemName: "chevron.right")
                        .font(.symbol(9, .semibold))
                        .foregroundStyle(ActivityPalette.secondary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .frame(width: 10)
                        .opacity(isExpanded && !isHovering ? 0 : 1)
                        .animation(Motion.quick.fade(), value: isHovering)
                        .accessibilityHidden(true)
                    Spacer(minLength: 4)
                    if !isExpanded { ClosedSectionCount(workspace: workspace, projectID: project.id) }
                }
                .foregroundStyle(ActivityPalette.text)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .folderDrag(dropArea.drag, id: project.id, isOn: canMove)
            .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
            Button(action: onNewSession) {
                Image(systemName: "plus")
                    .foregroundStyle(ActivityPalette.secondary)
            }
            .buttonStyle(.borderless)
            .help(newSession)
            .accessibilityLabel(newSession)
            .opacity(isHovering ? 1 : 0)
            .animation(Motion.quick.fade(), value: isHovering)
        }
        .frame(height: SidebarMetrics.folderRow)
        .onHover { isHovering = $0 }
    }
}

private struct ClosedSectionCount: View {
    let workspace: Workspace
    let projectID: UUID

    var body: some View {
        if let text = StatusLook.folderCount(workspace.needsYouCount(in: projectID)) {
            Text(verbatim: text)
                .font(.system(size: SidebarMetrics.small))
                .foregroundStyle(ActivityPalette.waiting)
        }
    }
}

// MARK: - Rename sheet

private struct RenameSessionSheet: View {
    @Binding var title: String
    let onConfirm: () -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 20) {
            Text("Rename Session")
                .font(.headline)

            TextField("Title", text: $title, prompt: Text("Leave empty to use the agent’s title"))
                .textFieldStyle(.roundedBorder)
                .frame(width: 280)
                .onSubmit(confirm)

            HStack(spacing: 12) {
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Rename", action: confirm)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
    }

    private func confirm() {
        onConfirm()
        dismiss()
    }
}

// MARK: - Search field

/// `focusRequest` changes move keyboard focus into the field.
private struct SidebarSearchField: NSViewRepresentable {
    @Binding var text: String
    var focusRequest: Int

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.placeholderString = "Search sessions"
        field.delegate = context.coordinator
        field.sendsSearchStringImmediately = true
        field.font = .systemFont(ofSize: TypeSize.body)
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        (field.cell as? NSSearchFieldCell)?.searchButtonCell = nil
        context.coordinator.lastFocusRequest = focusRequest
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.text = $text
        if field.stringValue != text { field.stringValue = text }
        if context.coordinator.lastFocusRequest != focusRequest {
            context.coordinator.lastFocusRequest = focusRequest
            DispatchQueue.main.async { field.window?.makeFirstResponder(field) }
        }
    }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var text: Binding<String>
        var lastFocusRequest = 0

        init(text: Binding<String>) { self.text = text }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSSearchField else { return }
            text.wrappedValue = field.stringValue
        }
    }
}
