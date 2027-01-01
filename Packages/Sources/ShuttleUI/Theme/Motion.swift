import QuartzCore
import SwiftUI

// See docs/notes/implementation-notes.md#motion
nonisolated enum Motion: Double {
    /// Hover, press, small fades.
    case quick = 0.15
    /// One thing replacing another.
    case swap = 0.2
    /// Panels, cards, rows.
    case move = 0.32
    /// A sent message.
    case send = 0.42

    var curve: Animation { Self.curve(over: rawValue) }

    /// For a scene with times of its own.
    static func curve(over seconds: Double) -> Animation { .timingCurve(0.2, 0.8, 0.2, 1, duration: seconds) }

    /// The same curve for what is moved by hand.
    static let path = UnitCurve.bezier(startControlPoint: UnitPoint(x: 0.2, y: 0.8),
                                       endControlPoint: UnitPoint(x: 0.2, y: 1))

    /// Stays with Reduce Motion.
    func fade() -> Animation { curve }

    func move(reduceMotion: Bool) -> Animation? { reduceMotion ? nil : curve }
}

/// Words that come in one after another. Few enough groups that all are in before the next step may show.
nonisolated enum WordMotion {
    static let gap = 0.055
    static let mostGroups = 7

    static func split(_ text: String) -> [String] {
        let words = text.split(separator: " ", maxSplits: mostGroups - 1, omittingEmptySubsequences: false)
        return words.enumerated().map { $0.offset < words.count - 1 ? $0.element + " " : String($0.element) }
    }

    static func time(words: Int) -> Double { Double(words - 1) * gap + Motion.swap.rawValue }

    static func pace(_ time: Double) -> Animation { .linear(duration: time) }

    /// From 0 to 1, for a word that `after` others still follow.
    static func progress(after: Int, timeLeft: Double) -> Double {
        let left = min(max((timeLeft - Double(after) * gap) / Motion.swap.rawValue, 0), 1)
        return 1 - left * left
    }
}

extension View {
    /// Fades as the pointer comes and goes; any other change of `color` shows at once.
    func hoverFill(_ color: Color, in shape: some Shape, isHovered: Bool) -> some View {
        background { shape.fill(color).animation(Motion.quick.fade(), value: isHovered) }
    }
}

extension CAMediaTimingFunction {
    static var shuttle: CAMediaTimingFunction { CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.2, 1) }
}
