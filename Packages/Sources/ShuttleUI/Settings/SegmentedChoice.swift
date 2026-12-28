import SwiftUI

/// A segmented picker in Shuttle's colors; to VoiceOver it is the system's.
struct SegmentedChoice<Value: Hashable>: View {
    let title: String
    let choices: [(value: Value, title: String)]
    @Binding var selection: Value

    var body: some View {
        HStack(spacing: 0) {
            ForEach(choices, id: \.value) { choice in
                let isChosen = choice.value == selection
                Text(verbatim: choice.title)
                    .fontWeight(isChosen ? .medium : .regular)
                    .lineLimit(1)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 4)
                    .background { if isChosen { Capsule().fill(ActivityPalette.segment) } }
                    .contentShape(Capsule())
                    .onTapGesture { selection = choice.value }
            }
        }
        .padding(2)
        .background(ActivityPalette.track, in: Capsule())
        .contentShape(.focusEffect, Capsule())
        .focusable(interactions: .activate)
        .onMoveCommand { direction in
            switch direction {
            case .left: move(by: -1)
            case .right: move(by: 1)
            default: break
            }
        }
        .accessibilityRepresentation {
            Picker(title, selection: $selection) {
                ForEach(choices, id: \.value) { Text(verbatim: $0.title).tag($0.value) }
            }
            .pickerStyle(.segmented)
        }
    }

    private func move(by step: Int) {
        guard let index = choices.firstIndex(where: { $0.value == selection }),
              choices.indices.contains(index + step) else { return }
        selection = choices[index + step].value
    }
}
