import AppKit
import SwiftUI

struct ActivitySpinner: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        LoopingLayers(make: SpinnerLayerView.init, isStill: reduceMotion)
            .frame(width: 12, height: 12)
            .accessibilityHidden(true)
    }
}

final class SpinnerLayerView: LoopingLayerView {
    private static let lineWidth: CGFloat = 1.6

    private let track = CAShapeLayer()
    private let arc = CAShapeLayer()

    override var drawnLayers: [CAShapeLayer] { [track, arc] }
    override var frameRate: Float { 20 }

    override func color(using resolve: (Color) -> CGColor) {
        track.strokeColor = resolve(ActivityPalette.spinnerTrack)
        arc.strokeColor = resolve(ShuttleTheme.accent)
        track.fillColor = nil
        arc.fillColor = nil
    }

    override func shape(in bounds: CGRect) {
        let radius = bounds.width / 2 - Self.lineWidth / 2
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        track.path = CGPath(ellipseIn: bounds.insetBy(dx: Self.lineWidth / 2, dy: Self.lineWidth / 2), transform: nil)
        let quarter = CGMutablePath()
        quarter.addRelativeArc(center: center, radius: radius, startAngle: 0, delta: .pi / 2)
        arc.path = quarter
        arc.lineCap = .round
        for drawn in drawnLayers { drawn.lineWidth = Self.lineWidth }
    }

    override func startLoops() {
        let clockwise: CGFloat = layer?.contentsAreFlipped() == true ? 1 : -1
        arc.transform = CATransform3DMakeRotation(clockwise * -.pi / 4, 0, 0, 1)
        guard !isStill else { return }
        let turn = CABasicAnimation(keyPath: "transform.rotation.z")
        turn.fromValue = 0
        turn.toValue = clockwise * 2 * .pi
        turn.duration = 1
        // Every spinner on screen turns in step.
        turn.beginTime = arc.convertTime(CACurrentMediaTime().rounded(.down), from: nil)
        loop(turn, on: arc)
    }
}
