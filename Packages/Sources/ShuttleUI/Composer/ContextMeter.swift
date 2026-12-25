import ShuttleCore
import SwiftUI

nonisolated enum ContextLevel: Equatable {
    case normal, warning, critical

    init(fraction: Double) {
        self = fraction >= 0.9 ? .critical : fraction >= 0.7 ? .warning : .normal
    }

    @MainActor var color: Color {
        switch self {
        case .normal: ShuttleTheme.accent
        case .warning: ShuttleTheme.warning
        case .critical: ShuttleTheme.error
        }
    }
}

// See docs/notes/implementation-notes.md#context-meter
public struct ContextMeter: View {
    @Binding private var menu: ComposerMenu?
    private let usage: ContextUsage?

    public init(menu: Binding<ComposerMenu?>, usage: ContextUsage?) {
        _menu = menu
        self.usage = usage
    }

    nonisolated static func chipText(_ usage: ContextUsage?) -> String {
        usage.map { ActivityFormat.percent($0.fraction) } ?? "Context"
    }

    public var body: some View {
        let isOpen = menu == .context
        Button { menu = isOpen ? nil : .context } label: {
            HStack(spacing: 6) {
                ContextRing(fraction: usage?.fraction)
                Text(Self.chipText(usage))
                    .monospacedDigit()
                    .lineLimit(1)
            }
            .font(.system(size: TypeSize.detail))
            .foregroundStyle(ShuttleTheme.secondaryText)
        }
        .buttonStyle(ComposerChipButtonStyle(isOpen: isOpen))
        .help("Context used")
        .accessibilityLabel("Context used")
        .accessibilityValue(usage == nil ? "unknown" : Self.chipText(usage))
        .composerMenu(isPresented: isOpen, edge: .trailing, onDismiss: { menu = nil }) {
            ContextPopover(usage: usage)
        }
    }
}

struct ContextRing: View {
    let fraction: Double?

    private static let stroke: CGFloat = 1.75

    var body: some View {
        ZStack {
            Circle().stroke(ShuttleTheme.hairline, lineWidth: Self.stroke)
            if let fraction {
                Circle()
                    .trim(from: 0, to: fraction)
                    .stroke(ContextLevel(fraction: fraction).color, lineWidth: Self.stroke)
                    .rotationEffect(.degrees(-90))
            }
        }
        .frame(width: 10.5, height: 10.5)
        .frame(width: 14, height: 14)
        .accessibilityHidden(true)
    }
}
