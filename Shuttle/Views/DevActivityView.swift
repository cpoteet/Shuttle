import ShuttleCore
import SwiftUI

struct DevActivityView: View {
    let controller: SessionController

    private var model: SessionModel { controller.model }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                section("Tasks") {
                    if model.tasks.isEmpty {
                        Text("No tasks").foregroundStyle(.secondary)
                    }
                    ForEach(model.tasks) { task in
                        taskRow(task)
                    }
                }
                section("This session") {
                    statRow("Tokens", model.stats.totalTokens.formatted())
                    statRow("Cache hit", model.stats.cacheHitFraction.map(Self.percent) ?? "—")
                    statRow("Active", Self.duration(seconds: Double(model.stats.activeMs) / 1000))
                }
                section("Plan usage") {
                    if model.usage.isEmpty {
                        Text("No usage yet").foregroundStyle(.secondary)
                    }
                    ForEach(model.usage, id: \.name) { window in
                        VStack(alignment: .leading, spacing: 2) {
                            statRow(window.name, Self.percent(window.fraction))
                            if let resetsAt = window.resetsAt {
                                Text(verbatim: "Resets \(resetsAt.formatted(date: .abbreviated, time: .shortened))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        .frame(minWidth: 300, idealWidth: 300, maxWidth: 300, maxHeight: .infinity)
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            content()
        }
    }

    private func statRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(verbatim: label)
            Spacer()
            Text(verbatim: value).monospacedDigit()
        }
    }

    private func taskRow(_ task: TaskItem) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: task.description.isEmpty ? task.id : task.description)
                    .lineLimit(2)
                if task.status == .running && task.kind != .other {
                    Spacer()
                    stopButton(task)
                }
            }
            Group {
                if task.status == .running {
                    TimelineView(.periodic(from: task.startedAt ?? .now, by: 1)) { context in
                        Text(verbatim: details(task, time: elapsed(task, at: context.date)))
                    }
                } else {
                    Text(verbatim: details(task, time: finishedDuration(task)))
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .monospacedDigit()
        }
    }

    private func stopButton(_ task: TaskItem) -> some View {
        let isStopping = model.stoppingTaskIDs.contains(task.id)
        return Button(isStopping ? "Stopping…" : "Stop") {
            Task { await controller.stopTask(id: task.id) }
        }
        .disabled(isStopping)
    }

    private func details(_ task: TaskItem, time: String) -> String {
        "\(Self.label(task.kind)) · \(Self.label(task.status)) · \(time)"
    }

    private func elapsed(_ task: TaskItem, at now: Date) -> String {
        guard let startedAt = task.startedAt else { return "—" }
        return Self.duration(seconds: now.timeIntervalSince(startedAt))
    }

    private func finishedDuration(_ task: TaskItem) -> String {
        guard let startedAt = task.startedAt, let endedAt = task.endedAt else { return "—" }
        return Self.duration(seconds: endedAt.timeIntervalSince(startedAt))
    }

    private static func label(_ kind: TaskKind) -> String {
        switch kind {
        case .command: "command"
        case .subagent: "subagent"
        case .other: "other"
        }
    }

    private static func label(_ status: TaskStatus) -> String {
        switch status {
        case .running: "running"
        case .completed: "completed"
        case .failed: "failed"
        case .stopped: "stopped"
        case .ended: "ended"
        }
    }

    private static func percent(_ fraction: Double) -> String {
        fraction.formatted(.percent.precision(.fractionLength(0)))
    }

    /// "8s", "2m 05s", "1h 03m".
    private static func duration(seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 { return "\(hours)h " + String(format: "%02dm", minutes) }
        if minutes > 0 { return "\(minutes)m " + String(format: "%02ds", secs) }
        return "\(secs)s"
    }
}
