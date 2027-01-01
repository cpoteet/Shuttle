import SwiftUI

public enum PanelContent: Equatable, Sendable { case none, activity, detail }

enum PanelWidth {
    static let activity: CGFloat = 312

    static func detail(available: CGFloat) -> CGFloat {
        min(max((available / 2).rounded(.down), 420), 720)
    }

    static func of(_ content: PanelContent, available: CGFloat) -> CGFloat {
        switch content {
        case .none: 0
        case .activity: activity
        case .detail: detail(available: available)
        }
    }
}

enum PanelPlacement: Equatable {
    case hidden, docked, overThread

    static let threadMinWidth: CGFloat = 420

    init(content: PanelContent, available: CGFloat) {
        guard content != .none else {
            self = .hidden
            return
        }
        let panel = PanelWidth.of(content, available: available)
        self = available >= Self.threadMinWidth + panel ? .docked : .overThread
    }
}

/// Where a change of the panel starts: how far things are drawn from where they are laid out.
struct PanelMove: Equatable {
    /// Positive for a panel that comes, negative for one that goes.
    let panelOffset: CGFloat
    let threadShift: CGFloat

    /// Where the text starts in a thread of `width`, as `ThreadView` and the message box lay out their column.
    private static func textEdge(_ width: CGFloat) -> CGFloat {
        max((width - ComposerLook.maxWidth) / 2, 24)
    }

    /// `panelWidth` is the width of the panel that comes, or of the one that goes when none comes.
    init(from: PanelPlacement, to: PanelPlacement, panelWidth: CGFloat, oldWidth: CGFloat? = nil, available: CGFloat) {
        panelOffset = from == to || from != .hidden && to != .hidden ? 0 : to == .hidden ? -panelWidth : panelWidth
        let before = from == .docked ? oldWidth ?? panelWidth : 0
        let after = to == .docked ? panelWidth : 0
        threadShift = to == .overThread ? 0 : Self.textEdge(available - before) - Self.textEdge(available - after)
    }
}

// See docs/notes/implementation-notes.md#main-window
public struct SessionLayout<Thread: View, Composer: View, Panel: View>: View {
    private let content: PanelContent
    private let moves: Bool
    private let isStart: Bool
    private let isArriving: Bool
    private let flight: SendFlight?
    private let thread: Thread
    private let composer: Composer
    private let panel: Panel

    @State private var last = LastPanel<Panel>()
    /// The content of the last move, so a body that runs before the next one knows it is due.
    @State private var settled: PanelContent
    /// The panel that slides out.
    @State private var leaving: PanelContent?
    @State private var closings = 0
    @State private var isOpen: Bool
    @State private var shift = Lag()
    @State private var panelShift = Lag()
    @State private var swap = Lag()
    @State private var composerHeight = StartPlacement.composerHeight
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale

    /// Without `moves`, a change of content shows in place. `isStart`: no message yet, so the composer is in the middle.
    /// `isArriving`: the checklist was just finished, so the composer rises into place.
    public init(content: PanelContent, moves: Bool = true, isStart: Bool = false, isArriving: Bool = false, flight: SendFlight? = nil,
                @ViewBuilder thread: () -> Thread, @ViewBuilder composer: () -> Composer, @ViewBuilder panel: () -> Panel) {
        self.content = content
        self.moves = moves
        self.isStart = isStart
        self.isArriving = isArriving
        self.flight = flight
        self.thread = thread()
        self.composer = composer()
        self.panel = panel()
        _settled = State(initialValue: content)
        _isOpen = State(initialValue: content != .none)
    }

    private var isClosing: Bool { content == .none }

    /// What the panel shows, the one that slides out included.
    private var shown: PanelContent {
        guard isClosing, moves else { return content }
        return settled == .none ? leaving ?? .none : settled
    }

    public var body: some View {
        let _ = isClosing ? () : last.keep(panel)
        GeometryReader { proxy in
            let available = proxy.size.width
            let placement = PanelPlacement(content: content, available: available)
            let width = PanelWidth.of(content, available: available)
            let move = move(available: available)
            let middle = StartPlacement(size: CGSize(width: available - (placement == .docked ? width : 0),
                                                     height: proxy.size.height),
                                        composerHeight: composerHeight, panel: placement, isStart: isStart)
            VStack(spacing: 0) {
                PlainBox(fills: true) { thread }
                    .environment(\.widthUnderPanel, placement == .overThread ? width : 0)
                    .environment(\.startPlacement, middle)
                    .frame(minHeight: 120)
                    .anchorPreference(key: ThreadBounds.self, value: .bounds) { $0 }
                composer
                    .modifier(ArrivalRise(isArriving: isArriving))
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { composerHeight = $0 }
                    .offset(y: -middle.composerLift)
                    .animation(Motion.send.move(reduceMotion: reduceMotion), value: middle.composerLift > 0)
                    .layoutPriority(1)
            }
            .environment(\.isArriving, isArriving)
            .frame(minWidth: PanelPlacement.threadMinWidth, maxWidth: .infinity, maxHeight: .infinity)
            .overlay { if let flight { SendFlightView(flight: flight) } }
            .coordinateSpace(.named(ComposerLook.sessionSpace))
            .animation(slide) {
                $0.modifier(Shift(scale: displayScale, start: shift.start + move.threadShift, done: shift.end)
                    .ignoredByLayout())
            }
            .padding(.trailing, placement == .docked ? width : 0)
            .overlayPreferenceValue(ThreadBounds.self, alignment: .topTrailing) { thread in
                panelSlot(threadBounds: thread, available: available, move: move)
            }
            .onChange(of: content, initial: true) { start(move) }
        }
        .task(id: closings) {
            guard leaving != nil else { return }
            try? await Task.sleep(for: .seconds(Motion.move.rawValue + 0.1))
            if !Task.isCancelled { leaving = nil }
        }
    }

    private var slide: Animation? { moves ? Motion.move.move(reduceMotion: reduceMotion) : nil }
    private var fade: Animation? { moves ? Motion.swap.fade() : nil }

    /// One place for both placements, so a resize doesn't rebuild an open detail.
    @ViewBuilder
    private func panelSlot(threadBounds: Anchor<CGRect>?, available: CGFloat, move: PanelMove) -> some View {
        let placement = PanelPlacement(content: shown, available: available)
        let width = PanelWidth.of(shown, available: available)
        let end = isClosing && !reduceMotion ? width : 0
        if placement != .hidden {
            GeometryReader { proxy in
                let height = placement == .docked ? proxy.size.height : threadBounds.map { proxy[$0].height }
                last.panel
                    .disabled(isClosing)
                    .accessibilityHidden(isClosing)
                    .animation(fade) {
                        $0.modifier(FadeIn(start: swap.start + (isSwapDue ? 1 : 0), done: swap.end))
                    }
                    .background { PanelBackground() }
                    .frame(width: width, height: height)
                    .overlay(alignment: .bottom) {
                        if placement == .overThread {
                            Rectangle().fill(ActivityPalette.hairline).frame(height: 1)
                        }
                    }
                    // Else its title is drawn again in every frame.
                    .geometryGroup()
                    .animation(slide) {
                        $0.modifier(Shift(scale: displayScale, start: end + panelShift.start + move.panelOffset,
                                          done: panelShift.end).ignoredByLayout())
                    }
                    .animation(fade) { $0.opacity(reduceMotion && !isOpen ? 0 : 1) }
                    .allowsHitTesting(!isClosing)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
    }

    // MARK: - Moving

    /// The move that is due: none once `content` has settled.
    private func move(available: CGFloat) -> PanelMove {
        func placement(_ content: PanelContent) -> PanelPlacement {
            PanelPlacement(content: content, available: available)
        }
        func width(_ content: PanelContent) -> CGFloat { PanelWidth.of(content, available: available) }
        guard settled != content, moves, !reduceMotion else {
            return PanelMove(from: .hidden, to: .hidden, panelWidth: 0, available: available)
        }
        return PanelMove(from: placement(settled), to: placement(content),
                         panelWidth: width(isClosing ? settled : content), oldWidth: width(settled),
                         available: available)
    }

    private var isSwapDue: Bool { moves && settled != content && settled != .none && content != .none }

    private func start(_ move: PanelMove) {
        guard settled != content else { return }
        shift.go(move.threadShift)
        panelShift.go(move.panelOffset)
        if isSwapDue { swap.go(1) }
        leaving = isClosing && moves ? settled : nil
        if isClosing { closings += 1 }
        settled = content
        isOpen = !isClosing
    }
}

/// The view a closing panel keeps, since by then its owner has nothing left to show.
private final class LastPanel<Panel> {
    private(set) var panel: Panel?

    func keep(_ panel: Panel) { self.panel = panel }
}

// See docs/notes/implementation-notes.md#panel-moves
struct Lag {
    /// Jumps by each new distance, and `end` follows it with the animation.
    private(set) var start: CGFloat = 0
    private(set) var end: CGFloat = 0

    mutating func go(_ distance: CGFloat) {
        start += distance
        end += distance
    }
}

extension CGFloat {
    /// Between two pixels, every frame would draw the text again.
    func wholePixels(_ length: CGFloat) -> CGFloat { (length * self).rounded() / self }
}

struct Shift: GeometryEffect {
    let scale: CGFloat
    let start: CGFloat
    var done: CGFloat

    var animatableData: CGFloat {
        get { done }
        set { done = newValue }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: scale.wholePixels(start - done), y: 0))
    }
}

private struct FadeIn: ViewModifier, Animatable {
    let start: CGFloat
    var done: CGFloat

    nonisolated var animatableData: CGFloat {
        get { done }
        set { done = newValue }
    }

    func body(content: Content) -> some View {
        let left = min(max(start - done, 0), 1)
        // `done` is animated already; animated again, the fade would trail behind.
        content.opacity(1 - left).animation(nil, value: left)
    }
}

extension EnvironmentValues {
    /// How much of the thread's trailing side the panel covers.
    @Entry var widthUnderPanel: CGFloat = 0
}

private struct ThreadBounds: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = value ?? nextValue()
    }
}
