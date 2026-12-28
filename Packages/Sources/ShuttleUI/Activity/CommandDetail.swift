import AppKit
import ShuttleCore
import SwiftUI

struct CommandStatusLine: View {
    let run: CommandRun

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            Text(verbatim: Self.text(of: run.task, state: run.state, now: context.date))
                .monospacedDigit()
        }
    }

    nonisolated static func text(of task: TaskItem, state: CommandRun.State, now: Date) -> String {
        let status = TaskStatusLine.text(of: task, now: now)
        guard case .exited(let code) = state, code != 0 else { return status }
        return status + " · exit code \(code)"
    }
}

struct CommandFooter: View {
    let run: CommandRun

    var body: some View {
        HStack(spacing: 8) {
            Button("Open in Terminal", action: openInTerminal)
                .buttonStyle(ActivityLinkButtonStyle())
            Text("Copies the command to paste there")
                .font(.system(size: TypeSize.small))
                .foregroundStyle(ActivityPalette.secondary)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .frame(height: 38)
        .overlay(alignment: .top) {
            Rectangle().fill(ActivityPalette.headerRule).frame(height: 1)
        }
    }

    private func openInTerminal() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(run.command, forType: .string)
        SystemFolderActions().openInTerminal(run.folder)
    }
}

/// In Activity, so a command can be reached when its block is gone, as after clearing a side chat.
public struct RunningCommands: View {
    let runs: CommandRuns
    let session: String
    let onOpen: (CommandRun) -> Void

    public init(runs: CommandRuns, session: String, onOpen: @escaping (CommandRun) -> Void) {
        self.runs = runs
        self.session = session
        self.onOpen = onOpen
    }

    public var body: some View {
        let running = runs.running(session: session)
        if !running.isEmpty {
            Text("Your commands")
                .font(.heading(TypeSize.body))
                .padding(.vertical, 2)
                .padding(.horizontal, 4)
            ForEach(running, id: \.log) { run in
                RunningTaskCard(task: run.task, canStop: true, isStopping: run.isStopping, isHighlighted: false,
                                onStop: { _ in run.stop() }, onOpen: { _ in onOpen(run) })
            }
            ActivitySectionDivider()
        }
    }
}
