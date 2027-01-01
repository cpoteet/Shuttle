import ShuttleCore
import ShuttleUI
import SwiftUI

extension Workspace {
    /// What a session shows in place of its message box while its agent, or every agent, doesn't work.
    func setupPlace(of ref: SessionRef, controller: SessionController, drafts: ComposerDrafts) -> SetupPlace {
        SetupPlace.of(stage: setupStage, isSettingUp: isSettingUp, isBlank: !hasSavedHistory(ref),
                      isAgentShown: isShown(ref.engine), hasProcess: controller.model.hasProcess,
                      draftIsEmpty: drafts.draft(for: ref.sessionID).isUntouched)
    }
}

// See docs/notes/implementation-notes.md#agent-states-and-setup
/// Over the session's detail, which choosing a folder replaces.
struct SetupLayer: View {
    let workspace: Workspace
    /// The session on screen.
    let ref: SessionRef
    let controller: SessionController
    let drafts: ComposerDrafts
    let ribbon: RibbonOnce

    /// The finished list, which stays a moment to fold away.
    @State private var folding: SetupSteps?
    @Environment(\.appearsActive) private var appearsActive
    private let folderActions = SystemFolderActions()

    init(workspace: Workspace, ref: SessionRef, controller: SessionController, drafts: ComposerDrafts, ribbon: RibbonOnce) {
        self.workspace = workspace
        self.ref = ref
        self.controller = controller
        self.drafts = drafts
        self.ribbon = ribbon
    }

    private var isSwitching: Bool { workspace.selection != ref }

    private var steps: SetupSteps {
        SetupSteps(agents: workspace.engineDescriptors.compactMap { SetupAgent($0, in: workspace) },
                   hasFolder: !workspace.needsFolder(workspace.selection ?? ref))
    }

    var body: some View {
        let isUp = workspace.setupPlace(of: ref, controller: controller, drafts: drafts) == .checklist
        ZStack {
            if let steps = isUp ? steps : folding {
                SetupChecklist(steps: steps, actions: actions, isLeaving: !isUp)
                    // The browser is in front when a sign-in is the last step, and nobody would see the way on.
                    .onChange(of: isUp && steps.isFinished && !isSwitching && appearsActive, initial: true) { _, isFinished in
                        if isFinished { finish(steps) }
                    }
            }
        }
        .task(id: isUp) {
            guard isUp else { return }
            workspace.beginSetup()
            await workspace.watchAgents()
        }
    }

    /// Nothing waits for the list to fold: the message box is there from here on.
    private func finish(_ steps: SetupSteps) {
        folding = steps
        ribbon.playAgain()
        workspace.finishSetup()
        Task {
            try? await Task.sleep(for: .seconds(SetupChecklist.leavingTime))
            folding = nil
        }
    }

    private var actions: SetupActions {
        .of(workspace, chooseFolder: chooseFolder, noFolder: { use(workspace.noFolder.folder) })
    }

    private func chooseFolder() {
        Task {
            guard let folder = await folderActions.chooseFolder(prompt: "Choose") else { return }
            use(folder)
        }
    }

    /// The panel may outlast a move of the session to another agent.
    private func use(_ folder: URL) {
        guard let current = workspace.selection, !workspace.hasSavedHistory(current) else { return }
        if case .switched(let new) = workspace.changeFolder(of: current, to: folder) {
            drafts.move(from: current.sessionID, to: new.sessionID)
        }
    }
}
