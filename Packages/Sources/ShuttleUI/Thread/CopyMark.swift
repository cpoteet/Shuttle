import SwiftUI

/// The "Copied" state of a copy button.
struct CopyMark: Equatable {
    private(set) var isShown = false
    fileprivate var copies = 0

    mutating func show() {
        isShown = true
        copies += 1
    }

    fileprivate mutating func hide() {
        isShown = false
    }
}

extension View {
    /// Counts from the last copy: another one starts the time over.
    func hidesCopyMark(_ mark: Binding<CopyMark>, after delay: Duration = .seconds(2)) -> some View {
        task(id: mark.wrappedValue.copies) {
            guard mark.wrappedValue.isShown else { return }
            let copy = mark.wrappedValue.copies
            try? await Task.sleep(for: delay)
            // A new copy cancels this only once the view has updated.
            if !Task.isCancelled, mark.wrappedValue.copies == copy { mark.wrappedValue.hide() }
        }
    }
}
