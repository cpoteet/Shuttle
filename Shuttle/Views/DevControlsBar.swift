import ShuttleCore
import SwiftUI

struct DevControlsBar: View {
    let controller: SessionController
    let permissionModes: [PermissionModeOption]

    private static let models = ["opus", "fable", "sonnet", "haiku"]
    private static let efforts = ["low", "medium", "high", "xhigh", "max"]

    private var model: SessionModel { controller.model }

    var body: some View {
        HStack {
            Picker("Mode", selection: modeSelection) {
                ForEach(permissionModes, id: \.id) { option in
                    Text(verbatim: option.name)
                        .help(option.summary)
                        .tag(String?.some(option.id))
                }
            }
            .help(currentModeSummary)
            .fixedSize()

            Picker("Model", selection: selection(of: model.model, in: Self.models) { value in
                Task { await controller.setModel(value) }
            }) {
                ForEach(Self.models, id: \.self) { Text(verbatim: $0).tag(String?.some($0)) }
            }
            .fixedSize()
            Text(verbatim: model.model ?? "—")
                .foregroundStyle(.secondary)
                .textSelection(.enabled)

            Picker("Effort", selection: selection(of: model.effort, in: Self.efforts) { value in
                Task { await controller.setEffort(value) }
            }) {
                ForEach(Self.efforts, id: \.self) { Text(verbatim: $0).tag(String?.some($0)) }
            }
            .fixedSize()

            Spacer()

            Button("Stop") { Task { await controller.interrupt() } }
                .disabled(!model.isTurnRunning)
        }
        .disabled(!model.isLive || model.hasEnded)
    }

    private var modeSelection: Binding<String?> {
        selection(of: model.permissionMode, in: permissionModes.map(\.id)) { value in
            Task { await controller.setPermissionMode(value) }
        }
    }

    private var currentModeSummary: String {
        permissionModes.first { $0.id == model.permissionMode }?.summary ?? ""
    }

    /// Reads the model's value (nil when the list lacks it) and sends a pick without setting model state.
    private func selection(of current: String?, in values: [String],
                           change: @escaping (String) -> Void) -> Binding<String?> {
        Binding(
            get: { current.flatMap { values.contains($0) ? $0 : nil } },
            set: { picked in
                guard let picked, picked != current else { return }
                change(picked)
            }
        )
    }
}
