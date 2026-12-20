// Copied from Clarc (https://github.com/ttnear/Clarc), Packages/Sources/ClarcChatKit/TypingDotsView.swift, Apache License 2.0. Changed: Shuttle theme, restarts through task instead of a dispatch.

import SwiftUI

struct PulseRingView: View {
    private let size: CGFloat = 14
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var animated = false

    var body: some View {
        ZStack {
            Circle()
                .fill(ShuttleTheme.accent)
                .frame(width: 5, height: 5)
            if !reduceMotion {
                ForEach(0..<3, id: \.self) { index in
                    Circle()
                        .strokeBorder(ShuttleTheme.accent, lineWidth: 1.25)
                        .frame(width: size, height: size)
                        .scaleEffect(animated ? 1.0 : 0.4)
                        .opacity(animated ? 0 : 0.5)
                        .animation(
                            .easeOut(duration: 3.0).repeatForever(autoreverses: false).delay(Double(index)),
                            value: animated
                        )
                }
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
        .task {
            animated = false
            await Task.yield()
            animated = true
        }
    }
}
