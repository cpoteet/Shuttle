import ShuttleCore
import SwiftUI

/// The session whose tool servers the + menu shows.
public struct ToolServersSource {
    let workspace: Workspace
    let ref: SessionRef
    let controller: SessionController

    public init(workspace: Workspace, ref: SessionRef, controller: SessionController) {
        self.workspace = workspace
        self.ref = ref
        self.controller = controller
    }

    @MainActor var folder: URL { controller.request.folder }
}

// See docs/notes/implementation-notes.md#tool-servers
/// What the menu learns while it is open.
@MainActor @Observable
final class ToolServersState {
    private static let checkInterval: Duration = .milliseconds(500)

    private(set) var live: [ToolServer]?
    /// Whether each server was on when it was first shown, so no row moves under the pointer.
    private var placed: [String: Bool] = [:]

    struct Section {
        let title: String
        let rows: [ToolServerRow]
    }

    func reset() {
        live = nil
        placed = [:]
    }

    func rows(of source: ToolServersSource) -> ToolServerRows {
        let model = source.controller.model
        return ToolServerRows(list: source.workspace.toolServers(of: source.ref.engine, in: source.folder), live: live,
                              choices: model.toolServerChoices,
                              waiting: model.waitsToRestart ? model.isTurnRunning ? .reply : .work : nil,
                              signIns: source.workspace.signIns(of: source.ref.engine),
                              agentName: source.controller.agentName)
    }

    func sections(of source: ToolServersSource) -> [Section] {
        let rows = rows(of: source).rows
        let on = rows.filter { placed[$0.id] ?? $0.isOn }
        let off = rows.filter { !(placed[$0.id] ?? $0.isOn) }
        return [Section(title: "On in this session", rows: on), Section(title: "Available", rows: off)]
            .filter { !$0.rows.isEmpty }
    }

    func toggle(_ row: ToolServerRow, of source: ToolServersSource) {
        guard row.server.canSwitch else { return }
        for row in rows(of: source).rows where placed[row.id] == nil { placed[row.id] = row.isOn }
        Task { await source.workspace.setToolServer(row.server, on: !row.isOn, in: source.ref) }
    }

    /// Runs while the menu shows the servers; asks the process again only while something is still connecting.
    func watch(_ source: ToolServersSource) async {
        async let reading: Void = source.workspace.refreshToolServers(of: source.ref.engine, in: source.folder)
        while !Task.isCancelled, source.controller.isStarted {
            live = await source.workspace.liveToolServers(of: source.ref)
            if source.controller.model.waitsToRestart { break }
            if let live, !live.contains(where: { $0.state == .connecting }) { break }
            try? await Task.sleep(for: Self.checkInterval)
        }
        if !source.controller.isStarted { live = nil }
        await reading
    }
}

struct ToolServersList: View {
    let source: ToolServersSource
    let state: ToolServersState
    /// The keyboard's row, counted through both sections.
    let selection: Int?
    let onHover: (Int, Bool) -> Void
    @Environment(\.menuRoom) private var room

    static let width: CGFloat = 300

    private struct Watch: Equatable {
        let choices: ToolServerChoices?
        let waits: Bool
        let signIns: [String: ServerSignIn]
    }

    var body: some View {
        let sections = state.sections(of: source)
        let icons = ToolServerIcons.of(source.workspace)
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if sections.isEmpty { placeholder }
                    ForEach(sections.indices, id: \.self) { index in
                        let first = sections[..<index].map(\.rows.count).reduce(0, +)
                        if index > 0 { MenuDivider() }
                        header(sections[index].title)
                        ForEach(Array(sections[index].rows.enumerated()), id: \.element.id) { offset, row in
                            ToolServerMenuRow(row: row, icons: icons, isSelected: first + offset == selection,
                                              onHover: { onHover(first + offset, $0) }, onSignIn: {
                                source.workspace.pressSignIn(to: row.id, of: source.ref.engine, from: source.ref)
                            }) {
                                state.toggle(row, of: source)
                            }
                            .id(first + offset)
                        }
                    }
                }
                .padding(6)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: max(room - 20, 160))
            .fixedSize(horizontal: false, vertical: true)
            .onChange(of: selection) { if let selection { scroll.scrollTo(selection) } }
        }
        .frame(width: Self.width)
        .task(id: Watch(choices: source.controller.model.toolServerChoices,
                        waits: source.controller.model.waitsToRestart,
                        signIns: source.workspace.signIns(of: source.ref.engine))) { await state.watch(source) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("MCP servers")
    }

    private func header(_ title: String) -> some View {
        Text(verbatim: title)
            .font(.system(size: TypeSize.small, weight: .medium))
            .foregroundStyle(ActivityPalette.secondary)
            .padding(EdgeInsets(top: 6, leading: 10, bottom: 4, trailing: 10))
            .accessibilityAddTraits(.isHeader)
    }

    private var placeholder: some View {
        ToolServersPlaceholder(isUnread: source.workspace.toolServersAreUnread(of: source.ref.engine, in: source.folder),
                               isKnown: source.workspace.toolServers(of: source.ref.engine, in: source.folder) != nil)
            .padding(10)
    }
}

/// Stands in for the rows until they are known.
struct ToolServersPlaceholder: View {
    let isUnread: Bool
    /// It was read, and there are none.
    let isKnown: Bool

    nonisolated static func text(isUnread: Bool, isKnown: Bool) -> String {
        isKnown ? "No MCP servers" : isUnread ? "The list couldn’t be read." : "Reading the list…"
    }

    var body: some View {
        HStack(spacing: 8) {
            if !isUnread, !isKnown { ProgressView().controlSize(.small) }
            Text(verbatim: Self.text(isUnread: isUnread, isKnown: isKnown))
                .foregroundStyle(ActivityPalette.secondary)
        }
        .font(.system(size: TypeSize.body))
    }
}

private struct ToolServerMenuRow: View {
    let row: ToolServerRow
    let icons: ToolServerIcons
    let isSelected: Bool
    let onHover: (Bool) -> Void
    let onSignIn: () -> Void
    let action: () -> Void
    @State private var signInFrame = CGRect.zero

    private nonisolated static let space = "ToolServerMenuRow"

    /// The row is itself a button, so the one inside it lies above.
    var body: some View {
        toggle
            .coordinateSpace(.named(Self.space))
            .overlay(alignment: .topLeading) {
                if row.needsSignIn {
                    signIn.offset(x: signInFrame.minX, y: signInFrame.minY).onHover(perform: onHover)
                }
            }
    }

    private var signIn: some View {
        ServerSignInButton(serverName: row.server.name, state: row.signIn, action: onSignIn)
            .buttonStyle(SmallPillStyle())
            .fixedSize()
    }

    private var help: String {
        if case .failed(let reason?) = row.signIn { reason } else { row.help ?? "" }
    }

    private var toggle: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                ToolServerIconView(server: row.server, icons: icons, side: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: row.server.name)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if row.signIn != nil, let status = row.status {
                        Text(verbatim: status)
                            .font(.system(size: TypeSize.small))
                            .foregroundStyle(ActivityPalette.secondary)
                    }
                }
                Spacer(minLength: 4)
                if row.needsSignIn {
                    signIn
                        .hidden()
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { signInFrame = $0 }
                } else if let status = row.status ?? row.kind {
                    Text(verbatim: status)
                        .font(.system(size: TypeSize.small))
                        .foregroundStyle(ActivityPalette.secondary)
                        .fixedSize()
                }
                if row.server.canSwitch {
                    ToolServerSwitch(row: row, set: { _ in })
                        .controlSize(.mini)
                        .allowsHitTesting(false)
                }
            }
        }
        .buttonStyle(MenuRowStyle(isHighlighted: isSelected))
        .onHover(perform: onHover)
        .help(Text(verbatim: help))
        .accessibilityRepresentation {
            ToolServerSwitch(row: row, set: { _ in action() }).disabled(!row.server.canSwitch)
        }
    }
}

private struct SmallPillStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: TypeSize.small))
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(configuration.isPressed ? ActivityPalette.menuPressed : .clear, in: Capsule())
            .overlay { Capsule().strokeBorder(ActivityPalette.outline) }
            .contentShape(Capsule())
    }
}

struct ToolServerSwitch: View {
    let row: ToolServerRow
    let set: (Bool) -> Void

    var body: some View {
        Toggle(isOn: Binding { row.isOn } set: { set($0) }) { Text(verbatim: row.server.name) }
            .toggleStyle(.switch)
            .labelsHidden()
            .accessibilityValue(Text(verbatim: [row.isOn ? "On" : "Off", row.status].compactMap { $0 }.joined(separator: ", ")))
    }
}
