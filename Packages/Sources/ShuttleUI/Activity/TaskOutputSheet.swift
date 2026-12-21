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
        self.init(task: task, currentTask: currentTask,
                  loader: Self.loader(task: task, currentTask: currentTask, loadTranscript: loadTranscript),
                  onClose: onClose)
    }

    init(task: TaskItem, currentTask: @escaping () -> TaskItem?, loader: TaskOutputLoader,
         onClose: @escaping () -> Void) {
        self.task = task
        self.currentTask = currentTask
        self.onClose = onClose
        _loader = State(initialValue: loader)
    }

    static func loader(task: TaskItem, currentTask: @escaping () -> TaskItem?,
                       loadTranscript: @escaping (TaskOutput) async -> SessionController?,
                       logInterval: Duration = .seconds(1)) -> TaskOutputLoader {
        TaskOutputLoader(currentOutput: { currentTask()?.output ?? task.output },
                         isRunning: { currentTask()?.status == .running }, loadTranscript: loadTranscript,
                         logInterval: logInterval)
    }

    public var body: some View {
        VStack(spacing: 0) {
            header
            TaskOutputContentView(content: loader.content) { loader.readerIsAway = $0 }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            footer
        }
        .frame(width: 720, height: 560)
        .background(ActivityPalette.background)
        .foregroundStyle(ActivityPalette.text)
        .modifier(RunsLoader(loader: loader))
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

/// Apart from the sheet's body, so a change in the task's row doesn't build the output view again.
private struct RunsLoader: ViewModifier {
    let loader: TaskOutputLoader

    func body(content: Content) -> some View {
        content.task(id: loader.source) { await loader.run() }
    }
}

struct TaskOutputContentView: View {
    static let unavailableText = "The output is no longer available."

    let content: TaskOutputLoader.Content
    var onReaderAway: (Bool) -> Void = { _ in }

    var body: some View {
        switch content {
        case .loading:
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .log(let text):
            TaskLogView(text: text, onReaderAway: onReaderAway)
        case .transcript(let controller):
            ThreadView(controller: controller, density: .full)
                .onScrollGeometryChange(for: Bool.self) { ScrollMetrics($0).isAwayFromTheEnd } action: { _, isAway in
                    onReaderAway(isAway)
                }
        case .unavailable:
            Text(verbatim: Self.unavailableText)
                .font(.system(size: 13))
                .foregroundStyle(ActivityPalette.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct TaskLogView: View {
    let text: String
    let onReaderAway: (Bool) -> Void

    @State private var position = ScrollPosition()
    @State private var follow = ScrollFollow()

    var body: some View {
        ScrollView {
            Text(verbatim: text)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(ActivityPalette.logText)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
        }
        .scrollPosition($position)
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .defaultScrollAnchor(.top, for: .sizeChanges)
        .onScrollPhaseChange { _, phase in follow.phaseChanged(to: phase) }
        .onScrollGeometryChange(for: ScrollMetrics.self) { ScrollMetrics($0) } action: { old, new in
            if follow.scrolled(from: old, to: new) { position.scrollTo(edge: .bottom) }
        }
        .onChange(of: follow.isFollowing) { _, isFollowing in onReaderAway(!isFollowing) }
        .background(ActivityPalette.logBox)
    }
}

private extension ScrollMetrics {
    init(_ geometry: ScrollGeometry) {
        self.init(contentHeight: geometry.contentSize.height, containerHeight: geometry.containerSize.height,
                  offset: geometry.contentOffset.y + geometry.contentInsets.top,
                  distanceFromBottom: geometry.contentSize.height - geometry.visibleRect.maxY)
    }

    var isAwayFromTheEnd: Bool { distanceFromBottom > ScrollFollow.bottomSlack }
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

    /// Where the output comes from and whether it may still grow.
    struct Source: Equatable {
        let output: TaskOutput?
        let isRunning: Bool

        var isTranscript: Bool {
            switch output {
            case .transcript?, .conversation?: true
            case .log?, nil: false
            }
        }
    }

    private struct Log {
        let text: String
        let lacksItsStart: Bool
    }

    private(set) var content = Content.loading
    /// A transcript last read while its task ran, so a later read may show more.
    private(set) var offersRefresh = false

    @ObservationIgnored var readerIsAway = false {
        didSet {
            guard !readerIsAway, holdsBackLog else { return }
            Task { await refresh() }
        }
    }
    @ObservationIgnored private var holdsBackLog = false
    @ObservationIgnored private var lastLoad = 0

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

    var source: Source { Source(output: currentOutput(), isRunning: isRunning()) }

    /// Reads a log until its task ends, and a transcript once unless that would move a reader who scrolled up.
    func run() async {
        while !Task.isCancelled {
            let source = source
            if source.isTranscript, await wouldMoveTheReader() { return }
            await load(source, keepsPlace: true)
            guard source.isRunning, !source.isTranscript else { return }
            try? await Task.sleep(for: logInterval)
        }
    }

    func refresh() async {
        await load(source, keepsPlace: false)
    }

    /// Another transcript starts again at its end; one just shown is away from it until the thread lands there.
    private func wouldMoveTheReader() async -> Bool {
        guard case .transcript = content, readerIsAway else { return false }
        try? await Task.sleep(for: ScrollFollow.toggleSettleTime)
        return readerIsAway
    }

    private func load(_ source: Source, keepsPlace: Bool) async {
        lastLoad += 1
        let load = lastLoad
        switch source.output {
        case nil:
            content = .unavailable
        case .log(let url):
            let log = await Self.readLog(url)
            guard load == lastLoad else { return }
            show(log)
        case .transcript?, .conversation?:
            guard let output = source.output else { return }
            let controller = await loadTranscript(output)
            if keepsPlace, await wouldMoveTheReader() { return }
            guard load == lastLoad else { return }
            show(controller, isRunning: source.isRunning)
        }
    }

    private func show(_ log: Log?) {
        if let log, log.lacksItsStart, readerIsAway, case .log = content {
            holdsBackLog = true
            return
        }
        holdsBackLog = false
        let next = log.map { Content.log($0.text) } ?? .unavailable
        if next != content { content = next }
    }

    private func show(_ controller: SessionController?, isRunning: Bool) {
        if case .transcript(let shown) = content {
            guard let controller else { return }
            offersRefresh = isRunning
            if shown.model.items != controller.model.items { content = .transcript(controller) }
        } else {
            offersRefresh = isRunning
            content = controller.map(Content.transcript) ?? .unavailable
        }
    }

    @concurrent nonisolated private static func readLog(_ url: URL) async -> Log? {
        let maxBytes = 262_144
        guard let lines = TaskLogTail.lines(of: url, maxBytes: maxBytes, count: .max) else { return nil }
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        return Log(text: lines.joined(separator: "\n"), lacksItsStart: size > maxBytes)
    }
}
