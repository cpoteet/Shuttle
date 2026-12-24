import AppKit
import SwiftUI

// See docs/notes/implementation-notes.md#animations-that-run-while-an-agent-works
struct LoopingLayers<Drawn: LoopingLayerView>: NSViewRepresentable {
    let make: () -> Drawn
    let isStill: Bool
    var tint: Color?

    func makeNSView(context: Context) -> Drawn {
        let view = make()
        view.tint = tint
        view.isStill = isStill
        return view
    }

    func updateNSView(_ view: Drawn, context: Context) {
        view.tint = tint
        view.isStill = isStill
    }
}

class LoopingLayerView: NSView {
    private static let loopKey = "loop"

    var isStill = false {
        didSet { if isStill != oldValue { restartLoops() } }
    }

    var tint: Color? {
        didSet { if tint != oldValue { needsDisplay = true } }
    }

    // MARK: - For subclasses

    var drawnLayers: [CAShapeLayer] { [] }
    /// WindowServer's work grows with it.
    var frameRate: Float { 15 }
    func color(using resolve: (Color) -> CGColor) {}
    func shape(in bounds: CGRect) {}
    func startLoops() {}

    final func loop(_ animation: CAAnimation, on layer: CALayer) {
        animation.repeatCount = .infinity
        animation.isRemovedOnCompletion = false
        animation.preferredFrameRateRange = CAFrameRateRange(minimum: 8, maximum: frameRate, preferred: frameRate)
        layer.add(animation, forKey: Self.loopKey)
    }

    // MARK: - View

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        for drawn in drawnLayers { layer?.addSublayer(drawn) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        withoutActions {
            effectiveAppearance.performAsCurrentDrawingAppearance { color { NSColor($0).cgColor } }
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        withoutActions {
            for drawn in drawnLayers { drawn.contentsScale = window?.backingScaleFactor ?? 2 }
        }
    }

    override func layout() {
        super.layout()
        guard drawnLayers.first?.bounds.size != bounds.size else { return }
        withoutActions {
            for drawn in drawnLayers {
                drawn.bounds = bounds
                drawn.position = CGPoint(x: bounds.midX, y: bounds.midY)
            }
            shape(in: bounds)
        }
    }

    /// Leaving a window drops its layers' animations.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { restartLoops() }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private func restartLoops() {
        for drawn in drawnLayers { drawn.removeAnimation(forKey: Self.loopKey) }
        withoutActions(startLoops)
    }

    private func withoutActions(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }
}
