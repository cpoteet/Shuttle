import SwiftUI

// See docs/notes/implementation-notes.md#new-session-start
/// Where the message box and the greeting are in a session without messages.
struct StartPlacement: Equatable {
    enum Art { case none, mark, ribbon }

    static let atTheBottom = StartPlacement(composerLift: 0, greetingHeight: 0, art: .none)
    /// The composer with an empty box, and what of it is below the box's middle.
    static let composerHeight: CGFloat = 130
    private static let belowTheBoxesMiddle: CGFloat = 92
    /// How far a draft grows upward before it grows downward instead.
    private static let growth: CGFloat = 24

    /// How far above its place at the bottom the composer is.
    let composerLift: CGFloat
    /// From the top, the room for the greeting and what is over it. It stays the same while a draft grows.
    let greetingHeight: CGFloat
    let art: Art

    /// `size`: the thread's and the composer's together, without a panel beside them.
    init(size: CGSize, composerHeight: CGFloat, panel: PanelPlacement, isStart: Bool) {
        let middle = size.height / 2 - Self.belowTheBoxesMiddle
        let greeting = size.height - middle - Self.composerHeight - Self.growth
        let lift = min(middle, size.height - composerHeight - greeting)
        guard isStart, panel != .overThread, lift > 0 else {
            self = .atTheBottom
            return
        }
        self.init(composerLift: lift, greetingHeight: greeting, art: Self.art(size))
    }

    private init(composerLift: CGFloat, greetingHeight: CGFloat, art: Art) {
        self.composerLift = composerLift
        self.greetingHeight = greetingHeight
        self.art = art
    }

    private static func art(_ size: CGSize) -> Art {
        if size.width >= 640, size.height >= 560 { return .ribbon }
        return size.width >= 360 && size.height >= 440 ? .mark : .none
    }
}

extension EnvironmentValues {
    @Entry var startPlacement = StartPlacement.atTheBottom
}

/// The ribbon draws itself once after Shuttle opens; later new sessions show the small S, which plays it on a click.
@MainActor @Observable public final class RibbonOnce {
    private var hasShown = false

    public init() {}

    func art(for art: StartPlacement.Art) -> StartPlacement.Art { art == .ribbon && hasShown ? .mark : art }
    func shown() { hasShown = true }
    /// For the way from the checklist into the message box.
    public func playAgain() { hasShown = false }
}
