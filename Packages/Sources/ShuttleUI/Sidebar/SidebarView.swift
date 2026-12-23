// Copied from Clarc (https://github.com/ttnear/Clarc), Clarc/Views/Sidebar/ProjectSidebarView.swift and RenameProjectSheet in ProjectListView.swift, Apache License 2.0. Changed: Workspace data, session refs as selection, rename sheet, delete confirmation, running-session refusals, menu commands, no pin, completed filter or session id copy.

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
    private let advisories: [String]
    private let onDeleteFinished: () -> Void
    private let onSettings: () -> Void

    @AppStorage("sidebarExpandedProjects") private var expandedProjectsJSON = "[]"

    @State private var searchText = ""
    @State private var searchFocusRequest = 0
    @State private var limits: [UUID: Int] = [:]
    @State private var renaming: SidebarSession?
    @State private var renameText = ""
    @State private var deleting: SidebarSession?
    @State private var refusal: String?
    @State private var failure: String?
    @State private var lastAddedProjectID: UUID?

    public init(workspace: Workspace, advisories: [String] = [], onDeleteFinished: @escaping () -> Void = {},
                onSettings: @escaping () -> Void = {}) {
        self.workspace = workspace
        self.advisories = advisories
        self.onDeleteFinished = onDeleteFinished
        self.onSettings = onSettings
    }

    public var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 14) {
                newSessionRow
                searchRow
            }
            .padding(.horizontal, 10)
            .padding(.top, 6)
            .padding(.bottom, 8)

            sectionList

            Divider()
            SidebarFooter(updates: workspace.updates, advisories: advisories, onAddProject: addProject,
                          onSettings: onSettings)
        }
        .focusedSceneValue(\.sidebarActions, SidebarActions(newSession: newSession,
                                                            focusSearch: { searchFocusRequest &+= 1 }))
        .onChange(of: workspace.selection?.projectID, initial: true) { _, id in
            if let id { setExpanded(id, true) }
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
                Spacer(minLength: 8)
                Text(verbatim: "⌘N")
                    .font(.system(size: 12))
                    .foregroundStyle(ActivityPalette.secondary)
                    .accessibilityHidden(true)
            }
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(ActivityPalette.text)
            .padding(.horizontal, 10)
            .frame(height: 34)
            .background(ActivityPalette.sidebarButton, in: Self.controlShape)
            .overlay(Self.controlShape.strokeBorder(ActivityPalette.outline))
            .contentShape(Self.controlShape)
        }
        .buttonStyle(.plain)
        .help("New session (⌘N)")
    }

    private var searchRow: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .medium))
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

    private static let controlShape = RoundedRectangle(cornerRadius: 8, style: .continuous)

    private var sectionList: some View {
        let grouped = workspace.filtered(searchText)
        let searching = !searchText.allSatisfy(\.isWhitespace)
        let visibleSections = searching
            ? workspace.sections.filter { !(grouped[$0.id] ?? []).isEmpty }
            : workspace.sections

        return List(selection: selectionBinding) {
            if searching && visibleSections.isEmpty {
                Text("No matching sessions")
                    .foregroundStyle(.secondary)
                    .selectionDisabled()
            }
            ForEach(visibleSections) { project in
                DisclosureGroup(isExpanded: expansionBinding(for: project.id, forced: searching)) {
                    SectionRows(sessions: grouped[project.id] ?? [], workspace: workspace, searching: searching,
                                limit: limits[project.id] ?? SidebarSessions.short,
                                onLimit: { limits[project.id] = $0 },
                                menu: sessionContextMenu)
                } label: {
                    SectionHeader(project: project,
                                  onToggle: { toggleExpanded(project.id) },
                                  onNewSession: { startSession(in: project.id) })
                        .selectionDisabled()
                        .contextMenu { projectContextMenu(project) }
                }
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
    }

    // MARK: - Context menus

    @ViewBuilder
    private func sessionContextMenu(_ session: SidebarSession) -> some View {
        Button("Rename") {
            renameText = session.title
            renaming = session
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
    private func projectContextMenu(_ project: Project) -> some View {
        Button("New Session") { startSession(in: project.id) }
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
        startSession(in: SidebarSessions.newSessionSection(selected: workspace.selection?.projectID,
                                                           lastAdded: lastAddedProjectID,
                                                           projects: workspace.projects.map(\.id)))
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
        guard let data = expandedProjectsJSON.data(using: .utf8),
              let strings = try? JSONDecoder().decode([String].self, from: data)
        else { return [] }
        return Set(strings.compactMap(UUID.init(uuidString:)))
    }

    private func setExpanded(_ id: UUID, _ expanded: Bool) {
        var set = expandedProjects
        guard set.contains(id) != expanded else { return }
        if expanded { set.insert(id) } else { set.remove(id) }
        if let data = try? JSONEncoder().encode(set.map(\.uuidString).sorted()),
           let json = String(data: data, encoding: .utf8) {
            expandedProjectsJSON = json
        }
    }

    private func toggleExpanded(_ id: UUID) {
        withAnimation(.easeInOut(duration: 0.15)) {
            setExpanded(id, !expandedProjects.contains(id))
        }
    }

    /// While searching, every project with matches shows expanded without changing the saved state.
    private func expansionBinding(for id: UUID, forced: Bool) -> Binding<Bool> {
        Binding(
            get: { forced || expandedProjects.contains(id) },
            set: { newValue in
                guard !forced else { return }
                setExpanded(id, newValue)
            }
        )
    }
}

// MARK: - Section rows

/// Its own view, so a session that starts working redraws only its section.
private struct SectionRows<RowMenu: View>: View {
    let sessions: [SidebarSession]
    let workspace: Workspace
    let searching: Bool
    let limit: Int
    let onLimit: (Int) -> Void
    let menu: (SidebarSession) -> RowMenu

    var body: some View {
        let list = SidebarSessions(sessions, limit: limit, isSearching: searching) {
            $0 == workspace.selection || workspace.isActive($0)
        }

        if sessions.isEmpty {
            Text("No sessions yet")
                .foregroundStyle(.secondary)
                .selectionDisabled()
        }
        ForEach(list.rows) { session in
            SessionRow(session: session, workspace: workspace)
                .tag(session.ref)
                .contextMenu { menu(session) }
        }
        if let more = list.moreLimit {
            lengthRow("Show more") { onLimit(more) }
        }
        if let fewer = list.fewerLimit {
            lengthRow("Show fewer") { onLimit(fewer) }
        }
    }

    private func lengthRow(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .selectionDisabled()
    }
}

// MARK: - Section header

private struct SectionHeader: View {
    let project: Project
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
        HStack(spacing: 4) {
            Text(verbatim: project.name)
                .fontWeight(.semibold)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            Button(action: onNewSession) {
                Image(systemName: "plus")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .help(newSession)
            .accessibilityLabel(newSession)
            .opacity(isHovering ? 1 : 0)
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onToggle)
        .onHover { isHovering = $0 }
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
        field.font = .systemFont(ofSize: 13)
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
