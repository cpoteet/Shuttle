import AppKit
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

    public static let width: CGFloat = 312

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
                            ChecklistSection(checklist: checklist, isCollapsed: $checklistCollapsed)
                            ActivitySectionDivider()
                        }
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
        .frame(width: Self.width)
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

nonisolated enum ActivityPalette {
    static let background = dynamic(0xFBFBFC, 0x1E1E20)
    static let hairline = dynamic(0xE6E6E9, 0x3A3A3F)
    static let headerRule = dynamic(0xEFEFF2, 0x2F2F33)
    static let divider = dynamic(0xE9E9EC, 0x34343A)
    static let text = dynamic(0x1C1C1E, 0xECECEF)
    static let secondary = dynamic(0x6B6B73, 0x9C9CA4)
    static let value = dynamic(0x55555D, 0xB6B6BE)
    static let card = dynamic(0xFFFFFF, 0x2A2A2E)
    static let logBox = dynamic(0xF4F4F6, 0x222225)
    static let logText = dynamic(0x4A4A52, 0xC6C6CE)
    static let track = dynamic(0xE6E6EA, 0x3A3A3F)
    static let hover = dynamic(0xEDEDF0, 0x36363C)
    static let chipText = dynamic(0x4A4A52, 0xC6C6CE)
    static let link = dynamic(0x3451C7, 0x8AA0F2)
    static let linkHover = dynamic(0x23389A, 0xB3C1F7)
    static let spinnerTrack = dynamic(0xC9D1F5, 0x3D4672)
    static let completed = dynamic(0x2F7D4F, 0x4FB57A)
    static let failed = dynamic(0xB42318, 0xF0685C)
    static let warning = dynamic(0xC2410C, 0xF08A4B)
    static let muted = dynamic(0x8E8E96, 0x707078)
    static let taskChip = dynamic(0xEEF1FD, 0x262C48)
    static let taskChipText = dynamic(0x23389A, 0xB3C1F7)
    static let taskChipElapsed = dynamic(0x4A5BA8, 0x8E9CD8)

    private static func dynamic(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return rgb(isDark ? dark : light)
        })
    }

    private static func rgb(_ hex: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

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
