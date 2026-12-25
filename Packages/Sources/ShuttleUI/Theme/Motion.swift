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

    var curve: Animation { .timingCurve(0.2, 0.8, 0.2, 1, duration: rawValue) }

    /// Stays with Reduce Motion.
    func fade() -> Animation { curve }

    func move(reduceMotion: Bool) -> Animation? { reduceMotion ? nil : curve }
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
