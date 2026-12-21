import SwiftUI

struct AgentDefaultsForm: View {
    let items: AgentDefaultsItems
    let set: (AgentDefaults) -> Void

    var body: some View {
        Picker("Model", selection: model) {
            rows(items.models)
            if !items.moreModels.isEmpty {
                Divider()
                rows(items.moreModels)
            }
        }
        Picker("Effort", selection: binding(\.effort)) { rows(items.efforts) }
        if items.showsFast {
            Picker("Fast mode", selection: binding(\.fastMode)) { rows(AgentDefaultsItems.fastChoices) }
        }
        Picker(selection: binding(\.permissionMode)) {
            rows(items.permissionModes)
        } label: {
            Text("Permission mode")
            if let summary = items.modeSummary, !summary.isEmpty {
                Text(verbatim: summary)
            }
        }
    }

    private func rows<Value>(_ choices: [AgentDefaultsItems.Option<Value>]) -> some View {
        ForEach(choices) { choice in
            Text(verbatim: choice.title).tag(choice.value)
        }
    }

    private var model: Binding<String?> {
        Binding(get: { items.selectedModel }, set: { set(items.choosing(model: $0)) })
    }

    private func binding<Value>(_ field: WritableKeyPath<AgentDefaults, Value>) -> Binding<Value> {
        Binding(get: { items.defaults[keyPath: field] }, set: { value in
            var changed = items.defaults
            changed[keyPath: field] = value
            set(changed)
        })
    }
}
