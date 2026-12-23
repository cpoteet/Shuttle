import Foundation
import ShuttleCore

/// What an editing tool's input would change.
// See docs/notes/implementation-notes.md#edit-cards
enum ClaudeProposedChange {
    static func changes(tool: String, input: JSONValue, path: String?) -> [ProposedChange] {
        guard let path, !path.isEmpty else { return [] }
        switch tool {
        case "Edit", "MultiEdit":
            let edits = input["edits"]?.arrayValue ?? [input]
            let places = edits.compactMap(place)
            guard !places.isEmpty else { return [] }
            let changesEveryMatch = edits.contains { $0["replace_all"]?.boolValue == true }
            return [ProposedChange(path: path, effect: .edit, note: changesEveryMatch ? "Changes every match" : nil,
                                   places: places)]
        case "Write":
            guard let content = input["content"]?.stringValue else { return [] }
            var lines = split(content)
            if lines.last?.isEmpty == true { lines.removeLast() }
            return [ProposedChange(path: path, effect: FileLookup.at(path) == .absent ? .create : .overwrite,
                                   places: added(lines))]
        case "NotebookEdit":
            let mode = input["edit_mode"]?.stringValue ?? "replace"
            let note = switch mode {
            case "insert": "Adds a cell"
            case "delete": "Deletes a cell"
            default: "Replaces a cell"
            }
            let lines = mode == "delete" ? [] : split(input["new_source"]?.stringValue ?? "")
            return [ProposedChange(path: path, effect: .edit, note: note, places: added(lines))]
        default:
            return []
        }
    }

    private static func place(_ edit: JSONValue) -> [DiffLine]? {
        guard let old = edit["old_string"]?.stringValue, let new = edit["new_string"]?.stringValue else { return nil }
        return merged(old.isEmpty ? [] : split(old), new.isEmpty ? [] : split(new))
    }

    /// The new lines, with the removed ones where they were.
    private static func merged(_ old: [String], _ new: [String]) -> [DiffLine] {
        guard old.count + new.count <= comparedLines else {
            return old.map { DiffLine(kind: .removed, text: $0) } + new.map { DiffLine(kind: .added, text: $0) }
        }
        let difference = new.difference(from: old)
        let removed = Set(difference.removals.map(\.offset))
        let inserted = Set(difference.insertions.map(\.offset))
        var lines: [DiffLine] = []
        var (oldIndex, newIndex) = (0, 0)
        while oldIndex < old.count || newIndex < new.count {
            if removed.contains(oldIndex) {
                lines.append(DiffLine(kind: .removed, text: old[oldIndex]))
                oldIndex += 1
            } else if inserted.contains(newIndex) {
                lines.append(DiffLine(kind: .added, text: new[newIndex]))
                newIndex += 1
            } else {
                lines.append(DiffLine(kind: .context, text: new[newIndex]))
                oldIndex += 1
                newIndex += 1
            }
        }
        return lines
    }

    /// Comparing two long texts that share little takes too long.
    private static let comparedLines = 2_000

    private static func added(_ lines: [String]) -> [[DiffLine]] {
        lines.isEmpty ? [] : [lines.map { DiffLine(kind: .added, text: $0) }]
    }

    private static func split(_ text: String) -> [String] {
        text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
    }
}

private extension CollectionDifference.Change {
    var offset: Int {
        switch self {
        case .insert(let offset, _, _), .remove(let offset, _, _): offset
        }
    }
}
