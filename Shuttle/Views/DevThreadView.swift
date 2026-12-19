import ShuttleCore
import SwiftUI

/// Plain thread rows and a message box.
struct DevThreadView: View {
    let controller: SessionController

    @State private var draft = ""

    private var model: SessionModel { controller.model }
    private static let bottomID = "bottom"

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(model.items) { item in
                            row(item)
                        }
                        if model.isTurnRunning {
                            Text("Working…").foregroundStyle(.secondary)
                        }
                        if let error = model.lastError {
                            Text(verbatim: error)
                                .foregroundStyle(.red)
                                .textSelection(.enabled)
                        }
                        Color.clear.frame(height: 1).id(Self.bottomID)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                }
                .onChange(of: model.items) { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
                .onChange(of: model.isTurnRunning) { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
                .onChange(of: model.lastError) { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
            }
            Divider()
            HStack {
                TextField("Message", text: $draft)
                    .onSubmit(send)
                Button("Send", action: send)
                    .disabled(!canSubmit)
            }
            .padding()
        }
    }

    @ViewBuilder
    private func row(_ item: ThreadItem) -> some View {
        switch item {
        case .user(_, let text):
            VStack(alignment: .leading, spacing: 2) {
                Text("You").font(.caption).foregroundStyle(.secondary)
                Text(verbatim: text).textSelection(.enabled)
            }
        case .assistant(_, let text):
            VStack(alignment: .leading, spacing: 2) {
                Text("Agent").font(.caption).foregroundStyle(.secondary)
                Text(verbatim: text).textSelection(.enabled)
            }
        case .tool(_, let name, let summary, let isError):
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                if isError == true {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
                }
                Text(verbatim: "\(name): \(summary)")
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
            }
        }
    }

    private var trimmedDraft: String {
        draft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canSubmit: Bool {
        controller.canSend && !trimmedDraft.isEmpty
    }

    private func send() {
        guard canSubmit else { return }
        let text = trimmedDraft
        draft = ""
        Task { await controller.send(text) }
    }
}
