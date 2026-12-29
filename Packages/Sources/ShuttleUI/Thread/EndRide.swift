import AppKit
import SwiftUI

// See docs/notes/implementation-notes.md#following-the-thread
/// Moves the thread along with a card, an opening pill or a sent message, and stops once the reader scrolls.
final class EndRide: NSObject {
    weak var scrollView: NSScrollView? {
        didSet { if scrollView == nil { stop() } }
    }
    private(set) var isUnderWay = false
    private static let pixel: CGFloat = 0.5

    private var link: CADisplayLink?
    private var startedAt: CFTimeInterval = 0
    private var from: CGFloat = 0
    private var time = Motion.move.rawValue
    private var glides = true
    /// A place in the document that the ride never moves out of view.
    private var kept: CGFloat?
    private var goesOn: () -> Bool = { false }
    private var onEnd: (_ isAtTheEnd: Bool) -> Void = { _ in }

    /// `onEnd` runs unless `goesOn` stopped it. Without `glides` the thread is in its place at every step.
    func start(_ motion: Motion = .move, keepingInView kept: CGFloat? = nil, glides: Bool = true,
               while goesOn: @escaping () -> Bool, onEnd: @escaping (_ isAtTheEnd: Bool) -> Void) {
        guard let scrollView else { return onEnd(true) }
        self.goesOn = goesOn
        self.onEnd = onEnd
        time = motion.rawValue
        self.glides = glides
        self.kept = kept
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
        let furthest = kept.map { $0 - scrollView.contentInsets.top } ?? .infinity
        let end = max(min(bottom, furthest), from)
        let scale = scrollView.window?.backingScaleFactor ?? 2
        let y = scale.wholePixels(from + (end - from) * (glides ? Motion.path.value(at: share) : 1))
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: y))
        scrollView.reflectScrolledClipView(clip)
        guard share == 1 else { return }
        let onEnd = onEnd
        stop()
        onEnd(bottom <= end)
    }

    /// By `metrics`, since AppKit gets new sizes only after SwiftUI has reported them. False when it was there.
    func goToEnd(by metrics: ScrollMetrics) -> Bool {
        guard let scrollView, metrics.distanceFromBottom >= Self.pixel else { return false }
        let clip = scrollView.contentView
        let y = metrics.offset - scrollView.contentInsets.top + metrics.distanceFromBottom
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: y))
        scrollView.reflectScrolledClipView(clip)
        return true
    }

    var isAtTheEnd: Bool {
        guard let scrollView, let document = scrollView.documentView else { return true }
        return document.frame.height + scrollView.contentInsets.bottom - scrollView.contentView.bounds.maxY
            < Self.pixel
    }

    func stop() {
        link?.invalidate()
        link = nil
        isUnderWay = false
        // They hold the thread, which holds this.
        goesOn = { false }
        onEnd = { _ in }
    }
}
