import Foundation
import ShuttleCore

public nonisolated struct SetupAgent: Sendable, Equatable, Identifiable {
    public let id: EngineID
    public let name: String
    public let logo: EngineLogo?
    public let setup: AgentSetup
    public let state: AgentState
    public let signIn: AgentSignInState?
    public let hasCopyElsewhere: Bool

    public init(id: EngineID, name: String, logo: EngineLogo?, setup: AgentSetup, state: AgentState,
                signIn: AgentSignInState?, hasCopyElsewhere: Bool) {
        self.id = id
        self.name = name
        self.logo = logo
        self.setup = setup
        self.state = state
        self.signIn = signIn
        self.hasCopyElsewhere = hasCopyElsewhere
    }

    /// nil for an agent Shuttle can't help to set up.
    @MainActor public init?(_ engine: EngineDescriptor, in workspace: Workspace) {
        guard let setup = engine.setup else { return nil }
        self.init(id: engine.id, name: engine.displayName, logo: engine.logo, setup: setup,
                  state: workspace.agentStates[engine.id] ?? .unknown, signIn: workspace.agentSignIns[engine.id],
                  hasCopyElsewhere: workspace.copiesElsewhere.contains(engine.id))
    }

    /// What this agent alone needs next.
    var step: SetupStep { state == .notInstalled ? .install([self]) : .signIn([self]) }
}

public nonisolated enum SetupStep: Sendable, Equatable {
    case install([SetupAgent])
    case signIn([SetupAgent])
    case folder
}

/// What is in the message box's place.
public nonisolated enum SetupPlace: Sendable, Equatable {
    /// The message box, as always.
    case none
    /// Nothing yet: the launch waits for the agents' first answers.
    case blank
    case checklist
    /// Under a saved thread, what its agent needs.
    case threadRow

    /// Reads only what matters: a draft changes with every letter, and a thread's items with every word.
    public static func of(stage: Workspace.SetupStage, isSettingUp: Bool, isBlank: @autoclosure () -> Bool,
                          isAgentShown: Bool, hasProcess: @autoclosure () -> Bool,
                          draftIsEmpty: @autoclosure () -> Bool) -> SetupPlace {
        if stage == .done, !isSettingUp, isAgentShown { return .none }
        guard isBlank() else { return isAgentShown || hasProcess() ? .none : .threadRow }
        if stage == .checking { return .blank }
        return isSettingUp || stage == .needed && draftIsEmpty() ? .checklist : .none
    }
}

// See docs/notes/implementation-notes.md#agent-states-and-setup
/// The checklist's three rows.
public nonisolated struct SetupSteps: Sendable, Equatable {
    public struct Row: Sendable, Equatable {
        public enum Look: Sendable { case done, current, later }

        public let title: String
        public let look: Look
        /// Only the current row's.
        public let step: SetupStep?
    }

    public let rows: [Row]

    public var isFinished: Bool { rows.allSatisfy { $0.look == .done } }

    public init(agents: [SetupAgent], hasFolder: Bool) {
        let installed = agents.filter { $0.state != .notInstalled }
        let ready = agents.filter { $0.state == .ready }
        let shown = agents.filter(\.state.isShown)
        let signedOut = agents.filter { $0.state == .signedOut }

        let install = installed.isEmpty ? Row(title: "Install an agent", look: .current, step: .install(agents))
            : Row(title: "\(Self.names(installed)) \(installed.count > 1 ? "are" : "is") installed", look: .done, step: nil)
        let signIn: Row
        if !shown.isEmpty {
            signIn = Row(title: ready.isEmpty ? "Using \(Self.names(shown))" : "Signed in to \(Self.names(ready))",
                         look: .done, step: nil)
        } else if installed.isEmpty {
            signIn = Row(title: "Sign in", look: .later, step: nil)
        } else {
            signIn = Row(title: signedOut.count == 1 ? "Sign in to \(signedOut[0].name)" : "Sign in", look: .current,
                         step: .signIn(signedOut))
        }
        let folder = Row(title: "Choose a folder", look: hasFolder ? .done : shown.isEmpty ? .later : .current,
                         step: hasFolder || shown.isEmpty ? nil : .folder)
        rows = [install, signIn, folder]
    }

    private static func names(_ agents: [SetupAgent]) -> String {
        agents.map(\.name).formatted(.list(type: .and).locale(Locale(identifier: "en_US")))
    }
}
