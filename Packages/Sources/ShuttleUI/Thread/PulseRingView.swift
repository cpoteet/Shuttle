// Copied from Clarc (https://github.com/ttnear/Clarc), Packages/Sources/ClarcChatKit/TypingDotsView.swift, Apache License 2.0. Changed: Shuttle theme, drawn with layers that Core Animation runs.

import AppKit
import SwiftUI

struct PulseRingView: View {
    private static let size: CGFloat = 14
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        LoopingLayers(make: PulseRingLayerView.init, isStill: reduceMotion)
            .frame(width: Self.size, height: Self.size)
            .accessibilityHidden(true)
    }
}

final class PulseRingLayerView: LoopingLayerView {
    private static let ringCount = 3
    private static let dotSize: CGFloat = 5
    private static let lineWidth: CGFloat = 1.25
    private static let duration = 3.0

    private let dot = CAShapeLayer()
    private let rings = (0..<ringCount).map { _ in CAShapeLayer() }

    override var drawnLayers: [CAShapeLayer] { rings + [dot] }

    override func color(using resolve: (Color) -> CGColor) {
        let accent = resolve(ShuttleTheme.accent)
        dot.fillColor = accent
        for ring in rings {
            ring.fillColor = nil
            ring.strokeColor = accent
        }
    }

    override func shape(in bounds: CGRect) {
        let inset = (bounds.width - Self.dotSize) / 2
        dot.path = CGPath(ellipseIn: bounds.insetBy(dx: inset, dy: inset), transform: nil)
        for ring in rings {
            ring.lineWidth = Self.lineWidth
            ring.path = CGPath(ellipseIn: bounds.insetBy(dx: Self.lineWidth / 2, dy: Self.lineWidth / 2), transform: nil)
        }
    }

    override func startLoops() {
        for (index, ring) in rings.enumerated() {
            ring.isHidden = isStill
            guard !isStill else { continue }
            let scale = CABasicAnimation(keyPath: "transform.scale")
            scale.fromValue = 0.4
            scale.toValue = 1
            let opacity = CABasicAnimation(keyPath: "opacity")
            opacity.fromValue = 0.5
            opacity.toValue = 0
            let pulse = CAAnimationGroup()
            pulse.animations = [scale, opacity]
            pulse.duration = Self.duration
            pulse.timingFunction = CAMediaTimingFunction(name: .easeOut)
            pulse.beginTime = ring.convertTime(CACurrentMediaTime(), from: nil) + Double(index)
            pulse.fillMode = .backwards
            loop(pulse, on: ring)
        }
    }
}
