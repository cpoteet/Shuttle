import ShuttleCore
import SwiftUI

// See docs/notes/implementation-notes.md#signing-in-to-a-tool-server
/// The thread's card for the servers of one notice, with what the session and the workspace know of them now.
struct ThreadSignIn: View {
    let ids: [String]
    let thread: ThreadServers
    @State private var live: [ToolServer] = []

    private var source: ToolServersSource { thread.source }

    var body: some View {
        let connected = source.controller.model.connectedServers
        let left = ids.filter { !connected.contains($0) }
        let state = left.first.flatMap { source.workspace.signIns(of: source.ref.engine)[$0] }
        SignInCard(servers: ids.map(server), left: left.count, state: ids.count == 1 ? state : nil,
                   icons: .of(source.workspace), onList: thread.openList) {
            source.workspace.pressSignIn(to: ids[0], of: source.ref.engine, from: source.ref)
        }
        .task(id: left) { live = await source.workspace.liveToolServers(of: source.ref) ?? live }
    }

    private func server(_ id: String) -> ToolServer {
        let listed = source.workspace.toolServers(of: source.ref.engine, in: source.folder)?.servers ?? []
        if let known = live.first(where: { $0.id == id }) ?? listed.first(where: { $0.id == id }) { return known }
        let name = id.split(separator: ":").last.map(String.init) ?? id
        return ToolServer(id: id, name: ToolServer.shownName(id: name, reported: [], app: nil), source: .user, startsOn: true)
    }
}

struct SignInCard: View {
    let servers: [ToolServer]
    /// How many still need the sign-in.
    let left: Int
    /// Of a single server.
    let state: ServerSignIn?
    let icons: ToolServerIcons
    let onList: () -> Void
    let onSignIn: () -> Void

    private static let iconSide: CGFloat = 34
    private static let mostIcons = 3

    nonisolated enum Phase: Equatable { case asking, waiting, failed, connected }

    var phase: Phase {
        if left == 0 { return .connected }
        return switch state {
        case nil: .asking
        case .waiting: .waiting
        case .failed: .failed
        }
    }

    var body: some View {
        HStack(spacing: 14) {
            pictures
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: title)
                    .font(.heading(TypeSize.body))
                    .foregroundStyle(ActivityPalette.text)
                Text(verbatim: detail)
                    .font(.system(size: TypeSize.small))
                    .foregroundStyle(ShuttleTheme.secondaryText)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentTransition(.opacity)
            controls
        }
        .padding(EdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 14))
        .frame(minHeight: 62)
        .background(ActivityPalette.card, in: ShuttleTheme.cardShape)
        .overlay { ShuttleTheme.cardShape.strokeBorder(ShuttleTheme.hairline) }
        .animation(Motion.swap.fade(), value: phase)
        .accessibilityElement(children: .contain)
    }

    // MARK: - Pictures

    private var pictures: some View {
        HStack(spacing: -8) {
            ForEach(servers.prefix(Self.mostIcons)) { server in
                ToolServerIconView(server: server, icons: icons, side: Self.iconSide)
                    .background(ActivityPalette.card, in: Corner.shape(Self.iconSide * 0.22 + 2).inset(by: -2))
            }
        }
        .overlay(alignment: .bottomTrailing) { badge.offset(x: 5, y: 5) }
    }

    @ViewBuilder private var badge: some View {
        switch phase {
        case .connected: sign("checkmark.circle.fill", ShuttleTheme.added)
        case .failed: sign("exclamationmark.circle.fill", ShuttleTheme.warning)
        case .asking, .waiting: EmptyView()
        }
    }

    private func sign(_ symbol: String, _ color: Color) -> some View {
        Image(systemName: symbol)
            .font(.symbol(15, .semibold))
            .symbolRenderingMode(.palette)
            .foregroundStyle(ActivityPalette.card, color)
            .background(ActivityPalette.card, in: Circle().inset(by: -1.5))
            .transition(.scale(scale: 0.6).combined(with: .opacity))
            .accessibilityHidden(true)
    }

    // MARK: - Words

    private var name: String { servers.first?.name ?? "" }

    var title: String {
        if servers.count > 1 {
            return switch left {
            case 0: "All \(servers.count) MCP servers are connected"
            case 1: "1 MCP server needs you to sign in"
            default: "\(left) MCP servers need you to sign in"
            }
        }
        return switch phase {
        case .asking: "Sign in to \(name)"
        case .waiting: "Signing in to \(name)…"
        case .failed: "Couldn’t sign in to \(name)"
        case .connected: "\(name) is connected"
        }
    }

    var detail: String {
        if servers.count > 1 { return servers.map(\.name).formatted(.list(type: .and).locale(Locale(identifier: "en_US"))) }
        switch phase {
        case .asking: return "This session can’t use its tools until you do."
        case .waiting: return "Finish in your browser, then come back here."
        case .failed:
            if case .failed(let reason?) = state { return reason }
            return "Nothing has changed, so you can try again."
        case .connected:
            return switch servers.first?.toolCount {
            case nil: "Its tools are ready to use."
            case 1?: "Its tool is ready to use."
            case let count?: "Its \(ToolServerRows.number(count)) tools are ready to use."
            }
        }
    }

    // MARK: - Buttons

    @ViewBuilder private var controls: some View {
        if left > 0, servers.count > 1 {
            Button("Show servers", action: onList).buttonStyle(CardButtonStyle(isMain: true))
        } else if left > 0 {
            HStack(spacing: 10) {
                if phase == .waiting { ProgressView().controlSize(.small) }
                ServerSignInButton(serverName: name, state: state, action: onSignIn)
                    .buttonStyle(CardButtonStyle(isMain: phase != .waiting))
            }
        }
    }
}

struct CardButtonStyle: ButtonStyle {
    let isMain: Bool

    func makeBody(configuration: Configuration) -> some View { Pill(configuration: configuration, isMain: isMain) }

    private struct Pill: View {
        let configuration: Configuration
        let isMain: Bool
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .font(.system(size: TypeSize.body, weight: .medium))
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(isMain ? ActivityPalette.onAccent : ActivityPalette.text)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(fill, in: Capsule())
                .overlay { if !isMain { Capsule().strokeBorder(ActivityPalette.outline) } }
                .opacity(isMain && configuration.isPressed ? 0.8 : isMain && isHovered ? 0.9 : 1)
                .contentShape(Capsule())
                .contentShape(.focusEffect, Capsule())
                .onHover { isHovered = $0 }
        }

        private var fill: Color {
            if isMain { return ActivityPalette.accent }
            return configuration.isPressed ? ActivityPalette.menuPressed : isHovered ? ActivityPalette.menuHover : .clear
        }
    }
}
