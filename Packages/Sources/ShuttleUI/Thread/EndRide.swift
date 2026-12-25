import AppKit
import SwiftUI

// See docs/notes/implementation-notes.md#following-the-thread
/// Moves the thread along with a card, an opening pill or a sent message, and stops once the reader scrolls.
final class EndRide: NSObject {
    weak var scrollView: NSScrollView? {
        didSet { if scrollView == nil { stop() } }
    }
    private(set) var isUnderWay = false

    private var link: CADisplayLink?
    private var startedAt: CFTimeInterval = 0
    private var from: CGFloat = 0
    private var time = Motion.move.rawValue
    private var glides = true
    /// The document's height at the start, to keep what is below the growth in its place; nil to go to the end.
    private var heldHeight: CGFloat?
    private var goesOn: () -> Bool = { false }
    private var onEnd: () -> Void = {}

    /// `onEnd` runs unless `goesOn` stopped it. Without `glides` the thread is in its place at every step.
    func start(_ motion: Motion = .move, holdsPlace: Bool = false, glides: Bool = true,
               while goesOn: @escaping () -> Bool, onEnd: @escaping () -> Void) {
        guard let scrollView else { return onEnd() }
        self.goesOn = goesOn
        self.onEnd = onEnd
        time = motion.rawValue
        self.glides = glides
        heldHeight = holdsPlace ? scrollView.documentView?.frame.height : nil
        from = scrollView.contentView.bounds.minY
        startedAt = CACurrentMediaTime()
        isUnderWay = true
        guard link == nil else { return }
        link = scrollView.displayLink(target: self, selector: #selector(step))
        // At 120 a second, the steps through a long thread follow each other without a pause.
        link?.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        link?.add(to: .main, forMode: .common)
    }

    @objc private func step() {
        let share = min((CACurrentMediaTime() - startedAt) / time, 1)
        guard goesOn(), let scrollView, let document = scrollView.documentView else { return stop() }
        let clip = scrollView.contentView
        let bottom = document.frame.height + scrollView.contentInsets.bottom - clip.bounds.height
        let end = heldHeight.map { min(from + document.frame.height - $0, max(bottom, 0)) } ?? max(bottom, from)
        let scale = scrollView.window?.backingScaleFactor ?? 2
        let y = scale.wholePixels(from + (end - from) * (glides ? Motion.path.value(at: share) : 1))
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: y))
        scrollView.reflectScrolledClipView(clip)
        guard share == 1 else { return }
        let onEnd = onEnd
        stop()
        onEnd()
    }

    func stop() {
        link?.invalidate()
        link = nil
        isUnderWay = false
        // They hold the thread, which holds this.
        goesOn = { false }
        onEnd = {}
    }
}
