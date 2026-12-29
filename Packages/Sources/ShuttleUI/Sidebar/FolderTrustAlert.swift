import ShuttleCore
import SwiftUI

extension View {
    public func asksAboutTrust(in workspace: Workspace) -> some View {
        modifier(FolderTrustAlert(workspace: workspace))
    }
}

// See docs/notes/implementation-notes.md#folders-nobody-trusted-yet
struct FolderTrustAlert: ViewModifier {
    let workspace: Workspace

    static func title(for question: TrustQuestion?) -> String {
        "Trust the files in “\(question?.folder.lastPathComponent ?? "")”?"
    }

    static func note(for question: TrustQuestion) -> String {
        "This folder has its own setup for \(question.agentName): commands and skills, and perhaps hooks and MCP "
            + "servers, which can run commands on your Mac without asking. Trust it only if you know where it came "
            + "from. Until you do, sessions here use only your own setup.\n\n"
            + "Your answer covers \((question.folder.path as NSString).abbreviatingWithTildeInPath) and the folders "
            + "inside it."
    }

    func body(content: Content) -> some View {
        content
            .task(id: workspace.selection) { await workspace.considerTrust() }
            .alert(Self.title(for: workspace.trustQuestion),
                   isPresented: Binding(get: { workspace.trustQuestion != nil }, set: { _ in }),
                   presenting: workspace.trustQuestion) { _ in
                Button("Trust Folder") { Task { await workspace.answerTrust(true) } }
                Button("Don’t Trust", role: .cancel) { Task { await workspace.answerTrust(false) } }
                    .keyboardShortcut(.defaultAction)
            } message: { question in
                Text(verbatim: Self.note(for: question))
            }
    }
}
