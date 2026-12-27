import AppKit
import Testing
@testable import ShuttleUI

@MainActor
@Suite struct EndRideTests {
    private final class Owner {}

    private static func thread() -> (window: NSWindow, scrollView: NSScrollView) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        scrollView.documentView = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 1_000))
        window.contentView = scrollView
        window.orderFront(nil)
        return (window, scrollView)
    }

    /// The closures hold the thread's view, and with it the whole session.
    @Test func aRideThatEndsKeepsNothingAlive() async throws {
        let (window, scrollView) = Self.thread()
        defer { window.close() }
        let ride = EndRide()
        ride.scrollView = scrollView
        weak var held: Owner?
        var hasEnded = false
        do {
            let owner = Owner()
            held = owner
            ride.start(while: { _ = owner; return true }, onEnd: { _ in _ = owner; hasEnded = true })
        }
        for _ in 0..<200 where !hasEnded { try await Task.sleep(for: .milliseconds(10)) }
        #expect(hasEnded && !ride.isUnderWay)
        #expect(held == nil)
    }

    /// As a row grows below its label, which must stay in view.
    @Test(arguments: [(CGFloat(850), CGFloat(850), false), (2_000, 920, true)])
    func aRideStopsWhereItWouldHideTheLabel(limit: CGFloat, place: CGFloat, reaches: Bool) async throws {
        let (window, scrollView) = Self.thread()
        defer { window.close() }
        let ride = EndRide()
        ride.scrollView = scrollView
        let clip = scrollView.contentView
        clip.scroll(to: NSPoint(x: 0, y: 800))
        var reachedTheEnd: Bool?
        ride.start(.move, keepingInView: limit, while: { true }, onEnd: { reachedTheEnd = $0 })
        scrollView.documentView!.setFrameSize(NSSize(width: 300, height: 1_120))
        for _ in 0..<200 where reachedTheEnd == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(reachedTheEnd == reaches && abs(clip.bounds.minY - place) < 1, "\(clip.bounds.minY)")
    }

    /// With Reduce Motion the thread is where it belongs as soon as the row has grown.
    @Test func aRideThatDoesNotGlideIsThereAtOnce() async throws {
        let (window, scrollView) = Self.thread()
        defer { window.close() }
        let ride = EndRide()
        ride.scrollView = scrollView
        let clip = scrollView.contentView
        clip.scroll(to: NSPoint(x: 0, y: 800))
        var places: Set<CGFloat> = []
        let watch = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: clip,
                                                           queue: nil) { _ in
            MainActor.assumeIsolated { _ = places.insert(clip.bounds.minY) }
        }
        defer { NotificationCenter.default.removeObserver(watch) }
        var hasEnded = false
        ride.start(.quick, glides: false, while: { true }, onEnd: { _ in hasEnded = true })
        scrollView.documentView!.setFrameSize(NSSize(width: 300, height: 1_120))
        for _ in 0..<200 where !hasEnded { try await Task.sleep(for: .milliseconds(10)) }
        #expect(hasEnded && places.subtracting([800, 920]).isEmpty && clip.bounds.minY == 920, "\(places)")
    }

    @Test func aThreadThatGoesEndsItsRide() {
        let (window, scrollView) = Self.thread()
        defer { window.close() }
        let ride = EndRide()
        ride.scrollView = scrollView
        weak var held: Owner?
        do {
            let owner = Owner()
            held = owner
            ride.start(while: { _ = owner; return true }, onEnd: { _ in _ = owner })
        }
        #expect(ride.isUnderWay)
        ride.scrollView = nil
        #expect(!ride.isUnderWay)
        #expect(held == nil)
    }
}
