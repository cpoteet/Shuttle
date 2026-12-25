import ShuttleCore
import SwiftUI

nonisolated struct ActivityTaskGroups {
    let running: [TaskItem]
    let finished: [TaskItem]

    init(tasks: [TaskItem]) {
        let indexed = Array(tasks.enumerated())
        running = Self.newestFirst(indexed.filter { $0.element.status == .running }) { $0.startedAt }
        finished = Self.newestFirst(indexed.filter { $0.element.status != .running }) { $0.endedAt ?? $0.startedAt }
    }

    private static func newestFirst(_ rows: [(offset: Int, element: TaskItem)],
                                    date: (TaskItem) -> Date?) -> [TaskItem] {
        rows.sorted { lhs, rhs in
            let left = date(lhs.element) ?? .distantPast
            let right = date(rhs.element) ?? .distantPast
            return left != right ? left > right : lhs.offset > rhs.offset
        }
        .map(\.element)
    }
}

nonisolated enum TaskTitle {
    static func of(_ task: TaskItem) -> String {
        if !task.description.allSatisfy(\.isWhitespace) { return task.description }
        return switch task.kind {
        case .command: "Command"
        case .subagent: "Subagent"
        case .other: "Task"
        }
    }
}

struct TaskSections: View {
    let groups: ActivityTaskGroups
    let reportsTasks: Bool
    let canStop: Bool
    let stoppingIDs: Set<String>
    let highlightedID: String?
    @Binding var isCollapsed: Bool
    let onStop: (String) -> Void
    let onOpen: (TaskItem) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    nonisolated static func emptyMessage(_ groups: ActivityTaskGroups, reportsTasks: Bool) -> String? {
        guard groups.running.isEmpty, groups.finished.isEmpty else { return nil }
        return reportsTasks ? "Nothing running right now." : "This agent doesn't report background tasks."
    }

    nonisolated static func offersStop(_ task: TaskItem, canStop: Bool) -> Bool {
        canStop && task.canStop
    }

    nonisolated static func scrollID(_ taskID: String) -> String {
        "task-" + taskID
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ActivitySectionHeader(title: "Background tasks", isCollapsed: $isCollapsed)
            if !isCollapsed {
                if let message = Self.emptyMessage(groups, reportsTasks: reportsTasks) {
                    if reportsTasks {
                        RestingThreads()
                            .padding(RunOut.around)
                            .transition(RunOut())
                    }
                    Text(verbatim: message)
                        .font(.system(size: TypeSize.detail))
                        .foregroundStyle(ActivityPalette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: reportsTasks ? .center : .leading)
                        .padding(.horizontal, 4)
                        .padding(.vertical, reportsTasks ? 4 : 0)
                        .transition(.opacity)
                }
                if !groups.running.isEmpty {
                    ActivityGroupLabel(text: "Running · \(groups.running.count)")
                    ForEach(groups.running) { task in
                        RunningTaskCard(task: task, canStop: Self.offersStop(task, canStop: canStop),
                                        isStopping: stoppingIDs.contains(task.id),
                                        isHighlighted: highlightedID == task.id, onStop: onStop, onOpen: onOpen)
                            .id(Self.scrollID(task.id))
                            .transition(.opacity.combined(with: .offset(y: 10)))
                    }
                }
                if !groups.finished.isEmpty {
                    ActivityGroupLabel(text: "Finished · \(groups.finished.count)")
                        .padding(.top, groups.running.isEmpty ? 0 : 10)
                    ForEach(groups.finished) { task in
                        FinishedTaskRow(task: task, isHighlighted: highlightedID == task.id, onOpen: onOpen)
                            .id(Self.scrollID(task.id))
                            .transition(.opacity.combined(with: .offset(y: 10)))
                    }
                }
            }
        }
        .animation(Motion.move.move(reduceMotion: reduceMotion), value: groups.running.map(\.id) + ["|"] + groups.finished.map(\.id))
    }
}

struct RestingThreads: View {
    nonisolated static let line: CGFloat = 3
    nonisolated static let gap: CGFloat = 5
    nonisolated static let height = 5 * line + 4 * gap

    var body: some View {
        VStack(spacing: Self.gap) {
            ForEach(0..<5) { Capsule().fill(ActivityPalette.thread($0)).frame(height: Self.line) }
        }
        .accessibilityHidden(true)
    }
}

/// The threads run out to the right, one after another, and in from the left.
private struct RunOut: Transition {
    static let around = EdgeInsets(top: 8, leading: 4, bottom: 0, trailing: 4)

    func body(content: Content, phase: TransitionPhase) -> some View {
        content.mask {
            ThreadsLeft(out: phase == .didDisappear ? 1 : 0, awaited: phase == .willAppear ? 1 : 0)
                .padding(Self.around)
        }
    }
}

nonisolated struct ThreadsLeft: Shape {
    private static let threads = 5
    private static let delay = 0.12

    var out: Double
    var awaited: Double

    var animatableData: AnimatablePair<Double, Double> {
        get { AnimatablePair(out, awaited) }
        set { (out, awaited) = (newValue.first, newValue.second) }
    }

    func path(in rect: CGRect) -> Path {
        func share(_ time: Double, of thread: Int) -> CGFloat {
            let late = Double(thread) * Self.delay
            return min(max((time - late) / (1 - Double(Self.threads - 1) * Self.delay), 0), 1)
        }
        let height = RestingThreads.line + RestingThreads.gap
        var path = Path()
        for thread in 0..<Self.threads {
            let start = share(out, of: thread) * rect.width
            let end = (1 - share(awaited, of: Self.threads - 1 - thread)) * rect.width
            path.addRect(CGRect(x: rect.minX + start, y: rect.minY + CGFloat(thread) * height - RestingThreads.gap / 2,
                                width: max(end - start, 0), height: height))
        }
        return path
    }
}

// MARK: - Running

struct RunningTaskCard: View {
    let task: TaskItem
    let canStop: Bool
    let isStopping: Bool
    let isHighlighted: Bool
    let onStop: (String) -> Void
    let onOpen: (TaskItem) -> Void

    @State private var tail: [String] = []

    private var title: String { TaskTitle.of(task) }

    private var logURL: URL? {
        guard task.kind != .subagent, case .log(let url) = task.output else { return nil }
        return url
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                ActivitySpinner()
                Text(verbatim: title)
                    .font(.system(size: TypeSize.body, weight: .semibold,
                                  design: task.kind == .command ? .monospaced : .default))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let startedAt = task.startedAt {
                    TimelineView(.periodic(from: startedAt, by: 1)) { context in
                        Text(verbatim: ActivityFormat.elapsed(seconds: context.date.timeIntervalSince(startedAt)))
                            .font(.system(size: TypeSize.small).monospacedDigit())
                            .foregroundStyle(ActivityPalette.secondary)
                    }
                }
                if canStop {
                    Button {
                        onStop(task.id)
                    } label: {
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(ActivityPalette.text)
                            .frame(width: 9, height: 9)
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(ActivityChipButtonStyle())
                    .disabled(isStopping)
                    .help(isStopping ? "Stopping…" : "Stop")
                    .accessibilityLabel(Text(verbatim: "Stop \(title)"))
                }
            }
            detail
            if let output = task.output {
                Button(output.linkTitle) { onOpen(task) }
                    .buttonStyle(ActivityLinkButtonStyle())
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ActivityPalette.card, in: Corner.shape(Corner.block))
        .overlay {
            Corner.shape(Corner.block)
                .fill(ShuttleTheme.accent.opacity(isHighlighted ? 0.08 : 0))
                .allowsHitTesting(false)
        }
        .overlay {
            Corner.shape(Corner.block)
                .strokeBorder(isHighlighted ? ShuttleTheme.accent : ActivityPalette.hairline, lineWidth: 1)
        }
        .accessibilityElement(children: .contain)
        .task(id: logURL) { await pollTail() }
    }

    @ViewBuilder
    private var detail: some View {
        if task.kind == .subagent {
            Text(verbatim: task.activity.map { "Subagent · \($0)" } ?? "Subagent")
                .font(.system(size: TypeSize.small))
                .foregroundStyle(ActivityPalette.secondary)
                .lineLimit(2)
        } else if logURL != nil, !tail.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(tail.enumerated()), id: \.offset) { _, line in
                    Text(verbatim: line)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .font(.system(size: TypeSize.small, design: .monospaced))
            .foregroundStyle(ActivityPalette.logText)
            .padding(.vertical, 7)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(ActivityPalette.logBox, in: Corner.shape(Corner.small))
        } else if let activity = task.activity {
            Text(verbatim: activity)
                .font(.system(size: TypeSize.small))
                .foregroundStyle(ActivityPalette.secondary)
                .lineLimit(2)
        }
    }

    private func pollTail() async {
        guard let url = logURL else {
            tail = []
            return
        }
        while !Task.isCancelled {
            let lines = await Self.readTail(url) ?? []
            if lines != tail { tail = lines }
            try? await Task.sleep(for: .seconds(1))
        }
    }

    @concurrent nonisolated private static func readTail(_ url: URL) async -> [String]? {
        TaskLogTail.lines(of: url, maxBytes: 4_096, count: 2)
    }
}

private extension TaskOutput {
    var linkTitle: String {
        switch self {
        case .log: "View output →"
        case .transcript, .conversation: "View transcript →"
        }
    }
}

// MARK: - Finished

struct FinishedTaskRow: View {
    let task: TaskItem
    let isHighlighted: Bool
    let onOpen: (TaskItem) -> Void

    @State private var isHovered = false

    private var duration: String? {
        guard let startedAt = task.startedAt, let endedAt = task.endedAt else { return nil }
        return ActivityFormat.elapsed(seconds: endedAt.timeIntervalSince(startedAt))
    }

    var body: some View {
        if task.output != nil {
            Button { onOpen(task) } label: { row }
                .buttonStyle(.plain)
                .onHover { isHovered = $0 }
        } else {
            row
        }
    }

    private var row: some View {
        HStack(spacing: 10) {
            TaskStatusDot(status: task.status)
            Text(verbatim: TaskTitle.of(task))
                .font(.system(size: TypeSize.body))
                .foregroundStyle(ActivityPalette.text)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let duration {
                Text(verbatim: duration)
                    .font(.system(size: TypeSize.small).monospacedDigit())
                    .foregroundStyle(ActivityPalette.secondary)
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 10)
        .hoverFill(background, in: Corner.shape(Corner.row), isHovered: isHovered)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var background: Color {
        if isHighlighted { return ShuttleTheme.accent.opacity(0.12) }
        return isHovered ? ActivityPalette.hover : .clear
    }
}

struct TaskStatusDot: View {
    let status: TaskStatus

    var body: some View {
        Text(verbatim: glyph)
            .font(.system(size: glyphSize, weight: .bold))
            .foregroundStyle(status == .running ? ActivityPalette.onAccent : .white)
            .frame(width: 16, height: 16)
            .background(fill, in: Circle())
            .accessibilityLabel(Text(label))
    }

    private var glyph: String {
        switch status {
        case .completed: "✓"
        case .failed: "!"
        case .stopped: "■"
        case .ended, .running: "–"
        }
    }

    private var glyphSize: CGFloat { status == .stopped ? 7 : 10 }

    private var fill: Color {
        switch status {
        case .completed: ActivityPalette.completed
        case .failed: ActivityPalette.failed
        case .stopped, .ended: ActivityPalette.muted
        case .running: ShuttleTheme.accent
        }
    }

    private var label: LocalizedStringKey {
        switch status {
        case .completed: "Completed"
        case .failed: "Failed"
        case .stopped: "Stopped"
        case .ended: "Ended"
        case .running: "Running"
        }
    }
}
