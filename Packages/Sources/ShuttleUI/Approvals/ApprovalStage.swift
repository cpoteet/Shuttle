import ShuttleCore
import SwiftUI

// See docs/notes/implementation-notes.md#cards-that-rise-and-sink
/// Where a card rises out of the message box below it, and sinks back once it is answered.
public struct ApprovalStage<Card: View>: View {
    private let request: ApprovalRequest?
    private let card: (ApprovalRequest) -> Card

    @State private var last = LastRequest()
    /// Up from the update after the one that brings a card, so it starts below.
    @State private var isUp: Bool
    /// The card that rose; one that follows while it is up takes its place without a trip.
    @State private var risen: String?
    @State private var isSinking = false
    @State private var sinkings = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale

    public init(request: ApprovalRequest?, @ViewBuilder card: @escaping (ApprovalRequest) -> Card) {
        self.request = request
        self.card = card
        _isUp = State(initialValue: request != nil)
        _risen = State(initialValue: request?.id)
    }

    public var body: some View {
        let _ = last.follow(request)
        let isLeaving = request == nil
        let isAway = isLeaving || !isUp
        StageLayout(isOpen: !isLeaving) {
            if let shown = last.request, !isLeaving || isUp || isSinking {
                card(shown)
                    .id(last.visit)
                    .environment(\.isCardLeaving, isLeaving)
                    .environment(\.replacesACard, isUp && shown.id != risen)
                    .disabled(isLeaving)
                    .accessibilityHidden(isLeaving)
                    .geometryGroup()
                    .animation(Motion.move.move(reduceMotion: reduceMotion)) {
                        $0.modifier(Rise(scale: displayScale, away: isAway && !reduceMotion ? 1 : 0).ignoredByLayout())
                    }
                    .animation(Motion.move.fade()) { $0.opacity(isAway ? 0 : 1) }
                    .allowsHitTesting(!isLeaving)
            }
        }
        .clipShape(AboveTheBox())
        .onChange(of: request?.id) { old, new in
            if old == nil { risen = new }
            isUp = new != nil
            isSinking = new == nil
            if new == nil { sinkings += 1 }
        }
        .task(id: sinkings) {
            guard isSinking else { return }
            try? await Task.sleep(for: .seconds(Motion.move.rawValue + 0.1))
            if !Task.isCancelled { isSinking = false }
        }
    }
}

/// The request a sinking card still shows, since by then its owner has none.
private final class LastRequest {
    private(set) var request: ApprovalRequest?
    /// Counts the times a card came. A request can come back with its id while its answered card still sinks.
    private(set) var visit = 0
    private var isOpen = false

    func follow(_ request: ApprovalRequest?) {
        if let request {
            if !isOpen { visit += 1 }
            self.request = request
        }
        isOpen = request != nil
    }
}

/// Gives a card its height at once, and gives it back at once: a sinking card is drawn over the thread.
private struct StageLayout: Layout {
    let isOpen: Bool

    func makeCache(subviews: Subviews) -> CGSize { .zero }
    func updateCache(_ cache: inout CGSize, subviews: Subviews) {}

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout CGSize) -> CGSize {
        guard let card = subviews.first else { return .zero }
        return isOpen ? card.sizeThatFits(proposal) : CGSize(width: cache.width, height: 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout CGSize) {
        guard let card = subviews.first else { return }
        if isOpen { cache = bounds.size }
        card.place(at: CGPoint(x: bounds.minX, y: bounds.maxY), anchor: .bottomLeading, proposal: ProposedViewSize(cache))
    }
}

private struct Rise: GeometryEffect {
    private static let distance: CGFloat = 26

    let scale: CGFloat
    var away: CGFloat

    var animatableData: CGFloat {
        get { away }
        set { away = newValue }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 0, y: scale.wholePixels(Self.distance * away)))
    }
}

/// Hides what is still below the message box's top edge, and nothing on the other sides.
nonisolated private struct AboveTheBox: Shape {
    func path(in rect: CGRect) -> Path {
        let room: CGFloat = 2_000
        return Path(CGRect(x: rect.minX - room, y: rect.minY - room, width: rect.width + 2 * room,
                           height: rect.height + room))
    }
}

extension EnvironmentValues {
    /// Answered or withdrawn, and only still on screen to sink.
    @Entry var isCardLeaving = false
    /// Whether a card took the place of one that was up, so only what is in it comes in.
    @Entry var replacesACard = false
}
