import ShuttleCore
import SwiftUI

// See docs/notes/implementation-notes.md#detail-panel
struct TaskOutputPanel: View {
    let loader: TaskOutputLoader
    var density = ThreadDensity.defaultValue
    let onOpenFile: (FileChange, URL) -> Void

    static func loader(task: TaskItem, currentTask: @escaping () -> TaskItem?,
                       loadTranscript: @escaping (TaskOutput) async -> SessionController?,
                       logInterval: Duration = .seconds(1), keepsBlankLines: Bool = false) -> TaskOutputLoader {
        TaskOutputLoader(currentOutput: { currentTask()?.output ?? task.output },
                         isRunning: { currentTask()?.status == .running }, loadTranscript: loadTranscript,
                         logInterval: logInterval, keepsBlankLines: keepsBlankLines)
    }

    var body: some View {
        TaskOutputContentView(content: loader.content, density: density, isRunning: { loader.source.isRunning },
                              onReaderAway: { loader.readerIsAway = $0 }, onOpenFile: onOpenFile)
            .environment(\.commandRunner, nil)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .modifier(RunsLoader(loader: loader))
    }
}

struct TaskStatusLine: View {
    /// The row as the detail opened.
    let task: TaskItem
    let currentTask: () -> TaskItem?
    /// The model its transcript names, for a row that was saved without one.
    var transcriptModel: () -> String? = { nil }
    @Environment(\.modelCatalog) private var catalog

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            Text(verbatim: text(now: context.date, catalog: catalog))
                .monospacedDigit()
        }
    }

    func text(now: Date, catalog: EngineCatalog = .empty) -> String {
        let status = Self.text(of: currentTask() ?? (task.status == .running ? nil : task), now: now)
        guard task.kind == .subagent, let model = (currentTask() ?? task).model ?? transcriptModel() else { return status }
        return status + " · " + catalog.modelName(for: model)
    }

    nonisolated static func text(of task: TaskItem?, now: Date) -> String {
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

/// Apart from the panel's body, so a change in the task's row doesn't build the output view again.
private struct RunsLoader: ViewModifier {
    let loader: TaskOutputLoader

    func body(content: Content) -> some View {
        content.task(id: loader.source) { await loader.run() }
    }
}

struct TaskOutputContentView: View {
    static let unavailableText = "The output is no longer available."

    static func emptyText(isRunning: Bool) -> String { isRunning ? "No output yet." : "No output." }

    let content: TaskOutputLoader.Content
    var density = ThreadDensity.defaultValue
    var isRunning: () -> Bool = { false }
    var onReaderAway: (Bool) -> Void = { _ in }
    var onOpenFile: (FileChange, URL) -> Void = { _, _ in }

    var body: some View {
        switch content {
        case .loading:
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .log(""):
            PanelNote { Self.emptyText(isRunning: isRunning()) }
        case .log(let text):
            TaskLogView(text: text, onReaderAway: onReaderAway)
        case .transcript(let controller):
            ThreadView(controller: controller, density: density,
                       onOpenFile: { onOpenFile($0, controller.request.folder) })
                .onScrollGeometryChange(for: Bool.self) { ScrollMetrics($0).isAwayFromTheEnd } action: { _, isAway in
                    onReaderAway(isAway)
                }
        case .unavailable:
            PanelNote { Self.unavailableText }
        }
    }
}

private struct PanelNote: View {
    let text: () -> String

    var body: some View {
        Text(verbatim: text())
            .font(.system(size: TypeSize.body))
            .foregroundStyle(ActivityPalette.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct TaskLogView: View {
    let text: String
    let onReaderAway: (Bool) -> Void

    @State private var position = ScrollPosition()
    @State private var follow = ScrollFollow()
    @State private var throttle = ScrollThrottle()

    var body: some View {
        ScrollView {
            Text(verbatim: text)
                .font(.system(size: TypeSize.code, design: .monospaced))
                .foregroundStyle(ActivityPalette.logText)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .background { ReaderScrollObserver(onScroll: readerScrolled) }
        }
        .scrollPosition($position)
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .defaultScrollAnchor(.top, for: .sizeChanges)
        .onScrollGeometryChange(for: ScrollMetrics.self) { ScrollMetrics($0) } action: { _, new in
            if follow.scrolled(to: new) { scrollToTheEndSoon() }
        }
        .onChange(of: follow.isFollowing) { _, isFollowing in onReaderAway(!isFollowing) }
        .background(ActivityPalette.logBox)
    }

    // See docs/notes/implementation-notes.md#detail-panel
    private func readerScrolled(_ scroll: ReaderScroll) {
        if case .wheel(let isUp, _) = scroll {
            follow.readerScrolled(.wheel(up: isUp, isSlight: true))
        } else {
            follow.readerScrolled(scroll)
        }
    }

    private func scrollToTheEndSoon() {
        guard throttle.request() else { return }
        Task {
            try? await Task.sleep(for: .milliseconds(50))
            throttle.fired()
            if follow.isFollowing { position.scrollTo(edge: .bottom) }
        }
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

// See docs/notes/implementation-notes.md#detail-panel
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
    private let keepsBlankLines: Bool

    /// `currentOutput` is read at every load, since the engine may replace a row's output while the detail is open.
    init(currentOutput: @escaping () -> TaskOutput?, isRunning: @escaping () -> Bool,
         loadTranscript: @escaping (TaskOutput) async -> SessionController?, logInterval: Duration = .seconds(1),
         keepsBlankLines: Bool = false) {
        self.currentOutput = currentOutput
        self.isRunning = isRunning
        self.loadTranscript = loadTranscript
        self.logInterval = logInterval
        self.keepsBlankLines = keepsBlankLines
    }

    convenience init(output: TaskOutput?, isRunning: @escaping () -> Bool,
                     loadTranscript: @escaping (TaskOutput) async -> SessionController?,
                     logInterval: Duration = .seconds(1)) {
        self.init(currentOutput: { output }, isRunning: isRunning, loadTranscript: loadTranscript,
                  logInterval: logInterval)
    }

    var transcriptModel: String? {
        if case .transcript(let controller) = content { controller.model.model } else { nil }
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
            let log = await Self.readLog(url, keepsBlankLines: keepsBlankLines)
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

    @concurrent nonisolated private static func readLog(_ url: URL, keepsBlankLines: Bool) async -> Log? {
        let maxBytes = 262_144
        guard let lines = TaskLogTail.lines(of: url, maxBytes: maxBytes, count: .max,
                                            keepsBlankLines: keepsBlankLines) else { return nil }
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        return Log(text: lines.joined(separator: "\n"), lacksItsStart: size > maxBytes)
    }
}
