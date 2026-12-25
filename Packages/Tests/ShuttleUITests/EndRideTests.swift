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
            ride.start(while: { _ = owner; return true }, onEnd: { _ = owner; hasEnded = true })
        }
        for _ in 0..<200 where !hasEnded { try await Task.sleep(for: .milliseconds(10)) }
        #expect(hasEnded && !ride.isUnderWay)
        #expect(held == nil)
    }

    /// As a row grows above the one under the pointer.
    @Test func aRideCanHoldThePlaceInAThreadThatGrows() async throws {
        let (window, scrollView) = Self.thread()
        defer { window.close() }
        let ride = EndRide()
        ride.scrollView = scrollView
        let clip = scrollView.contentView
        clip.scroll(to: NSPoint(x: 0, y: 300))
        var hasEnded = false
        ride.start(.move, holdsPlace: true, while: { true }, onEnd: { hasEnded = true })
        scrollView.documentView!.setFrameSize(NSSize(width: 300, height: 1_120))
        for _ in 0..<200 where !hasEnded { try await Task.sleep(for: .milliseconds(10)) }
        #expect(hasEnded && abs(clip.bounds.minY - 420) < 1, "\(clip.bounds.minY)")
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
            ride.start(while: { _ = owner; return true }, onEnd: { _ = owner })
        }
        #expect(ride.isUnderWay)
        ride.scrollView = nil
        #expect(!ride.isUnderWay)
        #expect(held == nil)
    }
}
