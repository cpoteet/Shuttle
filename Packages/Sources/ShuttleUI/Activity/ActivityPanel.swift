import ShuttleCore
import SwiftUI

public nonisolated struct AgentUsage: Identifiable, Sendable, Equatable {
    public let id: EngineID
    public let agentName: String
    public let usage: PlanUsage?
    public let pageURL: URL?

    public init(id: EngineID, agentName: String, usage: PlanUsage?, pageURL: URL?) {
        self.id = id
        self.agentName = agentName
        self.usage = usage
        self.pageURL = pageURL
    }

    /// One per engine that reports plan usage, in the order given.
    public static func groups(for engines: [EngineDescriptor], planUsage: [EngineID: PlanUsage]) -> [AgentUsage] {
        engines.filter(\.capabilities.reportsPlanUsage).map { engine in
            AgentUsage(id: engine.id, agentName: engine.displayName, usage: planUsage[engine.id],
                       pageURL: engine.usagePageURL)
        }
    }
}

// See docs/notes/implementation-notes.md#activity-panel
public struct ActivityPanel: View {
    private let model: SessionModel
    private let usage: [AgentUsage]
    private let reportsBackgroundTasks: Bool
    private let canStop: Bool
    @Binding private var focusedTaskID: String?
    private let onStop: (String) -> Void
    private let onOpen: (TaskItem) -> Void
    private let onClose: () -> Void

    @AppStorage("activity.checklist.collapsed") private var checklistCollapsed = false
    @AppStorage("activity.tasks.collapsed") private var tasksCollapsed = false
    @AppStorage("activity.usage.collapsed") private var usageCollapsed = false
    @State private var highlightedTaskID: String?

    public init(model: SessionModel, usage: [AgentUsage], reportsBackgroundTasks: Bool, canStop: Bool,
                focusedTaskID: Binding<String?>, onStop: @escaping (String) -> Void,
                onOpen: @escaping (TaskItem) -> Void, onClose: @escaping () -> Void) {
        self.model = model
        self.usage = usage
        self.reportsBackgroundTasks = reportsBackgroundTasks
        self.canStop = canStop
        _focusedTaskID = focusedTaskID
        self.onStop = onStop
        self.onOpen = onOpen
        self.onClose = onClose
    }

    public var body: some View {
        VStack(spacing: 0) {
            header
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        if ChecklistSection.isShown(model.checklist), let checklist = model.checklist {
                            ChecklistSection(checklist: checklist,
                                             isWorking: model.isTurnRunning || !model.runningTasks.isEmpty,
                                             isCollapsed: $checklistCollapsed)
                            ActivitySectionDivider()
                        }
                        OutputsSection(model: model)
                        TaskSections(groups: ActivityTaskGroups(tasks: model.tasks),
                                     reportsTasks: reportsBackgroundTasks, canStop: canStop,
                                     stoppingIDs: model.stoppingTaskIDs, highlightedID: highlightedTaskID,
                                     isCollapsed: $tasksCollapsed, onStop: onStop, onOpen: onOpen)
                        ActivitySectionDivider()
                        UsageSection(usage: usage, stats: model.stats, isCollapsed: $usageCollapsed)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .task(id: focusedTaskID) { await focus(using: proxy) }
            }
        }
        .frame(width: PanelWidth.activity)
        .frame(maxHeight: .infinity)
        .foregroundStyle(ActivityPalette.text)
        .background(ActivityPalette.background)
        .overlay(alignment: .leading) {
            Rectangle().fill(ActivityPalette.hairline).frame(width: 1)
        }
        .task(id: highlightedTaskID) {
            guard highlightedTaskID != nil else { return }
            try? await Task.sleep(for: .seconds(1.6))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.4)) { highlightedTaskID = nil }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Activity")
    }

    private var header: some View {
        HStack {
            Text("Activity")
                .font(.system(size: 14, weight: .semibold))
            Spacer()
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .medium))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(ActivityChipButtonStyle())
            .help("Close activity panel")
            .accessibilityLabel("Close activity panel")
        }
        .padding(.leading, 18)
        .padding(.trailing, 12)
        .frame(height: 52)
        .overlay(alignment: .bottom) {
            Rectangle().fill(ActivityPalette.headerRule).frame(height: 1)
        }
    }

    private func focus(using proxy: ScrollViewProxy) async {
        guard let id = focusedTaskID else { return }
        tasksCollapsed = false
        try? await Task.sleep(for: .milliseconds(60))
        guard !Task.isCancelled else { return }
        if model.tasks.contains(where: { $0.id == id }) {
            withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(TaskSections.scrollID(id), anchor: .center) }
            highlightedTaskID = id
        }
        focusedTaskID = nil
    }
}

// MARK: - Shared pieces

struct ActivitySectionHeader<Trailing: View>: View {
    let title: String
    @Binding var isCollapsed: Bool
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { isCollapsed.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Text(verbatim: title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(ActivityPalette.text)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(ActivityPalette.secondary)
                        .rotationEffect(.degrees(isCollapsed ? -90 : 0))
                }
                .padding(.vertical, 2)
                .padding(.horizontal, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: title))
            .accessibilityValue(Text(isCollapsed ? "Collapsed" : "Expanded"))
            Spacer(minLength: 8)
            trailing
        }
    }
}

extension ActivitySectionHeader where Trailing == EmptyView {
    init(title: String, isCollapsed: Binding<Bool>) {
        self.init(title: title, isCollapsed: isCollapsed) { EmptyView() }
    }
}

struct ActivityGroupLabel: View {
    let text: String

    var body: some View {
        Text(verbatim: text.uppercased())
            .font(.system(size: 11, weight: .semibold))
            .tracking(0.44)
            .foregroundStyle(ActivityPalette.secondary)
            .padding(.horizontal, 4)
    }
}

struct ActivitySectionDivider: View {
    var body: some View {
        Rectangle()
            .fill(ActivityPalette.divider)
            .frame(height: 1)
            .padding(.top, 8)
            .padding(.bottom, 2)
    }
}

struct ActivityChipButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Chip(configuration: configuration)
    }

    private struct Chip: View {
        let configuration: Configuration
        @Environment(\.isEnabled) private var isEnabled
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .foregroundStyle(ActivityPalette.chipText)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isHovered || configuration.isPressed ? ActivityPalette.hover : .clear))
                .opacity(isEnabled ? 1 : 0.4)
                .contentShape(Rectangle())
                .onHover { isHovered = $0 && isEnabled }
        }
    }
}

struct ActivityLinkButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Link(configuration: configuration)
    }

    private struct Link: View {
        let configuration: Configuration
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .font(.system(size: 12.5))
                .foregroundStyle(isHovered || configuration.isPressed ? ActivityPalette.linkHover
                                                                      : ActivityPalette.link)
                .contentShape(Rectangle())
                .onHover { isHovered = $0 }
        }
    }
}
