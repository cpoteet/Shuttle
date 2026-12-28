import AppKit
import ShuttleCore

// See docs/notes/implementation-notes.md#answers-from-a-notification
public enum ApprovalNotice {
    public static let allow = ApprovalDecision.allow
    public static let deny = ApprovalChoices.bareDeny

    private static let lineWidth = 270.0
    private static let lineCount = 3
    /// A line may end in one space, but not hide what follows behind many.
    private static let trailingSpace = 4.0
    /// How far the last two lines stay readable: the Options button covers one and fades the other.
    private static let clearWidth = 175.0
    private static let emptyLine = "\n "

    /// nil when the notification can't show all the card would.
    public static func body(for request: ApprovalRequest) -> String? {
        guard request.toolKind == .command, !request.isInput, request.link == nil,
              case .tool(let name, let command, let detail, _, _) = request.kind,
              command != name, !isBlank(command), !command.contains("\n") else { return nil }
        let reason = detail.flatMap { isBlank($0) ? nil : $0 }
        let rest = [reason, request.requester.map(ApprovalLook.askedBy)].compactMap { $0 }
        let text = ([command] + rest).joined(separator: "\n")
        guard text.unicodeScalars.allSatisfy(isVisible) else { return nil }
        let commandWidths = lineWidths(of: command)
        let widths = commandWidths + rest.flatMap(lineWidths)
        guard widths.count <= lineCount, widths.allSatisfy({ $0 <= lineWidth + trailingSpace }) else { return nil }
        let added = emptyLines(below: widths, keepingClear: widths.count)
            ?? emptyLines(below: widths, keepingClear: commandWidths.count)
        return added.map { text + String(repeating: emptyLine, count: $0) }
    }

    /// The empty lines that keep its first `count` lines clear of the button; nil when they don't fit.
    private static func emptyLines(below widths: [Double], keepingClear count: Int) -> Int? {
        (0...(lineCount - widths.count)).first { added in
            let firstCovered = max(0, widths.count + added - 2)
            return widths[..<count].dropFirst(firstCovered).allSatisfy { $0 <= clearWidth }
        }
    }

    private static func isBlank(_ text: String) -> Bool {
        text.allSatisfy(\.isWhitespace)
    }

    private static func isVisible(_ scalar: Unicode.Scalar) -> Bool {
        if scalar == "\n" || scalar == " " { return true }
        if scalar.properties.isDefaultIgnorableCodePoint { return false }
        return switch scalar.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator, .spaceSeparator, .privateUse, .surrogate,
             .unassigned: false
        default: true
        }
    }

    private static func lineWidths(of text: String) -> [Double] {
        text.split(separator: "\n", omittingEmptySubsequences: false).flatMap { paragraph -> [Double] in
            guard !paragraph.isEmpty else { return [0] }
            let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
            let line = NSAttributedString(string: String(paragraph), attributes: [.font: font])
            let typesetter = CTTypesetterCreateWithAttributedString(line)
            var widths: [Double] = []
            var start = 0
            while start < line.length, widths.count <= lineCount {
                let length = max(1, CTTypesetterSuggestLineBreak(typesetter, start, lineWidth))
                let drawn = CTTypesetterCreateLine(typesetter, CFRange(location: start, length: length))
                widths.append(CTLineGetTypographicBounds(drawn, nil, nil, nil))
                start += length
            }
            return widths
        }
    }
}
