import AppKit
import SwiftUI

/// Says "Copied" for two seconds, and keeps its width while it does.
struct CopyButton: View {
    let title: String
    let text: String

    @State private var copies = 0
    @State private var isCopied = false

    var body: some View {
        Button(action: copy) {
            ZStack {
                Text("Copied").opacity(isCopied ? 1 : 0)
                Text(verbatim: title).opacity(isCopied ? 0 : 1)
            }
        }
        .accessibilityLabel(isCopied ? "Copied" : title)
        .task(id: copies) {
            guard isCopied else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { isCopied = false }
        }
    }

    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        isCopied = true
        copies += 1
    }
}
