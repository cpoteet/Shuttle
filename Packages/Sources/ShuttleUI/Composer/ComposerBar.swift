import SwiftUI

public struct ComposerBar<Folder: View, Mode: View, Context: View, Model: View>: View {
    private let folder: Folder
    private let mode: Mode
    private let context: Context
    private let model: Model

    public init(@ViewBuilder folder: () -> Folder, @ViewBuilder mode: () -> Mode,
                @ViewBuilder context: () -> Context, @ViewBuilder model: () -> Model) {
        self.folder = folder()
        self.mode = mode()
        self.context = context()
        self.model = model()
    }

    public var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 2) {
                folder
                mode
            }
            Spacer(minLength: 0)
            HStack(spacing: 2) {
                context
                model
            }
        }
        .padding(.top, 6)
        .padding(.horizontal, 2)
    }
}

extension ComposerBar where Folder == ComposerChip, Mode == ComposerChip, Context == ContextMeterPlaceholder,
    Model == ComposerChip {
    public init(folderName: String, modeName: String, modelName: String) {
        self.init {
            ComposerChip(folderName, systemImage: "folder", tone: .secondary)
        } mode: {
            ComposerChip(modeName, systemImage: "shield", tone: .secondary)
        } context: {
            ContextMeterPlaceholder()
        } model: {
            ComposerChip(modelName, showsChevron: true, tone: .primary)
        }
    }
}

// MARK: - Chips

public enum ComposerChipTone: Sendable {
    case primary
    case secondary
    case tertiary

    var color: Color {
        switch self {
        case .primary: .primary
        case .secondary: ShuttleTheme.secondaryText
        case .tertiary: ShuttleTheme.tertiaryText
        }
    }
}

public struct ComposerChipLabel: View {
    private let title: String
    private let systemImage: String?
    private let showsChevron: Bool
    private let tone: ComposerChipTone

    public init(_ title: String, systemImage: String? = nil, showsChevron: Bool = false,
                tone: ComposerChipTone = .secondary) {
        self.title = title
        self.systemImage = systemImage
        self.showsChevron = showsChevron
        self.tone = tone
    }

    public var body: some View {
        HStack(spacing: 6) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 12))
            }
            Text(title)
                .lineLimit(1)
            if showsChevron {
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(ShuttleTheme.secondaryText)
            }
        }
        .font(.system(size: 12.5))
        .foregroundStyle(tone.color)
    }
}

public struct ComposerChip: View {
    private let label: ComposerChipLabel

    public init(_ title: String, systemImage: String? = nil, showsChevron: Bool = false,
                tone: ComposerChipTone = .secondary) {
        label = ComposerChipLabel(title, systemImage: systemImage, showsChevron: showsChevron, tone: tone)
    }

    public var body: some View {
        label.modifier(ComposerChipFrame(background: .clear))
    }
}

/// For a chip that opens a menu: `isOpen` keeps the hover background while the menu shows.
public struct ComposerChipButtonStyle: ButtonStyle {
    private let isOpen: Bool

    public init(isOpen: Bool = false) {
        self.isOpen = isOpen
    }

    public func makeBody(configuration: Configuration) -> some View {
        HoverChip(configuration: configuration, isOpen: isOpen)
    }

    private struct HoverChip: View {
        let configuration: Configuration
        let isOpen: Bool
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .modifier(ComposerChipFrame(background: background))
                .onHover { isHovered = $0 }
        }

        private var background: Color {
            if configuration.isPressed || isOpen { return ComposerLook.pressedFill }
            return isHovered ? ComposerLook.hoverFill : .clear
        }
    }
}

struct ComposerChipFrame: ViewModifier {
    let background: Color

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(background, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}

public struct ContextMeterPlaceholder: View {
    public init() {}

    public var body: some View {
        HStack(spacing: 6) {
            Circle()
                .stroke(ShuttleTheme.hairline, lineWidth: 2)
                .frame(width: 12, height: 12)
            Text("Context")
        }
        .font(.system(size: 12.5))
        .foregroundStyle(ShuttleTheme.tertiaryText)
        .modifier(ComposerChipFrame(background: .clear))
        .help("Context used")
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Context used: unknown")
    }
}

enum ComposerLook {
    static let hoverFill = Color.primary.opacity(0.06)
    static let pressedFill = Color.primary.opacity(0.09)
    static let plusFill = Color.primary.opacity(0.04)
    static let boxShape = RoundedRectangle(cornerRadius: 14, style: .continuous)
    static let menuShape = RoundedRectangle(cornerRadius: 12, style: .continuous)
    nonisolated static let boxSpace = "ComposerBox"
    static let rowShape = RoundedRectangle(cornerRadius: 7, style: .continuous)
    static let maxWidth: CGFloat = 680
    static let buttonSize: CGFloat = 32
}
