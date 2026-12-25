import SwiftUI

extension View {
    /// Fades in when it first shows, if `isOn`.
    public func fadesIn(_ isOn: Bool) -> some View { modifier(FadesIn(isOn: isOn)) }
}

private struct FadesIn: ViewModifier {
    let isOn: Bool
    @State private var hasShown = false

    func body(content: Content) -> some View {
        content
            .animation(Motion.swap.fade()) { $0.opacity(isOn && !hasShown ? 0 : 1) }
            .onAppear { hasShown = true }
    }
}
