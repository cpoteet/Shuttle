import AppKit
import SwiftUI

// See docs/notes/implementation-notes.md#into-the-message-box
/// From the checklist into the message box, in seconds. What comes after `begin` is counted from there.
public nonisolated enum Arrival {
    /// The last step's check, before the list folds.
    static let check = 0.3
    static let fold = 0.36
    /// The list is all but gone by then.
    public static let begin = 0.5

    static let ribbon = 1.15
    static let greetingDelay = 0.25
    static let boxDelay = 0.42
    static let boxRise = 0.55
    static let ringDelay = 0.75
    static let ring = 1.05
    static let ringGap = 0.055

    static let folded = check + fold
    public static let end = begin + ringDelay + ring + 4 * ringGap + 0.1
}

extension EnvironmentValues {
    /// The checklist was just finished in this session.
    @Entry var isArriving = false
}

/// Comes in from below once the ribbon passes. It is there and can have the focus all along.
struct ArrivalRise: ViewModifier {
    let isArriving: Bool

    @State private var isUp = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let distance: CGFloat = 70

    func body(content: Content) -> some View {
        let isBelow = isArriving && !isUp
        content
            .opacity(isBelow ? 0 : 1)
            .offset(y: isBelow && !reduceMotion ? Self.distance : 0)
            .onChange(of: isArriving, initial: true) {
                isUp = false
                guard isArriving else { return }
                withAnimation(reduceMotion ? Motion.swap.fade()
                    : Motion.curve(over: Arrival.boxRise).delay(Arrival.begin + Arrival.boxDelay)) {
                    isUp = true
                }
            }
    }
}

struct ArrivalFade: ViewModifier {
    let isArriving: Bool

    @State private var isIn = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .opacity(isArriving && !isIn ? 0 : 1)
            .onChange(of: isArriving, initial: true) {
                isIn = false
                guard isArriving else { return }
                let fade = Motion.move.fade()
                withAnimation(reduceMotion ? fade : fade.delay(Arrival.begin + Arrival.greetingDelay)) { isIn = true }
            }
    }
}

extension View {
    /// The ribbon's colors run once around the message box.
    func arrivalRing(plays: Bool) -> some View { modifier(ArrivalRing(plays: plays)) }
}

private struct ArrivalRing: ViewModifier {
    let plays: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.overlay {
            if plays, !reduceMotion {
                LoopingLayers(make: { ArrivalRingView(frame: .zero) }, isStill: false)
                    .padding(-ArrivalRingView.outset)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

final class ArrivalRingView: LoopingLayerView {
    static let runKey = "run"
    static let outset: CGFloat = 4
    private static let width: CGFloat = 3
    /// Of the way around.
    private static let length = 0.13

    private let stripes = (0..<5).map { _ in CAShapeLayer() }
    private var hasBegun = false

    override var drawnLayers: [CAShapeLayer] { stripes }

    override func color(using resolve: (Color) -> CGColor) {
        for (index, stripe) in stripes.enumerated() {
            stripe.strokeColor = resolve(ActivityPalette.thread(index))
            stripe.fillColor = nil
        }
    }

    override func shape(in bounds: CGRect) {
        // Just outside the box's edge, whose corners it follows.
        let edge = bounds.insetBy(dx: Self.outset - Self.width / 2, dy: Self.outset - Self.width / 2)
        let radius = min(Corner.box + Self.width / 2, edge.height / 2)
        for (index, stripe) in stripes.enumerated() {
            stripe.path = Self.outline(of: edge, radius: radius, isFlipped: layer?.contentsAreFlipped() == true)
            stripe.lineWidth = Self.width
            stripe.lineCap = .round
            stripe.opacity = 0
            stripe.zPosition = CGFloat(-index)
        }
        run()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        run()
    }

    /// Clockwise from the upper left.
    private static func outline(of edge: CGRect, radius: CGFloat, isFlipped: Bool) -> CGPath {
        let path = CGMutablePath()
        let (top, bottom) = isFlipped ? (edge.minY, edge.maxY) : (edge.maxY, edge.minY)
        path.move(to: CGPoint(x: edge.minX + radius, y: top))
        for (corner, next) in [(CGPoint(x: edge.maxX, y: top), CGPoint(x: edge.maxX, y: bottom)),
                               (CGPoint(x: edge.maxX, y: bottom), CGPoint(x: edge.minX, y: bottom)),
                               (CGPoint(x: edge.minX, y: bottom), CGPoint(x: edge.minX, y: top)),
                               (CGPoint(x: edge.minX, y: top), CGPoint(x: edge.maxX, y: top))] {
            path.addArc(tangent1End: corner, tangent2End: next, radius: radius)
        }
        path.closeSubpath()
        return path
    }

    /// The first layout can come before the window or after it.
    private func run() {
        guard !hasBegun, window != nil, !bounds.isEmpty else { return }
        hasBegun = true
        for (index, stripe) in stripes.enumerated() {
            let whole = 1 + Self.length
            let head = Self.keyframes("strokeEnd", [0, 1, 1], at: [0, 1 / whole, 1])
            let tail = Self.keyframes("strokeStart", [0, 0, 1], at: [0, Self.length / whole, 1])
            let shown = Self.keyframes("opacity", [0, 1, 1, 0], at: [0, 0.06, 0.86, 1])
            let run = CAAnimationGroup()
            run.animations = [head, tail, shown]
            run.duration = Arrival.ring
            run.timingFunction = CAMediaTimingFunction(controlPoints: 0.45, 0.05, 0.35, 1)
            run.beginTime = stripe.convertTime(CACurrentMediaTime(), from: nil) + Arrival.begin + Arrival.ringDelay
                + Double(index) * Arrival.ringGap
            stripe.add(run, forKey: Self.runKey)
        }
    }

    private static func keyframes(_ key: String, _ values: [Double], at times: [Double]) -> CAKeyframeAnimation {
        let frames = CAKeyframeAnimation(keyPath: key)
        frames.values = values
        frames.keyTimes = times.map { NSNumber(value: $0) }
        frames.duration = Arrival.ring
        return frames
    }
}
