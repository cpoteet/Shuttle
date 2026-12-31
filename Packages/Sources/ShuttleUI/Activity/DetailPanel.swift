import ShuttleCore
import SwiftUI

// See docs/notes/implementation-notes.md#detail-panel
public struct DetailPanel: View {
    private let details: PanelDetails
    private let density: ThreadDensity
    private let currentTask: (String) -> TaskItem?
    private let loadTranscript: (TaskOutput) async -> SessionController?
    private let sideChat: SideChatPanel?
    private let onClose: () -> Void
    @State private var loaders = Loaders()
    @State private var last = LastEntries()

    /// `currentTask` reads a task's row as it stands, nil once it is gone.
    public init(details: PanelDetails, density: ThreadDensity = .defaultValue,
                currentTask: @escaping (String) -> TaskItem?,
                loadTranscript: @escaping (TaskOutput) async -> SessionController?, sideChat: SideChatPanel? = nil,
                onClose: @escaping () -> Void) {
        self.details = details
        self.density = density
        self.sideChat = sideChat
        self.currentTask = currentTask
        self.loadTranscript = loadTranscript
        self.onClose = onClose
    }

    public var body: some View {
        let entries = last.shown(details.entries)
        VStack(spacing: 0) {
            if let shown = entries.last { header(shown) }
            ZStack {
                ForEach(entries) { entry in
                    let isShown = entry.id == entries.last?.id
                    content(entry)
                        .opacity(isShown ? 1 : 0)
                        .allowsHitTesting(isShown)
                        .disabled(!isShown)
                        .accessibilityHidden(!isShown)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .foregroundStyle(ActivityPalette.text)
        .background { PanelBackground() }
        .onChange(of: entries.map(\.id)) { _, ids in loaders.keep(ids) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Details")
    }

    @ViewBuilder
    private func content(_ entry: PanelDetails.Entry) -> some View {
        switch entry.detail {
        case .task(let task):
            TaskOutputPanel(loader: loader(of: task, in: entry), density: density) { change, folder in
                details.push(.file(change, folder: folder))
            }
        case .file(let change, _):
            FileDiffView(change: change)
        case .sideChat:
            sideChat
        case .command(let run):
            VStack(spacing: 0) {
                TaskOutputPanel(loader: loader(of: run, in: entry)) { _, _ in }
                CommandFooter(run: run)
            }
        }
    }

    // MARK: - Header

    private func header(_ entry: PanelDetails.Entry) -> some View {
        HStack(spacing: 6) {
            Button(action: goBack) { glyph("chevron.left") }
                .buttonStyle(ActivityChipButtonStyle())
                .keyboardShortcut(.cancelAction)
                .help("Back")
                .accessibilityLabel("Back")
            VStack(alignment: .leading, spacing: 2) {
                title(of: entry.detail)
                    .lineLimit(1)
                    .truncationMode(.middle)
                line(of: entry)
                    .font(.system(size: TypeSize.small))
                    .foregroundStyle(ActivityPalette.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if case .task(let task) = entry.detail {
                RefreshButton(loader: loader(of: task, in: entry))
            }
            if case .command(let run) = entry.detail, run.isRunning {
                Button("Stop", action: run.stop)
                    .buttonStyle(ActivityLinkButtonStyle())
                    .disabled(run.isStopping)
                    .padding(.horizontal, 6)
            }
            if entry.detail == .sideChat, let chat = sideChat?.chat, !chat.entries.isEmpty {
                Button("Clear") { chat.clear() }
                    .buttonStyle(ActivityLinkButtonStyle())
                    .padding(.horizontal, 6)
            }
            Button(action: onClose) { glyph("xmark") }
                .buttonStyle(ActivityChipButtonStyle())
                .help("Close details")
                .accessibilityLabel("Close details")
        }
        .padding(.leading, 10)
        .padding(.trailing, 12)
        .frame(height: 52)
        .overlay(alignment: .bottom) {
            Rectangle().fill(ActivityPalette.headerRule).frame(height: 1)
        }
    }

    /// Escape comes here only when nothing focused used it, a held one's repeats included.
    private func goBack() {
        guard !EscapeOrder.isHeldKey else { return }
        details.back()
    }

    private func glyph(_ name: String) -> some View {
        Image(systemName: name)
            .font(.symbol(11, .medium))
            .frame(width: 28, height: 28)
    }

    private func title(of detail: PanelDetail) -> Text {
        switch detail {
        case .task(let task):
            Text(verbatim: TaskTitle.of(task))
                .font(task.kind == .command ? .system(size: TypeSize.code, weight: .semibold, design: .monospaced)
                    : .heading(TypeSize.card))
        case .file(let change, _):
            Text(verbatim: URL(fileURLWithPath: change.path).lastPathComponent)
                .font(.heading(TypeSize.card))
        case .sideChat:
            Text("Side chat")
                .font(.heading(TypeSize.panel))
        case .command(let run):
            Text(verbatim: run.command)
                .font(.system(size: TypeSize.code, weight: .semibold, design: .monospaced))
        }
    }

    @ViewBuilder
    private func line(of entry: PanelDetails.Entry) -> some View {
        switch entry.detail {
        case .task(let task):
            let loader = loader(of: task, in: entry)
            TaskStatusLine(task: task, currentTask: { currentTask(task.id) },
                           transcriptModel: { loader.transcriptModel })
        case .file(let change, let folder):
            HStack(spacing: 8) {
                Text(verbatim: FilePaths.display(change.path, in: folder))
                    .truncationMode(.middle)
                    .help(change.path)
                if change.isNewFile {
                    Text("New file")
                        .fontWeight(.medium)
                        .fixedSize()
                }
                if change.isDeleted {
                    Text("Deleted")
                        .fontWeight(.medium)
                        .fixedSize()
                }
                if change.lineCount != .unknown {
                    LineCounts(added: change.added, removed: change.removed)
                        .fixedSize()
                }
            }
        case .sideChat:
            Text("Beside the main conversation")
        case .command(let run):
            CommandStatusLine(run: run)
        }
    }

    /// A panel that slides out still shows what it had, though nothing is open any more.
    private final class LastEntries {
        private var entries: [PanelDetails.Entry] = []

        func shown(_ open: [PanelDetails.Entry]) -> [PanelDetails.Entry] {
            if !open.isEmpty { entries = open }
            return entries
        }
    }

    // MARK: - Loaders

    private func loader(of task: TaskItem, in entry: PanelDetails.Entry) -> TaskOutputLoader {
        loaders.loader(for: entry.id) {
            TaskOutputPanel.loader(task: task, currentTask: { currentTask(task.id) }, loadTranscript: loadTranscript)
        }
    }

    private func loader(of run: CommandRun, in entry: PanelDetails.Entry) -> TaskOutputLoader {
        loaders.loader(for: entry.id) {
            TaskOutputPanel.loader(task: run.task, currentTask: { run.task }, loadTranscript: { _ in nil },
                                   keepsBlankLines: true)
        }
    }

    /// One loader per open task, shared by its output and the header's Refresh.
    private final class Loaders {
        private var byEntry: [Int: TaskOutputLoader] = [:]

        func loader(for id: Int, make: () -> TaskOutputLoader) -> TaskOutputLoader {
            if let loader = byEntry[id] { return loader }
            let loader = make()
            byEntry[id] = loader
            return loader
        }

        func keep(_ ids: [Int]) {
            byEntry = byEntry.filter { ids.contains($0.key) }
        }
    }
}

private struct RefreshButton: View {
    let loader: TaskOutputLoader

    var body: some View {
        if loader.offersRefresh {
            Button("Refresh") { Task { await loader.refresh() } }
                .buttonStyle(ActivityLinkButtonStyle())
                .padding(.horizontal, 6)
        }
    }
}
