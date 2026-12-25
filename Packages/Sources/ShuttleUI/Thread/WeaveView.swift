import AppKit
import SwiftUI

/// Threads that weave while an agent works and lie flat while it waits for the user.
struct WeaveView: View {
    nonisolated enum Size { case pill, icon }

    private let size: Size
    private let isResting: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(_ size: Size, isResting: Bool = false) {
        self.size = size
        self.isResting = isResting
    }

    var body: some View {
        LoopingLayers(make: { WeaveLayerView(size) }, isStill: reduceMotion) { $0.isResting = isResting }
            .frame(width: size.frame.width, height: size.frame.height)
            .accessibilityHidden(true)
    }
}

private extension WeaveView.Size {
    var frame: CGSize {
        switch self {
        case .pill: CGSize(width: 38, height: 18)
        case .icon: CGSize(width: SidebarMetrics.icon, height: SidebarMetrics.icon)
        }
    }

    /// Indexes of `ActivityPalette.thread`.
    var threads: [Int] {
        switch self {
        case .pill: Array(0..<5)
        case .icon: [1, 3]
        }
    }

    var lineWidth: CGFloat { self == .pill ? 1.9 : 2.2 }
    /// A whole wave in the icon, or its threads would look like one arch where they meet.
    var period: CGFloat { self == .pill ? 24 : frame.width }
    var amplitude: CGFloat { self == .pill ? 5.5 : 4 }
    var restGap: CGFloat { self == .pill ? 3 : 4 }
}

// See docs/notes/implementation-notes.md#animations-that-run-while-an-agent-works
final class WeaveLayerView: LoopingLayerView {
    private static let loopTimes = [2.6, 3.2]
    private static let settleTime = 0.5
    private static let slide = "transform.translation.x"

    private let size: WeaveView.Size
    private let threads: [CAShapeLayer]
    private let ends = CAGradientLayer()

    var isResting = false {
        didSet { if isResting != oldValue { settle() } }
    }

    init(_ size: WeaveView.Size) {
        self.size = size
        threads = size.threads.map { _ in CAShapeLayer() }
        super.init(frame: .zero)
        clipsToBounds = true
        guard size == .pill else { return }
        ends.colors = [CGColor.clear, CGColor.black, CGColor.black, CGColor.clear]
        ends.locations = [0, 0.22, 0.78, 1]
        ends.startPoint = CGPoint(x: 0, y: 0.5)
        ends.endPoint = CGPoint(x: 1, y: 0.5)
        layer?.mask = ends
    }

    override var drawnLayers: [CAShapeLayer] { threads }

    override func color(using resolve: (Color) -> CGColor) {
        for (thread, index) in zip(threads, size.threads) {
            thread.strokeColor = resolve(ActivityPalette.thread(index))
            thread.fillColor = nil
        }
    }

    override func shape(in bounds: CGRect) {
        ends.frame = bounds
        for (index, thread) in threads.enumerated() {
            thread.lineWidth = size.lineWidth
            thread.lineCap = .round
            thread.lineJoin = .round
            thread.path = line(index, in: bounds)
        }
    }

    override func startLoops() {
        guard !isStill, !isResting else { return }
        for (index, thread) in threads.enumerated() {
            let time = Self.loopTimes[index % 2]
            let weave = CABasicAnimation(keyPath: Self.slide)
            weave.fromValue = CGFloat.zero
            weave.toValue = index % 2 == 0 ? -size.period : size.period
            weave.duration = time
            // In step with every other weave, so one that takes another's place goes on from it.
            weave.beginTime = thread.convertTime((CACurrentMediaTime() / time).rounded(.down) * time, from: nil)
            loop(weave, on: thread)
        }
    }

    /// A period longer than the view at both ends, so it can slide by one.
    private func line(_ index: Int, in bounds: CGRect) -> CGPath {
        let share = CGFloat(index) / CGFloat(threads.count)
        let down: CGFloat = layer?.contentsAreFlipped() == true ? 1 : -1
        let height = isResting
            ? bounds.midY + down * (CGFloat(index) - CGFloat(threads.count - 1) / 2) * size.restGap : bounds.midY
        let amplitude = isResting ? 0 : size.amplitude
        let path = CGMutablePath()
        for x in stride(from: -size.period, through: bounds.width + size.period, by: 2) {
            let point = CGPoint(x: x, y: height + amplitude * sin((x / size.period + share) * 2 * .pi))
            if path.isEmpty { path.move(to: point) } else { path.addLine(to: point) }
        }
        return path
    }

    private func settle() {
        guard window != nil, !bounds.isEmpty else { return }
        withoutActions {
            for (index, thread) in threads.enumerated() {
                let seen = thread.presentation()
                let slid = isResting ? seen?.value(forKeyPath: Self.slide) as? CGFloat ?? 0 : 0
                thread.setValue(slid, forKeyPath: Self.slide)
                let old = seen?.path ?? thread.path
                thread.path = line(index, in: bounds)
                guard !isStill else { continue }
                let bend = CABasicAnimation(keyPath: "path")
                bend.fromValue = old
                bend.duration = Self.settleTime
                bend.timingFunction = .shuttle
                thread.add(bend, forKey: "settle")
            }
        }
        restartLoops()
    }
}
