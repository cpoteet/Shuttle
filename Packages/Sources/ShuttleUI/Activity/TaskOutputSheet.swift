import ShuttleCore
import SwiftUI

// See docs/notes/implementation-notes.md#output-and-transcript-sheet
public struct TaskOutputSheet: View {
    private let task: TaskItem
    private let currentTask: () -> TaskItem?
    private let onClose: () -> Void
    @State private var loader: TaskOutputLoader

    /// `task` is the row as the sheet opened; `currentTask` reads the same row as it stands, nil once it is gone.
    public init(task: TaskItem, currentTask: @escaping () -> TaskItem?,
                loadTranscript: @escaping (TaskOutput) async -> SessionController?, onClose: @escaping () -> Void) {
        self.task = task
        self.currentTask = currentTask
        self.onClose = onClose
        _loader = State(initialValue: Self.loader(task: task, currentTask: currentTask, loadTranscript: loadTranscript))
    }

    static func loader(task: TaskItem, currentTask: @escaping () -> TaskItem?,
                       loadTranscript: @escaping (TaskOutput) async -> SessionController?) -> TaskOutputLoader {
        TaskOutputLoader(currentOutput: { currentTask()?.output ?? task.output },
                         isRunning: { currentTask()?.status == .running }, loadTranscript: loadTranscript)
    }

    public var body: some View {
        VStack(spacing: 0) {
            header
            TaskOutputContentView(content: loader.content)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            footer
        }
        .frame(width: 720, height: 560)
        .background(ActivityPalette.background)
        .foregroundStyle(ActivityPalette.text)
        .task { await loader.run() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: TaskTitle.of(task))
                .font(.system(size: 15, weight: .semibold, design: task.kind == .command ? .monospaced : .default))
                .lineLimit(1)
                .truncationMode(.middle)
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Text(verbatim: statusLine(now: context.date))
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(ActivityPalette.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .overlay(alignment: .bottom) {
            Rectangle().fill(ActivityPalette.headerRule).frame(height: 1)
        }
    }

    private var footer: some View {
        HStack {
            if loader.offersRefresh {
                Button("Refresh") { Task { await loader.refresh() } }
            }
            Spacer()
            Button("Done", action: onClose)
                .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .overlay(alignment: .top) {
            Rectangle().fill(ActivityPalette.headerRule).frame(height: 1)
        }
    }

    func statusLine(now: Date) -> String {
        Self.statusLine(of: currentTask() ?? (task.status == .running ? nil : task), now: now)
    }

    nonisolated static func statusLine(of task: TaskItem?, now: Date) -> String {
        guard let task else { return "Ended" }
        let status: String
        switch task.status {
        case .running:
            guard let startedAt = task.startedAt else { return "Running" }
            return "Running · " + ActivityFormat.elapsed(seconds: now.timeIntervalSince(startedAt))
        case .completed: status = "Completed"
        case .failed: status = "Failed"
        case .stopped: status = "Stopped"
        case .ended: status = "Ended"
        }
        guard let startedAt = task.startedAt, let endedAt = task.endedAt else { return status }
        return status + " · " + ActivityFormat.elapsed(seconds: endedAt.timeIntervalSince(startedAt))
    }
}

struct TaskOutputContentView: View {
    static let unavailableText = "The output is no longer available."

    let content: TaskOutputLoader.Content

    var body: some View {
        switch content {
        case .loading:
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .log(let text):
            ScrollView {
                Text(verbatim: text)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(ActivityPalette.logText)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
            }
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .background(ActivityPalette.logBox)
        case .transcript(let controller):
            ThreadView(controller: controller, density: .full)
        case .unavailable:
            Text(verbatim: Self.unavailableText)
                .font(.system(size: 13))
                .foregroundStyle(ActivityPalette.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

// See docs/notes/implementation-notes.md#output-and-transcript-sheet
@Observable
final class TaskOutputLoader {
    enum Content: Equatable {
        case loading
        case log(String)
        case transcript(SessionController)
        case unavailable

        static func == (lhs: Content, rhs: Content) -> Bool {
            switch (lhs, rhs) {
            case (.loading, .loading), (.unavailable, .unavailable): true
            case (.log(let left), .log(let right)): left == right
            case (.transcript(let left), .transcript(let right)): left === right
            default: false
            }
        }
    }

    private(set) var content = Content.loading
    /// A transcript last read while its task ran, so a later read may show more.
    private(set) var offersRefresh = false

    private let currentOutput: () -> TaskOutput?
    private let isRunning: () -> Bool
    private let loadTranscript: (TaskOutput) async -> SessionController?
    private let logInterval: Duration

    /// `currentOutput` is read at every load, since the engine may replace a row's output while the sheet is open.
    init(currentOutput: @escaping () -> TaskOutput?, isRunning: @escaping () -> Bool,
         loadTranscript: @escaping (TaskOutput) async -> SessionController?, logInterval: Duration = .seconds(1)) {
        self.currentOutput = currentOutput
        self.isRunning = isRunning
        self.loadTranscript = loadTranscript
        self.logInterval = logInterval
    }

    convenience init(output: TaskOutput?, isRunning: @escaping () -> Bool,
                     loadTranscript: @escaping (TaskOutput) async -> SessionController?,
                     logInterval: Duration = .seconds(1)) {
        self.init(currentOutput: { output }, isRunning: isRunning, loadTranscript: loadTranscript,
                  logInterval: logInterval)
    }

    func run() async {
        while !Task.isCancelled {
            let wasRunning = isRunning()
            let isTranscript = Self.isTranscript(currentOutput())
            await refresh()
            guard wasRunning, !isTranscript else { return }
            try? await Task.sleep(for: logInterval)
        }
    }

    func refresh() async {
        let output = currentOutput()
        if Self.isTranscript(output) { offersRefresh = isRunning() }
        switch output {
        case nil:
            content = .unavailable
        case .log(let url):
            let next = await Self.readLog(url).map(Content.log) ?? .unavailable
            if next != content { content = next }
        case .transcript?, .conversation?:
            guard let output, let controller = await loadTranscript(output) else {
                if content == .loading { content = .unavailable }
                return
            }
            if case .transcript(let shown) = content, shown.model.items == controller.model.items { return }
            content = .transcript(controller)
        }
    }

    private static func isTranscript(_ output: TaskOutput?) -> Bool {
        switch output {
        case .transcript?, .conversation?: true
        case .log?, nil: false
        }
    }

    @concurrent nonisolated private static func readLog(_ url: URL) async -> String? {
        TaskLogTail.lines(of: url, maxBytes: 262_144, count: .max)?.joined(separator: "\n")
    }
}
