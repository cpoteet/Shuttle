import ShuttleCore
import Testing
@testable import ShuttleUI

@MainActor
@Suite struct SetupStepsTests {
    static func agent(_ id: String, _ name: String, _ state: AgentState, signIn: AgentSignInState? = nil,
                      elsewhere: Bool = false) -> SetupAgent {
        SetupAgent(id: EngineID(rawValue: id), name: name, logo: nil,
                   setup: AgentSetup(installCommand: "brew install \(id)", signInCommand: "\(id) login"),
                   state: state, signIn: signIn, hasCopyElsewhere: elsewhere)
    }

    static func steps(_ claude: AgentState, _ codex: AgentState, hasFolder: Bool = false) -> SetupSteps {
        SetupSteps(agents: [agent("claude", "Claude Code", claude), agent("codex", "Codex", codex)], hasFolder: hasFolder)
    }

    private func expect(_ steps: SetupSteps, _ titles: [String], _ looks: [SetupSteps.Row.Look]) {
        #expect(steps.rows.map(\.title) == titles)
        #expect(steps.rows.map(\.look) == looks)
        for row in steps.rows { #expect((row.step != nil) == (row.look == .current)) }
    }

    @Test func nothingInstalled() {
        let steps = Self.steps(.notInstalled, .notInstalled)
        expect(steps, ["Install an agent", "Sign in", "Choose a folder"], [.current, .later, .later])
        guard case .install(let agents) = steps.rows[0].step else { return #expect(Bool(false)) }
        #expect(agents.map(\.name) == ["Claude Code", "Codex"])
    }

    @Test func oneSignedOut() {
        let steps = Self.steps(.signedOut, .notInstalled)
        expect(steps, ["Claude Code is installed", "Sign in to Claude Code", "Choose a folder"], [.done, .current, .later])
        guard case .signIn(let agents) = steps.rows[1].step else { return #expect(Bool(false)) }
        #expect(agents.map(\.name) == ["Claude Code"])
    }

    @Test func twoSignedOut() {
        expect(Self.steps(.signedOut, .signedOut), ["Claude Code and Codex are installed", "Sign in", "Choose a folder"],
               [.done, .current, .later])
    }

    @Test func oneReady() {
        let steps = Self.steps(.ready, .notInstalled)
        expect(steps, ["Claude Code is installed", "Signed in to Claude Code", "Choose a folder"], [.done, .done, .current])
        #expect(steps.rows[2].step == .folder && !steps.isFinished)
        #expect(Self.steps(.signedOut, .ready).rows[1].title == "Signed in to Codex")
        #expect(Self.steps(.ready, .ready).rows[1].title == "Signed in to Claude Code and Codex")
    }

    @Test func usedAnyway() {
        #expect(Self.steps(.unknown, .signedOut).rows.map(\.title)
            == ["Claude Code and Codex are installed", "Using Claude Code", "Choose a folder"])
    }

    @Test func aFolderIsCheckedAlready() {
        let steps = Self.steps(.signedOut, .notInstalled, hasFolder: true)
        #expect(steps.rows.map(\.look) == [.done, .current, .done] && !steps.isFinished)
        let finished = Self.steps(.ready, .notInstalled, hasFolder: true)
        #expect(finished.rows.allSatisfy { $0.look == .done } && finished.isFinished)
    }

    @Test func anAgentInTheWorkspace() async throws {
        let setup = await SetupWorkspace(.notInstalled, .signedOut) { $0.one.setCopyElsewhere() }
        let agents = setup.workspace.engineDescriptors.compactMap { SetupAgent($0, in: setup.workspace) }
        #expect(agents.map(\.name) == ["Agent one", "Agent two"])
        #expect(agents.map(\.state) == [.notInstalled, .signedOut])
        #expect(agents.map(\.hasCopyElsewhere) == [true, false])
        #expect(agents.map(\.setup.signInCommand) == ["one login", "two login"])
    }
}
