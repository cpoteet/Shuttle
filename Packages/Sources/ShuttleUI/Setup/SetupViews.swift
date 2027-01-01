import ShuttleCore
import SwiftUI

public struct SetupActions {
    public let signIn: (EngineID) -> Void
    public let cancel: (EngineID) -> Void
    public let useAnyway: (EngineID) -> Void
    public let chooseFolder: () -> Void
    public let noFolder: () -> Void

    public init(signIn: @escaping (EngineID) -> Void, cancel: @escaping (EngineID) -> Void,
                useAnyway: @escaping (EngineID) -> Void, chooseFolder: @escaping () -> Void = {},
                noFolder: @escaping () -> Void = {}) {
        self.signIn = signIn
        self.cancel = cancel
        self.useAnyway = useAnyway
        self.chooseFolder = chooseFolder
        self.noFolder = noFolder
    }
}

// See docs/notes/implementation-notes.md#agent-states-and-setup
/// In the greeting's place while no agent works.
public struct SetupChecklist: View {
    /// How long it is still there once it is finished.
    public static let leavingTime = Arrival.folded

    private let steps: SetupSteps
    private let actions: SetupActions
    private let isLeaving: Bool

    public init(steps: SetupSteps, actions: SetupActions, isLeaving: Bool) {
        self.steps = steps
        self.actions = actions
        self.isLeaving = isLeaving
    }

    public var body: some View {
        ViewThatFits(in: .vertical) {
            SetupColumn(steps: steps, actions: actions, isLeaving: isLeaving, showsMark: true)
            SetupColumn(steps: steps, actions: actions, isLeaving: isLeaving, showsMark: false)
            ScrollView { SetupColumn(steps: steps, actions: actions, isLeaving: isLeaving, showsMark: false) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(!isLeaving)
        .accessibilityHidden(isLeaving)
        .onChange(of: steps) { old, new in
            for (before, after) in zip(old.rows, new.rows) where before.look != .done && after.look == .done {
                AccessibilityNotification.Announcement(after.title).post()
            }
        }
    }
}

struct SetupColumn: View {
    let steps: SetupSteps
    let actions: SetupActions
    let isLeaving: Bool
    let showsMark: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let folds = isLeaving && !reduceMotion
        VStack(spacing: 0) {
            VStack(spacing: 10) {
                if showsMark { RibbonView(isMark: true, isLeaving: false) }
                Text("Get Shuttle ready")
                    .font(.heading(TypeSize.greeting))
                    .tracking(-0.6)
                    .accessibilityAddTraits(.isHeader)
            }
            .padding(.bottom, 20)
            .opacity(isLeaving ? 0 : 1)
            .animation(Motion.swap.fade().delay(reduceMotion ? 0 : Arrival.check), value: isLeaving)
            SetupCard(rows: steps.rows, actions: actions, corner: Corner.card)
                .scaleEffect(y: folds ? 0.1 : 1)
                .offset(y: folds ? 60 : 0)
                .opacity(isLeaving ? 0 : 1)
                .animation(reduceMotion ? Motion.swap.fade()
                    : Motion.curve(over: Arrival.fold).delay(Arrival.check), value: isLeaving)
        }
        .frame(maxWidth: 560)
        .padding(.horizontal, 24)
        .padding(.vertical, 8)
    }
}

/// The steps with a line between them; also the one step an agent's pane in Settings has.
struct SetupCard: View {
    let rows: [SetupSteps.Row]
    let actions: SetupActions
    let corner: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                if index > 0 { Hairline() }
                SetupRowView(row: row, actions: actions)
            }
        }
        .background(ActivityPalette.card)
        .clipShape(Corner.shape(corner))
        .overlay { Corner.shape(corner).strokeBorder(ActivityPalette.outline) }
        .animation(Motion.move.move(reduceMotion: reduceMotion), value: rows)
    }
}

private struct SetupRowView: View {
    let row: SetupSteps.Row
    let actions: SetupActions

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let circle: CGFloat = 20

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            circle
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: row.title)
                        .font(.system(size: TypeSize.step, weight: row.look == .current ? .semibold : .regular))
                        .foregroundStyle(row.look == .current ? ActivityPalette.text : ActivityPalette.secondary)
                        .contentTransition(.opacity)
                        .accessibilityValue(row.look == .done ? "Done" : "")
                    if case .install(let agents) = row.step, agents.count > 1 { SetupNote("One is enough.") }
                }
                .frame(minHeight: Self.circle)
                if let step = row.step { content(of: step).padding(.top, 10).transition(opening) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
    }

    private var opening: AnyTransition {
        let fade = AnyTransition.opacity.animation(Motion.swap.fade())
        return .asymmetric(insertion: reduceMotion ? fade : .opacity.combined(with: .offset(y: -6)), removal: fade)
    }

    private var circle: some View {
        ZStack {
            Circle().strokeBorder(row.look == .current ? ActivityPalette.accent : ActivityPalette.outline, lineWidth: 1.5)
            if row.look == .done {
                Image(systemName: "checkmark")
                    .font(.symbol(10, .bold))
                    .foregroundStyle(ActivityPalette.card)
                    .frame(width: Self.circle, height: Self.circle)
                    .background(ActivityPalette.completed, in: Circle())
                    .transition((reduceMotion ? AnyTransition.opacity : .scale(scale: 0.5).combined(with: .opacity))
                        .animation(Motion.swap.fade()))
            }
        }
        .frame(width: Self.circle, height: Self.circle)
        .accessibilityHidden(true)
    }

    @ViewBuilder private func content(of step: SetupStep) -> some View {
        switch step {
        case .install(let agents): SetupInstall(agents: agents)
        case .signIn(let agents): SetupSignIn(agents: agents, actions: actions)
        case .folder: folder
        }
    }

    private var folder: some View {
        VStack(alignment: .leading, spacing: 12) {
            SetupNote("The agent works in this folder. You can pick another one any time.")
            HStack(spacing: 9) {
                Button("Choose folder", action: actions.chooseFolder)
                    .buttonStyle(CardButtonStyle(isMain: true))
                    .keyboardShortcut(.defaultAction)
                Button("No folder", action: actions.noFolder)
                    .buttonStyle(CardButtonStyle(isMain: false))
            }
        }
    }
}

// MARK: - Installing

private struct SetupInstall: View {
    let agents: [SetupAgent]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(agents) { agent in
                VStack(alignment: .leading, spacing: 4) {
                    if agents.count > 1 {
                        HStack(spacing: 7) {
                            AgentLogo(agent.logo, size: AgentLogo.inRow)
                            Text(verbatim: agent.name).font(.system(size: TypeSize.body, weight: .medium))
                        }
                    }
                    SetupCommand(command: agent.setup.installCommand, agentName: agent.name)
                }
            }
            ForEach(agents.filter(\.hasCopyElsewhere)) { agent in
                SetupNote("You have \(agent.name) from somewhere else. Shuttle uses the Homebrew version, and your "
                    + "sign-in and sessions carry over.")
                    .padding(.horizontal, 11)
                    .padding(.vertical, 7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(ActivityPalette.code, in: ComposerLook.rowShape)
            }
            SetupGuideLink()
        }
    }
}

private struct SetupCommand: View {
    let command: String
    let agentName: String

    var body: some View {
        HStack(spacing: 10) {
            Text(verbatim: command)
                .font(.system(size: TypeSize.small, design: .monospaced))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(ActivityPalette.code, in: Corner.shape(Corner.small))
            CopyButton(title: "Copy", text: command)
                .buttonStyle(CardButtonStyle(isMain: false))
                .accessibilityHint("Copies the command that installs \(agentName)")
        }
    }
}

private struct SetupGuideLink: View {
    @Environment(\.openURL) private var openURL

    var body: some View {
        HStack(spacing: 5) {
            SetupNote("No Homebrew, or rather not use a terminal?")
            Button("See the setup guide") { openURL(ShuttleLinks.setup) }
                .buttonStyle(ActivityLinkButtonStyle())
                .fixedSize()
        }
    }
}

// MARK: - Signing in

private struct SetupSignIn: View {
    let agents: [SetupAgent]
    let actions: SetupActions

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(agents) { agent in
                switch agent.signIn {
                case nil: start(agent)
                case .waiting: SetupWaiting { actions.cancel(agent.id) }
                case .failed: failed(agent)
                }
            }
            if agents.count > 1 { SetupNote("One is enough. Both open your browser.") }
            SetupAnyway(agents: agents, useAnyway: actions.useAnyway)
        }
    }

    private func start(_ agent: SetupAgent) -> some View {
        HStack(spacing: 9) {
            Button(agents.count > 1 ? "Sign in to \(agent.name)" : "Sign in") { actions.signIn(agent.id) }
                .buttonStyle(CardButtonStyle(isMain: true))
                .keyboardShortcut(agents.count > 1 ? nil : .defaultAction)
            if agents.count == 1 { SetupNote("Opens your browser.") }
        }
    }

    private func failed(_ agent: SetupAgent) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 9) {
                Text(verbatim: "Couldn’t sign in to \(agent.name).")
                    .font(.system(size: TypeSize.body))
                    .foregroundStyle(ActivityPalette.error)
                Button("Try again") { actions.signIn(agent.id) }
                    .buttonStyle(CardButtonStyle(isMain: true))
                    .keyboardShortcut(agents.count > 1 ? nil : .defaultAction)
                    .accessibilityHint("Signs in to \(agent.name)")
            }
            SetupTerminalCommand(agent: agent)
        }
    }
}

private struct SetupWaiting: View {
    let cancel: () -> Void

    var body: some View {
        HStack(spacing: 9) {
            ProgressView().controlSize(.small)
            Text("Finish in your browser, then come back here.").font(.system(size: TypeSize.body))
            Button("Cancel", action: cancel)
                .buttonStyle(CardButtonStyle(isMain: false))
                .keyboardShortcut(.cancelAction)
        }
    }
}

private struct SetupTerminalCommand: View {
    let agent: SetupAgent

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            SetupNote("Or run")
            Text(verbatim: agent.setup.signInCommand)
                .font(.system(size: TypeSize.small, design: .monospaced))
                .textSelection(.enabled)
            SetupNote("in a terminal.")
            CopyButton(title: "Copy", text: agent.setup.signInCommand)
                .buttonStyle(ActivityLinkButtonStyle())
                .accessibilityHint("Copies the command that signs in to \(agent.name)")
        }
    }
}

private struct SetupAnyway: View {
    let agents: [SetupAgent]
    let useAnyway: (EngineID) -> Void

    private static let title = "I use a key or gateway Shuttle can’t see"

    var body: some View {
        if agents.count == 1 {
            Button(Self.title) { useAnyway(agents[0].id) }.buttonStyle(QuietLinkStyle())
        } else {
            Menu(Self.title) {
                ForEach(agents) { agent in Button(agent.name) { useAnyway(agent.id) } }
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(QuietLinkStyle())
            .fixedSize()
        }
    }
}

private struct QuietLinkStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Label(configuration: configuration) }

    private struct Label: View {
        let configuration: Configuration
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .font(.system(size: TypeSize.detail))
                .underline(isHovered)
                .foregroundStyle(isHovered || configuration.isPressed ? ActivityPalette.text : ActivityPalette.muted)
                .contentShape(Rectangle())
                .onHover { isHovered = $0 }
        }
    }
}

private struct SetupNote: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(verbatim: text)
            .font(.system(size: TypeSize.detail))
            .foregroundStyle(ActivityPalette.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Under a saved thread

/// In the message box's place while the thread's agent doesn't work.
public struct SetupThreadRow: View {
    private let agent: SetupAgent
    private let actions: SetupActions

    public init(agent: SetupAgent, actions: SetupActions) {
        self.agent = agent
        self.actions = actions
    }

    private var isMissing: Bool { agent.state == .notInstalled }

    private var title: String {
        if isMissing { return "Install \(agent.name) to continue this thread" }
        return switch agent.signIn {
        case nil: "Sign in to \(agent.name) to continue this thread"
        case .waiting: "Signing in to \(agent.name)…"
        case .failed: "Couldn’t sign in to \(agent.name)"
        }
    }

    public var body: some View {
        HStack(alignment: .top, spacing: 12) {
            AgentLogo(agent.logo, size: AgentLogo.inCard).padding(.top, 4)
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: title).font(.heading(TypeSize.body))
                        SetupNote(isWaiting ? "Finish in your browser, then come back here." : "You can still read it.")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    controls
                }
                if isMissing {
                    SetupInstall(agents: [agent])
                } else if !isWaiting {
                    if agent.signIn == .failed { SetupTerminalCommand(agent: agent) }
                    SetupAnyway(agents: [agent], useAnyway: actions.useAnyway)
                }
            }
        }
        .padding(EdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 14))
        .background(ActivityPalette.card, in: ShuttleTheme.cardShape)
        .overlay { ShuttleTheme.cardShape.strokeBorder(ShuttleTheme.hairline) }
        .frame(maxWidth: ComposerLook.maxWidth)
        .animation(Motion.swap.fade(), value: agent)
        .accessibilityElement(children: .contain)
    }

    private var isWaiting: Bool { !isMissing && agent.signIn == .waiting }

    @ViewBuilder private var controls: some View {
        if isWaiting {
            ProgressView().controlSize(.small)
            Button("Cancel") { actions.cancel(agent.id) }.buttonStyle(CardButtonStyle(isMain: false))
        } else if !isMissing {
            Button(agent.signIn == .failed ? "Try again" : "Sign in") { actions.signIn(agent.id) }
                .buttonStyle(CardButtonStyle(isMain: true))
                .help("Opens your browser")
        }
    }
}

// MARK: - In Settings

struct AgentSetupPane: View {
    let agent: AgentSettings
    let step: SetupStep

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PaneTitle(title: "Set up \(agent.items.name)", detail: "Its models and settings appear once it’s ready.",
                      logo: AgentLogo(agent.logo, size: AgentLogo.inTitle))
            if let actions = agent.setupActions {
                SetupCard(rows: [SetupSteps.Row(title: title, look: .current, step: step)], actions: actions,
                          corner: Corner.block)
            }
        }
        .settingsPane()
    }

    private var title: String {
        if case .install = step { "Install \(agent.items.name)" } else { "Sign in to \(agent.items.name)" }
    }
}
