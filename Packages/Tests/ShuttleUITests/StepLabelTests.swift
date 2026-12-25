import Foundation
import Testing
@testable import ShuttleUI

@Suite struct StepLabelTests {
    private static func at(_ seconds: Double) -> Date { Date(timeIntervalSinceReferenceDate: seconds) }

    @Test func aStepStaysLongEnoughToRead() {
        var label = StepLabel("A", at: Self.at(0))
        #expect(label.shown == "A")
        #expect(label.offer("B", at: Self.at(0.2)) == Self.at(0.6))
        #expect(label.shown == "A")
        #expect(label.offer("C", at: Self.at(0.4)) == Self.at(0.6))
        #expect(label.shown == "A")
        #expect(label.offer("C", at: Self.at(0.6)) == nil)
        #expect(label.shown == "C")
        #expect(label.offer("D", at: Self.at(0.7)) == Self.at(1.2))
    }

    @Test func theStepOnScreenNeedsNoOtherLook() {
        var label = StepLabel("A", at: Self.at(0))
        _ = label.offer("B", at: Self.at(0.2))
        #expect(label.offer("A", at: Self.at(0.3)) == nil)
        #expect(label.shown == "A")
    }

    @Test func waitingShowsAtOnce() {
        var label = StepLabel("A", at: Self.at(0))
        #expect(label.offer("Waiting for you", at: Self.at(0.1)) == nil)
        #expect(label.shown == "Waiting for you")
        #expect(label.offer("A", at: Self.at(0.2)) == Self.at(0.7))
    }
}
