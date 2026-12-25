import SwiftUI

// See docs/notes/implementation-notes.md#the-message-flies
/// A sent message's way from the message box to its row, which hides its bubble meanwhile.
@MainActor @Observable public final class SendFlight {
    /// How long a hidden bubble waits for its row to say where it is, and a sent text for its message.
    nonisolated static let patience: Duration = .milliseconds(150)
    /// About six lines in the box; taller text wraps too differently there.
    nonisolated static let tallest: CGFloat = 140

    struct Air: Equatable {
        let id: UUID
        let text: String
        let from: CGRect
        var to: CGRect
        var isCommand = false
        var skillNames: Set<String> = []
    }

    struct Waiting: Equatable {
        let text: String
        let from: CGRect
    }

    /// A text that left the box and whose row isn't there yet.
    private(set) var waiting: Waiting?
    private(set) var hidden: UUID?
    /// A message that didn't fly and comes up in its place.
    private(set) var rising: UUID?
    private(set) var inAir: Air?
    /// From the send to the landing. Its own property: `inAir` changes with every step of the scroll.
    private(set) var isUnderWay = false
    @ObservationIgnored private var timer: Task<Void, Never>?

    public init() {}

    nonisolated static func flies(text: String, attachments: Int, height: CGFloat, reduceMotion: Bool) -> Bool {
        !text.isEmpty && attachments == 0 && height <= tallest && !reduceMotion
    }

    /// `from`: the text in the message box, in the session's space.
    func leave(_ text: String, from: CGRect) {
        end()
        waiting = Waiting(text: text, from: from)
        isUnderWay = true
        after(Self.patience) { $0.end() }
    }

    func arrive(_ id: UUID) {
        let left = waiting
        end()
        guard let left else {
            rising = id
            after(.milliseconds(20)) { $0.rising = nil }
            return
        }
        waiting = left
        isUnderWay = true
        hidden = id
        after(Self.patience) { $0.end() }
    }

    /// Where the hidden bubble is; again whenever the thread's scroll moves it.
    func land(at frame: CGRect, isCommand: Bool = false, skillNames: Set<String> = []) {
        if inAir != nil {
            inAir?.to = frame
        } else if let hidden, let left = waiting {
            inAir = Air(id: hidden, text: left.text, from: left.from, to: frame, isCommand: isCommand,
                        skillNames: skillNames)
            waiting = nil
            after(.seconds(Motion.send.rawValue)) { $0.end() }
        }
    }

    public func end() {
        timer?.cancel()
        if waiting != nil { waiting = nil }
        if hidden != nil { hidden = nil }
        if rising != nil { rising = nil }
        if inAir != nil { inAir = nil }
        if isUnderWay { isUnderWay = false }
    }

    private func after(_ time: Duration, _ action: @escaping (SendFlight) -> Void) {
        timer?.cancel()
        timer = Task { [weak self] in
            try? await Task.sleep(for: time)
            if let self, !Task.isCancelled { action(self) }
        }
    }
}

// MARK: - Views

/// The copy that flies, over the thread and the composer.
struct SendFlightView: View {
    let flight: SendFlight

    var body: some View {
        if let air = flight.inAir {
            FlyingBubble(air: air)
                .id(air.id)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        } else if let waiting = flight.waiting {
            let start = UserBubble.around(waiting.from)
            UserBubble.text(waiting.text, isCommand: false, skillNames: [])
                .frame(width: start.width, height: start.height, alignment: .leading)
                .offset(x: start.minX, y: start.minY)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

private struct FlyingBubble: View {
    let air: SendFlight.Air
    @State private var hasLeft = false
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        UserBubble.text(air.text, isCommand: air.isCommand, skillNames: air.skillNames)
            .frame(width: air.to.width, height: air.to.height, alignment: .leading)
            .modifier(Flying(share: hasLeft ? 1 : 0, from: air.from, to: air.to, scale: displayScale))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .onAppear { withAnimation(Motion.send.curve) { hasLeft = true } }
    }
}

/// The text has its final width from the start; the bubble around it takes shape on the way.
private struct Flying: ViewModifier, Animatable {
    private static let filled = 0.9

    var share: CGFloat
    let from: CGRect
    let to: CGRect
    let scale: CGFloat

    nonisolated var animatableData: CGFloat {
        get { share }
        set { share = newValue }
    }

    func body(content: Content) -> some View {
        let start = UserBubble.around(from)
        content
            .background(alignment: .topLeading) {
                Corner.shape(Corner.card)
                    .fill(ShuttleTheme.bubble)
                    .frame(width: way(min(start.width, to.width), to.width),
                           height: way(min(start.height, to.height), to.height))
                    .opacity(min(share / Self.filled, 1))
            }
            .offset(x: scale.wholePixels(way(start.minX, to.minX)), y: scale.wholePixels(way(start.minY, to.minY)))
            // `share` is animated already; see docs/notes/implementation-notes.md#panel-moves
            .animation(nil, value: share)
    }

    private func way(_ start: CGFloat, _ end: CGFloat) -> CGFloat { start + (end - start) * share }
}

/// On the bubble of the message sent last: hidden while its copy flies, and says where it is.
struct FlightTarget: ViewModifier {
    let flight: SendFlight?
    let id: UUID?
    let isCommand: Bool
    let skillNames: Set<String>

    func body(content: Content) -> some View {
        if let flight {
            let isHidden = flight.hidden != nil && flight.hidden == id
            content
                .opacity(isHidden ? 0 : 1)
                .background {
                    if isHidden {
                        Color.clear.onGeometryChange(for: CGRect.self) {
                            $0.frame(in: .named(ComposerLook.sessionSpace))
                        } action: { flight.land(at: $0, isCommand: isCommand, skillNames: skillNames) }
                    }
                }
        } else {
            content
        }
    }
}

/// On the whole message sent last, for one that doesn't fly.
struct RisesInPlace: ViewModifier {
    private static let distance: CGFloat = 7

    let flight: SendFlight?
    let id: UUID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if let flight {
            let isBelow = flight.rising != nil && flight.rising == id
            content
                .opacity(isBelow ? 0 : 1)
                .offset(y: isBelow && !reduceMotion ? Self.distance : 0)
                .animation(isBelow ? nil : Motion.move.fade(), value: isBelow)
        } else {
            content
        }
    }
}
