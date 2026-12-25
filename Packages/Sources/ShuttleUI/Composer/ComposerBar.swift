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

extension ComposerBar where Folder == ComposerChip, Mode == ComposerChip, Context == ContextMeter,
    Model == ComposerChip {
    public init(folderName: String, modeName: String, modelName: String) {
        self.init {
            ComposerChip(folderName, systemImage: "folder", tone: .secondary)
        } mode: {
            ComposerChip(modeName, systemImage: "shield", tone: .secondary)
        } context: {
            ContextMeter(menu: .constant(nil), usage: nil)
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
                    .font(.symbol(12))
            }
            Text(title)
                .lineLimit(1)
            if showsChevron {
                Image(systemName: "chevron.down")
                    .font(.symbol(8, .semibold))
                    .foregroundStyle(ShuttleTheme.secondaryText)
            }
        }
        .font(.system(size: TypeSize.detail))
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
                .modifier(ComposerChipFrame(background: background, isHovered: isHovered))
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
    var isHovered = false

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 10)
            .frame(height: 28)
            .hoverFill(background, in: Capsule(), isHovered: isHovered)
            .contentShape(Capsule())
    }
}

enum ComposerLook {
    static let hoverFill = ActivityPalette.menuHover
    static let pressedFill = ActivityPalette.menuPressed
    static let plusFill = ActivityPalette.code
    static let boxShape = Corner.shape(Corner.box)
    static let menuShape = Corner.shape(Corner.block)
    nonisolated static let boxSpace = "ComposerBox"
    /// The thread and the composer under it, below the window's toolbar.
    nonisolated static let sessionSpace = "Session"
    static let rowShape = Corner.shape(Corner.row)
    static let maxWidth: CGFloat = 680
    static let buttonSize: CGFloat = 32
}
