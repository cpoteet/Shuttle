import ShuttleCore
import SwiftUI

struct SearchResultRow: View {
    let result: SearchResult
    let isChosen: Bool
    let onOpen: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(Self.marked(result.session.title, result.titleMarks))
                        .fontWeight(.medium)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    TimelineView(.everyMinute) { context in
                        Text(verbatim: RelativeTime.string(for: result.session.updatedAt, now: context.date,
                                                           calendar: .current))
                    }
                    .font(.system(size: TypeSize.small))
                    .foregroundStyle(ActivityPalette.secondary)
                }
                Text(verbatim: "\(result.folder) · \(result.agent)")
                    .font(.system(size: TypeSize.small))
                    .foregroundStyle(ActivityPalette.secondary)
                    .lineLimit(1)
                if let hit = result.hit {
                    let speaker = Text(verbatim: Self.speaker(of: hit, agent: result.agent) + ": ")
                        .foregroundStyle(ActivityPalette.secondary)
                    Text("\(speaker)\(Text(Self.marked(hit.snippet, hit.marks)))")
                        .lineLimit(2)
                        .padding(.top, 1)
                }
            }
            .font(.system(size: TypeSize.body))
            .foregroundStyle(ActivityPalette.text)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .hoverFill(fill, in: ComposerLook.rowShape, isHovered: isHovered)
            .contentShape(ComposerLook.rowShape)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isChosen ? [.isButton, .isSelected] : .isButton)
    }

    private var fill: Color {
        if isChosen { return ActivityPalette.returnChoice }
        return isHovered ? ComposerLook.hoverFill : .clear
    }

    static func speaker(of hit: SearchHit, agent: String) -> String {
        switch hit.speaker {
        case .user: "You"
        case .agent: agent
        case .session(let name): name
        }
    }

    static func marked(_ text: String, _ marks: [Range<Int>]) -> AttributedString {
        var marked = AttributedString(text)
        let characters = marked.characters
        for mark in marks {
            guard let start = characters.index(characters.startIndex, offsetBy: mark.lowerBound,
                                               limitedBy: characters.endIndex),
                  let end = characters.index(start, offsetBy: mark.count, limitedBy: characters.endIndex) else { continue }
            marked[start..<end].backgroundColor = ActivityPalette.selected
        }
        return marked
    }
}
