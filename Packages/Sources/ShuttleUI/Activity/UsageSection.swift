import ShuttleCore
import SwiftUI

struct UsageSection: View {
    let usage: [AgentUsage]
    let stats: SessionStats
    @Binding var isCollapsed: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ActivitySectionHeader(title: "Usage", isCollapsed: $isCollapsed)
            if !isCollapsed {
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(usage) { agent in
                            AgentUsageGroup(agent: agent, showsName: usage.count >= 2, now: context.date)
                        }
                        SessionStatsRows(stats: stats)
                    }
                }
            }
        }
    }
}

struct AgentUsageGroup: View {
    let agent: AgentUsage
    let showsName: Bool
    let now: Date

    @Environment(\.openURL) private var openURL

    private var heading: String {
        guard let plan = agent.usage?.planName, !plan.isEmpty else { return "Plan usage limits" }
        return "Plan usage limits · \(plan)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if showsName {
                Text(verbatim: agent.agentName)
                    .font(.system(size: TypeSize.small, weight: .semibold))
                    .padding(.horizontal, 4)
            }
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: heading)
                    .font(.system(size: TypeSize.small))
                    .foregroundStyle(ActivityPalette.secondary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if let pageURL = agent.pageURL {
                    Button("See all →") { openURL(pageURL) }
                        .buttonStyle(ActivityLinkButtonStyle())
                }
            }
            .padding(.horizontal, 4)
            if let reading = agent.usage {
                ForEach(reading.windows, id: \.key) { window in
                    UsageWindowRow(window: window, now: now)
                }
            }
            if let line = Self.caption(for: agent.usage, now: now) {
                caption(line)
            }
        }
    }

    nonisolated static func caption(for reading: PlanUsage?, now: Date) -> String? {
        guard let reading, !reading.windows.isEmpty else { return "No usage reading yet" }
        return ActivityFormat.isStale(reading.readAt, now: now) ? ActivityFormat.updated(reading.readAt, now: now) : nil
    }

    private func caption(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.system(size: TypeSize.small))
            .foregroundStyle(ActivityPalette.secondary)
            .padding(.horizontal, 4)
    }
}

struct UsageWindowRow: View {
    let window: UsageWindow
    let now: Date

    private var fraction: Double {
        window.fraction.isFinite ? min(max(window.fraction, 0), 1) : 0
    }

    nonisolated static func hasReset(_ window: UsageWindow, now: Date) -> Bool {
        window.resetsAt.map { $0 <= now } ?? false
    }

    nonisolated static func resetLine(_ window: UsageWindow, now: Date, calendar: Calendar,
                                      locale: Locale) -> String? {
        guard let resetsAt = window.resetsAt, !hasReset(window, now: now) else { return nil }
        return ActivityFormat.resets(resetsAt, now: now, calendar: calendar, locale: locale)
    }

    private var barColor: Color {
        switch window.severity {
        case .normal: ShuttleTheme.accent
        case .warning: ActivityPalette.warning
        case .critical: ActivityPalette.failed
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(verbatim: window.title)
                Spacer(minLength: 8)
                Text(verbatim: ActivityFormat.percent(window.fraction))
                    .monospacedDigit()
                    .foregroundStyle(ActivityPalette.value)
            }
            .font(.system(size: TypeSize.body))
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(ActivityPalette.track)
                .frame(height: 4)
                .overlay(alignment: .leading) {
                    GeometryReader { proxy in
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(barColor)
                            .frame(width: proxy.size.width * fraction)
                    }
                }
                .accessibilityElement()
                .accessibilityLabel(Text(verbatim: window.title))
                .accessibilityValue(Text(verbatim: ActivityFormat.percent(window.fraction)))
            if let line = Self.resetLine(window, now: now, calendar: .autoupdatingCurrent,
                                         locale: .autoupdatingCurrent) {
                Text(verbatim: line)
                    .font(.system(size: TypeSize.small))
                    .foregroundStyle(ActivityPalette.secondary)
            }
        }
        .opacity(Self.hasReset(window, now: now) ? 0.45 : 1)
        .padding(.top, 4)
        .padding(.horizontal, 4)
        .padding(.bottom, 2)
    }
}

struct SessionStatsRows: View {
    let stats: SessionStats

    private var tokens: String {
        stats.tokensKnown ? ActivityFormat.tokens(stats.totalTokens) : "—"
    }

    private var cacheHit: String {
        guard stats.tokensKnown, let fraction = stats.cacheHitFraction else { return "—" }
        return ActivityFormat.percent(fraction)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("This session")
                .font(.system(size: TypeSize.small))
                .foregroundStyle(ActivityPalette.secondary)
                .padding(.top, 8)
                .padding(.bottom, 2)
                .padding(.horizontal, 4)
            row("Tokens") { value(tokens) }
            row("Cache hit") { value(cacheHit) }
            row("Active") { value(ActivityFormat.active(ms: stats.activeMs)) }
            row("Lines") {
                HStack(spacing: 8) {
                    Text(verbatim: "+\(stats.linesAdded)").foregroundStyle(ActivityPalette.completed)
                    Text(verbatim: "\u{2212}\(stats.linesRemoved)").foregroundStyle(ActivityPalette.failed)
                }
                .font(.system(size: TypeSize.code, design: .monospaced))
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Lines"))
            .accessibilityValue(Text(verbatim: ActivityFormat.lines(added: stats.linesAdded,
                                                                    removed: stats.linesRemoved)))
        }
    }

    private func row(_ label: LocalizedStringKey, @ViewBuilder value: () -> some View) -> some View {
        HStack {
            Text(label)
            Spacer(minLength: 8)
            value()
        }
        .font(.system(size: TypeSize.body))
        .padding(.vertical, 3)
        .padding(.horizontal, 4)
    }

    private func value(_ text: String) -> some View {
        Text(verbatim: text)
            .monospacedDigit()
            .foregroundStyle(ActivityPalette.value)
    }
}
