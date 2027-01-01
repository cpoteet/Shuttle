import AppKit
import SwiftUI

/// The icon's S. The ribbon crosses the whole width, draws itself in and runs out; the mark is small and still.
struct RibbonView: View {
    static let height: CGFloat = 216
    private static let markSize = CGSize(width: 84, height: 44)

    var isMark = false
    /// It has drawn itself here before, so it is there at once.
    var isDrawn = false
    /// Before it begins to draw itself.
    var delay = 0.0
    let isLeaving: Bool
    /// Once it has drawn to its end where the user could see it.
    var onDrawn: () -> Void = {}

    @State private var hasShown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        LoopingLayers(make: { RibbonLayerView(drawsItself: !isMark && !isDrawn, runsOut: !isMark, delay: delay) },
                      isStill: reduceMotion) {
            $0.isLeaving = isLeaving
            $0.onDrawn = onDrawn
        }
        .frame(width: isMark ? Self.markSize.width : nil, height: isMark ? Self.markSize.height : nil)
        .frame(maxHeight: isMark ? nil : Self.height)
        .opacity(isFaded ? 0 : 1)
        .animation(Motion.swap.fade(), value: isFaded)
        .onAppear { hasShown = true }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var isFaded: Bool { isMark ? isLeaving : reduceMotion && (isLeaving || !hasShown) }
}

// See docs/notes/implementation-notes.md#new-session-start
final class RibbonLayerView: LoopingLayerView {
    private static let drawTime = Arrival.ribbon
    private static let drawGap = 0.045
    private static let leaveTime = 0.55
    private static let leaveGap = 0.025

    private let drawsItself: Bool
    private let runsOut: Bool
    private let delay: Double
    private let stripes = (0..<5).map { _ in CAShapeLayer() }
    private var hasBegun = false
    private var end: Task<Void, Never>?

    var onDrawn: () -> Void = {}
    var isLeaving = false {
        didSet { if isLeaving, !oldValue, runsOut { runOut() } }
    }

    init(drawsItself: Bool, runsOut: Bool = true, delay: Double = 0) {
        self.delay = delay
        self.drawsItself = drawsItself
        self.runsOut = runsOut
        super.init(frame: .zero)
        clipsToBounds = true
    }

    override var drawnLayers: [CAShapeLayer] { stripes }

    override func color(using resolve: (Color) -> CGColor) {
        for (index, stripe) in stripes.enumerated() {
            stripe.strokeColor = resolve(ActivityPalette.thread(index))
            stripe.fillColor = nil
        }
    }

    /// The proportions of `scripts/make-icon.swift`. Each stripe lies on the one before, so no gap shows between them.
    override func shape(in bounds: CGRect) {
        let tile = bounds.height / 0.67
        let band = tile * 0.17
        let step = band / CGFloat(stripes.count)
        for (index, stripe) in stripes.enumerated() {
            let start = -band / 2 + CGFloat(index) * step
            let width = band / 2 - start
            stripe.lineWidth = width
            stripe.path = Self.curve(in: bounds, radius: tile * 0.125, turn: tile * 0.09, offset: start + width / 2,
                                     isFlipped: layer?.contentsAreFlipped() == true)
        }
        beginIfReady()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { end?.cancel() } else { beginIfReady() }
    }

    /// The first layout can come before the window or after it.
    private func beginIfReady() {
        guard drawsItself, !hasBegun, window != nil, !bounds.isEmpty else { return }
        hasBegun = true
        drawIn()
        let time = isStill ? Motion.swap.rawValue : delay + Self.drawTime + Double(stripes.count - 1) * Self.drawGap
        end = Task { [weak self] in
            try? await Task.sleep(for: .seconds(time))
            guard !Task.isCancelled, let self, !isLeaving,
                  window?.occlusionState.contains(.visible) == true else { return }
            onDrawn()
        }
    }

    /// From the lower left edge to the upper right one.
    private static func curve(in bounds: CGRect, radius: CGFloat, turn: CGFloat, offset: CGFloat,
                              isFlipped: Bool) -> CGPath {
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let outside = bounds.height
        let path = CGMutablePath()
        path.move(to: CGPoint(x: bounds.minX - outside, y: center.y + 2 * radius + offset))
        path.addLine(to: CGPoint(x: center.x + turn, y: center.y + 2 * radius + offset))
        path.addArc(center: CGPoint(x: center.x + turn, y: center.y + radius), radius: radius + offset,
                    startAngle: .pi / 2, endAngle: -.pi / 2, clockwise: true)
        path.addLine(to: CGPoint(x: center.x - turn, y: center.y - offset))
        path.addArc(center: CGPoint(x: center.x - turn, y: center.y - radius), radius: radius - offset,
                    startAngle: .pi / 2, endAngle: .pi * 3 / 2, clockwise: false)
        path.addLine(to: CGPoint(x: bounds.maxX + outside, y: center.y - 2 * radius + offset))
        guard !isFlipped else { return path }
        var upsideDown = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: bounds.minY + bounds.maxY)
        return path.copy(using: &upsideDown) ?? path
    }

    private func drawIn() {
        guard !isStill, !isLeaving else { return }
        run("strokeEnd", for: Self.drawTime, gap: Self.drawGap, after: delay, CAMediaTimingFunction(controlPoints: 0.5, 0, 0.15, 1))
    }

    private func runOut() {
        guard !isStill, window != nil else { return }
        withoutActions { for stripe in stripes { stripe.strokeStart = 1 } }
        run("strokeStart", for: Self.leaveTime, gap: Self.leaveGap, CAMediaTimingFunction(controlPoints: 0.5, 0, 0.6, 1))
    }

    private func run(_ key: String, for time: Double, gap: Double, after delay: Double = 0, _ pace: CAMediaTimingFunction) {
        for (index, stripe) in stripes.enumerated() {
            let move = CABasicAnimation(keyPath: key)
            move.fromValue = 0
            move.toValue = 1
            move.duration = time
            move.timingFunction = pace
            move.beginTime = stripe.convertTime(CACurrentMediaTime(), from: nil) + delay + Double(index) * gap
            move.fillMode = .backwards
            stripe.add(move, forKey: key)
        }
    }
}
