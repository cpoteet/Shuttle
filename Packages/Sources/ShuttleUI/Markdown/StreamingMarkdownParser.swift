import Foundation

// See docs/notes/implementation-notes.md#streaming-markdown
@MainActor
final class StreamingMarkdownParser {
    private var text = ""
    private var groups: [RenderGroup] = []
    private var settledGroups: [RenderGroup] = []
    /// UTF-8 bytes of `text` that `settledGroups` covers.
    private var settledLength = 0
    /// Counts the texts started over, so a settled group is known by its place and this.
    private(set) var parse = 0

    var settledCount: Int { settledGroups.count }

    /// The same groups a parse of the whole text gives.
    func groups(for newText: String) -> [RenderGroup] {
        if newText == text { return groups }
        if !newText.utf8.starts(with: text.utf8) { reset() }
        text = newText
        let rest = String(newText[newText.utf8.index(newText.startIndex, offsetBy: settledLength)...])
        var settled = SettledBlocks()
        let blocks = MarkdownContentView.parseBlocks(from: rest, settled: &settled)
        let newlySettled = MarkdownContentView.buildRenderGroups(from: Array(blocks[..<settled.blocks]))
        settledGroups += newlySettled
        settledLength += Self.length(ofLines: settled.lines, in: rest)
        groups = settledGroups + MarkdownContentView.buildRenderGroups(from: Array(blocks[settled.blocks...]))
        return groups
    }

    /// Lets go of a text that no longer streams.
    func reset() {
        guard !text.isEmpty else { return }
        text = ""
        groups = []
        settledGroups = []
        settledLength = 0
        parse += 1
    }

    private static func length(ofLines count: Int, in text: String) -> Int {
        guard count > 0 else { return 0 }
        var seen = 0
        for index in text.indices where text[index].isNewline {
            seen += 1
            if seen == count { return text.utf8.distance(from: text.startIndex, to: text.index(after: index)) }
        }
        return 0
    }
}
