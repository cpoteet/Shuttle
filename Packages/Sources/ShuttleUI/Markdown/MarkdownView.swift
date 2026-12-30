// Copied from Clarc (https://github.com/ttnear/Clarc), Packages/Sources/ClarcChatKit/MarkdownView.swift, Apache License 2.0. Changed: Shuttle theme, public MarkdownView wrapper, no theme-change cache reset, no font scaling, links only to the web, mail and files, pictures and players for files, code blocks know their end.

import ShuttleCore
import SwiftUI

// MARK: - Markdown View

public struct MarkdownView: View {
    private let text: String
    private let isStreaming: Bool
    // See docs/notes/implementation-notes.md#streaming-markdown
    @State private var parser = StreamingMarkdownParser()

    public init(_ text: String, isStreaming: Bool = false) {
        self.text = text
        self.isStreaming = isStreaming
    }

    /// One view for both, so the end of a reply lays out nothing again.
    public var body: some View {
        if isStreaming {
            let groups = parser.groups(for: text)
            return MarkdownGroupsView(groups: groups, settledCount: parser.settledCount, parse: parser.parse)
        }
        parser.reset()
        return MarkdownGroupsView(groups: MarkdownContentView(text: text).groups)
    }
}

// MARK: - Render Group Cache

private final class RenderGroupCache {
    static let shared = RenderGroupCache()
    private let cache = NSCache<NSString, CacheEntry>()

    private final class CacheEntry {
        let groups: [RenderGroup]
        init(_ groups: [RenderGroup]) { self.groups = groups }
    }

    init() {
        cache.countLimit = 200
    }

    func get(_ key: String) -> [RenderGroup]? {
        cache.object(forKey: key as NSString)?.groups
    }

    func set(_ key: String, _ groups: [RenderGroup]) {
        cache.setObject(CacheEntry(groups), forKey: key as NSString)
    }
}

// MARK: - Markdown Content View

struct MarkdownContentView: View {
    let text: String
    let groups: [RenderGroup]

    init(text: String) { self.init(text: text, cacheResult: true) }

    init(text: String, cacheResult: Bool) {
        self.text = text
        guard cacheResult else {
            groups = Self.buildRenderGroups(for: text)
            return
        }
        if let cached = RenderGroupCache.shared.get(text) {
            groups = cached
        } else {
            groups = Self.buildRenderGroups(for: text)
            RenderGroupCache.shared.set(text, groups)
        }
    }

    var body: some View { MarkdownGroupsView(groups: groups) }

    // MARK: - Render Groups

    static func buildRenderGroups(for text: String) -> [RenderGroup] {
        buildRenderGroups(from: parseBlocks(from: text))
    }

    static func buildRenderGroups(from blocks: [MarkdownBlock]) -> [RenderGroup] {
        var groups: [RenderGroup] = []
        var current = AttributedString()
        var hasContent = false
        var afterSpacer = false

        // Consecutive quote lines become one group so the left bar runs unbroken.
        var quoteBuffer = AttributedString()
        var quoteHasContent = false

        func flushQuote() {
            guard quoteHasContent else { return }
            var trimmed = quoteBuffer
            while trimmed.characters.last == "\n" {
                let lastIdx = trimmed.characters.index(before: trimmed.endIndex)
                trimmed.removeSubrange(lastIdx..<trimmed.endIndex)
            }
            if !trimmed.characters.isEmpty {
                groups.append(.blockquote(trimmed))
            }
            quoteBuffer = AttributedString()
            quoteHasContent = false
        }

        func flush() {
            flushQuote()
            guard hasContent else {
                afterSpacer = false
                return
            }
            var trimmed = current
            while trimmed.characters.last == "\n" {
                let lastIdx = trimmed.characters.index(before: trimmed.endIndex)
                trimmed.removeSubrange(lastIdx..<trimmed.endIndex)
            }
            if !trimmed.characters.isEmpty {
                groups.append(.attributedText(trimmed))
            }
            current = AttributedString()
            hasContent = false
            afterSpacer = false
        }

        for block in blocks {
            if case .blockquote = block {} else if case .spacer = block {} else {
                flushQuote()
            }

            switch block {
            case .codeBlock(let lang, let code, let isClosed):
                flush()
                groups.append(.codeBlock(language: lang, code: code, isClosed: isClosed))

            case .table(let headers, let rows, let alignments):
                flush()
                groups.append(.table(headers: headers, rows: rows, alignments: alignments))

            case .horizontalRule:
                flush()
                groups.append(.horizontalRule)

            case .heading(let level, let content):
                flush()
                let size = TypeSize.replyHeadings[level - 1]
                groups.append(.attributedText(parseInlineMarkdown(content, size: size, weight: .bold, design: .rounded)))

            case .text(let content):
                if hasContent { current.append(AttributedString(afterSpacer ? "\n\n" : "\n")) }
                afterSpacer = false
                current.append(parseInlineMarkdown(content))
                hasContent = true

            case .unorderedListItem(let indent, let content):
                flush()
                let checked = content.lowercased().hasPrefix("[x] ")
                let task = checked || content.hasPrefix("[ ] ")
                let marker = task ? (checked ? "☑" : "☐") : "•"
                groups.append(.listItem(indent: indent.count, marker: marker,
                                        text: parseInlineMarkdown(task ? String(content.dropFirst(4)) : content)))

            case .orderedListItem(let indent, let number, let content):
                flush()
                groups.append(.listItem(indent: indent.count, marker: "\(number).", text: parseInlineMarkdown(content)))

            case .media(let title, let destination):
                flush()
                groups.append(.media(title: title, destination: destination))

            case .blockquote(let content):
                if quoteHasContent {
                    quoteBuffer.append(AttributedString("\n"))
                } else {
                    flush()
                }
                var itemText = parseInlineMarkdown(content)
                itemText.foregroundColor = ShuttleTheme.secondaryText
                quoteBuffer.append(itemText)
                quoteHasContent = true

            case .spacer:
                if quoteHasContent {
                    quoteBuffer.append(AttributedString("\n"))
                } else {
                    afterSpacer = hasContent
                }
            }
        }

        flush()
        return groups
    }

    // MARK: - Block Parsing

    static func parseBlocks(from text: String) -> [MarkdownBlock] {
        var settled = SettledBlocks()
        return parseBlocks(from: text, settled: &settled)
    }

    /// `settled` gets the last place that text added later can't change anything before.
    static func parseBlocks(from text: String, settled: inout SettledBlocks) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        var currentText = ""
        var openFence: (marker: Character, length: Int)?
        var codeLanguage = ""
        var codeLines: [String] = []
        var index = 0

        func flushText() {
            let trimmed = currentText.trimmingTrailingNewlines()
            if !trimmed.isEmpty {
                blocks.append(.text(trimmed))
            }
            currentText = ""
        }

        while index < lines.count {
            let line = lines[index]
            if index < lines.count - 1, openFence == nil, currentText.isEmpty, blocks.last?.endsItsGroup == true {
                settled = SettledBlocks(lines: index, blocks: blocks.count)
            }

            let indent = line.prefix { $0 == " " }.count
            let candidate = line.dropFirst(indent)
            if let fence = openFence {
                let run = candidate.prefix { $0 == fence.marker }
                if indent <= 3, run.count >= fence.length, candidate.dropFirst(run.count).allSatisfy(\.isWhitespace) {
                    blocks.append(.codeBlock(language: codeLanguage, code: codeLines.joined(separator: "\n")))
                    openFence = nil
                    codeLines.removeAll(keepingCapacity: true)
                } else {
                    codeLines.append(line)
                }
                index += 1
                continue
            }
            if indent <= 3, let marker = candidate.first, marker == "`" || marker == "~" {
                let length = candidate.prefix { $0 == marker }.count
                let info = candidate.dropFirst(length)
                if length >= 3, marker == "~" || !info.contains("`") {
                    flushText()
                    openFence = (marker, length)
                    codeLanguage = String(info.split(whereSeparator: \.isWhitespace).first ?? "")
                    index += 1
                    continue
                }
            }

            if parseUnorderedListItem(line) == nil, let media = MarkdownLinks.media(onItsOwnIn: line) {
                flushText()
                blocks.append(.media(title: media.title, destination: media.destination))
                index += 1
                continue
            }

            if let table = parseTable(lines: lines, startIndex: index) {
                flushText()
                blocks.append(.table(headers: table.headers, rows: table.rows, alignments: table.alignments))
                index = table.endIndex
                continue
            }

            if let headingMatch = parseHeading(line) {
                flushText()
                blocks.append(.heading(level: headingMatch.level, content: headingMatch.content))
                index += 1
                continue
            }

            let trimmedLine = line.trimmingCharacters(in: .whitespaces)
            if trimmedLine.count >= 3,
               (trimmedLine.allSatisfy({ $0 == "-" || $0 == " " }) && trimmedLine.contains("-")) ||
               (trimmedLine.allSatisfy({ $0 == "*" || $0 == " " }) && trimmedLine.contains("*")) ||
               (trimmedLine.allSatisfy({ $0 == "_" || $0 == " " }) && trimmedLine.contains("_")),
               trimmedLine.filter({ $0 != " " }).count >= 3 {
                flushText()
                blocks.append(.horizontalRule)
                index += 1
                continue
            }

            if let listContent = parseUnorderedListItem(line) {
                flushText()
                blocks.append(.unorderedListItem(indent: String(line.prefix(while: \.isWhitespace)), content: listContent))
                index += 1
                continue
            }

            if let (number, listContent) = parseOrderedListItem(line) {
                flushText()
                blocks.append(.orderedListItem(indent: String(line.prefix(while: \.isWhitespace)), number: number, content: listContent))
                index += 1
                continue
            }

            if trimmedLine.hasPrefix(">") {
                flushText()
                var quoteContent = String(trimmedLine.dropFirst())
                if quoteContent.hasPrefix(" ") {
                    quoteContent = String(quoteContent.dropFirst())
                }
                blocks.append(.blockquote(content: quoteContent))
                index += 1
                continue
            }

            if trimmedLine.isEmpty {
                if !currentText.isEmpty {
                    flushText()
                    blocks.append(.spacer)
                }
                index += 1
                continue
            }

            if !currentText.isEmpty { currentText += "\n" }
            currentText += line
            index += 1
        }

        // A fence still open at the end is a code block being streamed.
        if openFence != nil {
            blocks.append(.codeBlock(language: codeLanguage, code: codeLines.joined(separator: "\n"), isClosed: false))
        } else {
            flushText()
        }

        return blocks
    }

    // MARK: - Table Parsing

    private static func parseTable(lines: [String], startIndex: Int) -> (headers: [String], rows: [[String]], alignments: [TextAlignment], endIndex: Int)? {
        guard startIndex + 1 < lines.count else { return nil }

        let headerLine = lines[startIndex]
        let separatorLine = lines[startIndex + 1]

        guard headerLine.contains("|") else { return nil }

        let headers = parseTableRow(headerLine)
        let separators = parseTableRow(separatorLine)
        guard !headers.isEmpty, separators.count == headers.count,
              separators.allSatisfy({ cell in
                  var dashes = cell[...]
                  if dashes.first == ":" { dashes = dashes.dropFirst() }
                  if dashes.last == ":" { dashes = dashes.dropLast() }
                  return !dashes.isEmpty && dashes.allSatisfy { $0 == "-" }
              }) else { return nil }

        var rows: [[String]] = []
        var currentIndex = startIndex + 2

        while currentIndex < lines.count {
            let rowLine = lines[currentIndex]
            let trimmed = rowLine.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, trimmed.contains("|") else { break }
            rows.append(parseTableRow(rowLine))
            currentIndex += 1
        }

        let alignments: [TextAlignment] = separators.map { marker in
            guard marker.hasSuffix(":") else { return .leading }
            return marker.hasPrefix(":") ? .center : .trailing
        }
        return (headers, rows, alignments, currentIndex)
    }

    private static func parseTableRow(_ line: String) -> [String] {
        var cells: [String] = []
        var cell = ""
        var backslashes = 0
        var endsWithDelimiter = false
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        let body = trimmed.hasPrefix("|") ? trimmed.dropFirst() : trimmed[...]
        for char in body {
            endsWithDelimiter = char == "|" && backslashes.isMultiple(of: 2)
            if endsWithDelimiter {
                cells.append(cell.trimmingCharacters(in: .whitespaces))
                cell = ""
            } else {
                if char == "|" { cell.removeLast() }
                cell.append(char)
            }
            backslashes = char == "\\" ? backslashes + 1 : 0
        }
        if !endsWithDelimiter { cells.append(cell.trimmingCharacters(in: .whitespaces)) }
        return cells
    }

    // MARK: - Line Parsers

    private static func parseHeading(_ line: String) -> (level: Int, content: String)? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        var level = 0
        for char in trimmed {
            if char == "#" { level += 1 } else { break }
        }
        guard level >= 1, level <= 6, trimmed.count > level else { return nil }
        let rest = trimmed.dropFirst(level)
        guard rest.first == " " else { return nil }
        let content = String(rest.dropFirst()).trimmingCharacters(in: .whitespaces)
        guard !content.isEmpty else { return nil }
        return (level, content)
    }

    private static func parseUnorderedListItem(_ line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("+ ") {
            return String(trimmed.dropFirst(2))
        }
        return nil
    }

    private static func parseOrderedListItem(_ line: String) -> (Int, String)? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard let dotIndex = trimmed.firstIndex(of: ".") else { return nil }
        let numberPart = trimmed[trimmed.startIndex..<dotIndex]
        guard let number = Int(numberPart), number >= 0 else { return nil }
        let afterDot = trimmed[trimmed.index(after: dotIndex)...]
        guard afterDot.hasPrefix(" ") else { return nil }
        return (number, String(afterDot.dropFirst()))
    }
}

// MARK: - Group Views

struct MarkdownGroupsView: View {
    let groups: [RenderGroup]
    var settledCount = 0
    var parse = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(groups.indices, id: \.self) { index in
                RenderGroupView(group: groups[index], settledBy: index < settledCount ? parse : nil).equatable()
            }
        }
    }
}

/// Equatable, so a streamed reply lays out only the groups that changed.
private struct RenderGroupView: View, Equatable {
    let group: RenderGroup
    /// The parse that made this group final: one in the same place from the same parse is the same group.
    let settledBy: Int?

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.settledBy != nil && lhs.settledBy == rhs.settledBy || lhs.group == rhs.group
    }

    var body: some View {
        switch group {
        case .attributedText(let attrStr):
            InlineMarkdownText(attrStr)
                .lineSpacing(TypeSize.readingLineSpacing)
                .textSelection(.enabled)
                // Markdown strips trailing newlines, so reserve the ideal height or the last line clips.
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .listItem(let indent, let marker, let text):
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text(verbatim: marker)
                    .font(.system(size: TypeSize.body).monospacedDigit())
                    .foregroundStyle(ShuttleTheme.secondaryText)
                    .frame(minWidth: 16, alignment: .trailing)
                InlineMarkdownText(text)
                    .lineSpacing(TypeSize.readingLineSpacing)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.leading, CGFloat(min(indent, 12)) * 5)
            .textSelection(.enabled)
        case .blockquote(let attrStr):
            BlockquoteView(content: attrStr)
        case .codeBlock(let language, let code, let isClosed):
            CodeBlockView(language: language, code: code, isClosed: isClosed)
                .padding(.vertical, 3)
        case .table(let headers, let rows, let alignments):
            MarkdownTableView(headers: headers, rows: rows, alignments: alignments)
                .padding(.vertical, 3)
        case .media(let title, let destination):
            LocalMediaView(title: title, destination: destination)
                .padding(.vertical, 3)
        case .horizontalRule:
            Rectangle()
                .fill(ShuttleTheme.hairline)
                .frame(height: 0.5)
                .padding(.vertical, 8)
        }
    }
}

// MARK: - Blocks and Render Groups

nonisolated enum MarkdownBlock: Equatable {
    case heading(level: Int, content: String)
    case text(String)
    case codeBlock(language: String, code: String, isClosed: Bool = true)
    case unorderedListItem(indent: String, content: String)
    case orderedListItem(indent: String, number: Int, content: String)
    case blockquote(content: String)
    case table(headers: [String], rows: [[String]], alignments: [TextAlignment])
    case horizontalRule
    case media(title: String, destination: String)
    case spacer

    /// Later blocks start a group of their own; text and quotes may still grow.
    var endsItsGroup: Bool {
        switch self {
        case .heading, .codeBlock, .unorderedListItem, .orderedListItem, .table, .horizontalRule, .media: true
        case .text, .blockquote, .spacer: false
        }
    }
}

nonisolated struct SettledBlocks: Equatable {
    var lines = 0
    var blocks = 0
}

nonisolated enum RenderGroup: Equatable {
    case listItem(indent: Int, marker: String, text: AttributedString)
    case attributedText(AttributedString)
    case blockquote(AttributedString)
    case codeBlock(language: String, code: String, isClosed: Bool = true)
    case table(headers: [String], rows: [[String]], alignments: [TextAlignment])
    case horizontalRule
    case media(title: String, destination: String)
}

// MARK: - Inline Markdown

func parseInlineMarkdown(_ content: String, size: CGFloat = TypeSize.reading, weight: Font.Weight = .regular,
                         design: Font.Design = .default) -> AttributedString {
    let markdown = MarkdownLinks.encodingSpaces(sanitizeMarkdownLinkURLs(content))
    guard var result = try? AttributedString(
        markdown: markdown,
        options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
    ) else {
        return AttributedString(content)
    }
    let unsafeLinks = result.runs.filter { $0.link.map(isOpenableLink) == false }.map(\.range)
    for range in unsafeLinks { result[range].link = nil }
    for (url, range) in result.runs[\.imageURL] {
        if let url, isOpenableLink(url), result[range].link == nil { result[range].link = url }
    }
    // Detect links after parsing so code spans and explicit link destinations remain literal.
    for run in result.runs where run.link == nil && run.inlinePresentationIntent?.contains(.code) != true {
        let value = String(result[run.range].characters)
        guard value.contains("://") else { continue }
        for match in markdownLinkDetector?.matches(in: value, range: NSRange(value.startIndex..., in: value)) ?? [] {
            guard let url = match.url, ["http", "https"].contains(url.scheme?.lowercased()),
                  let range = Range(match.range, in: value) else { continue }
            let start = result.characters.index(run.range.lowerBound, offsetBy: value.distance(from: value.startIndex, to: range.lowerBound))
            let end = result.characters.index(start, offsetBy: value[range].count)
            result[start..<end].link = url
        }
    }
    // Set the base font run by run so bold and italic from the markdown survive.
    var codeRanges: [Range<AttributedString.Index>] = []
    for run in result.runs {
        guard let intent = run.inlinePresentationIntent else {
            result[run.range].font = .system(size: size, weight: weight, design: design)
            continue
        }
        if intent.contains(.code) {
            codeRanges.append(run.range)
        } else {
            let isBold = intent.contains(.stronglyEmphasized)
            let isItalic = intent.contains(.emphasized)
            // SF Rounded has no italic.
            switch (isBold, isItalic) {
            case (true, true):  result[run.range].font = .system(size: size, weight: .bold).italic()
            case (true, false): result[run.range].font = .system(size: size, weight: .bold, design: design)
            case (false, true): result[run.range].font = .system(size: size, weight: weight).italic()
            default:            result[run.range].font = .system(size: size, weight: weight, design: design)
            }
        }
    }
    for range in codeRanges.reversed() {
        result[range].font = .system(size: codeSize(in: size), design: .monospaced)
        result[range].foregroundColor = .primary
        result[range].baselineOffset = 0.5
    }
    return result
}

/// In a reply's text the size of its code blocks.
private func codeSize(in size: CGFloat) -> CGFloat { size == TypeSize.reading ? TypeSize.code : size - 1 }

// Code spans stay in the sentence's own selectable text layout.
struct InlineMarkdownText: View {
    private struct CodeSpan: TextAttribute {}

    private struct CodeBackground: TextRenderer {
        let color: Color

        func draw(layout: Text.Layout, in context: inout GraphicsContext) {
            for line in layout {
                for run in line where run[CodeSpan.self] != nil {
                    let bounds = run.typographicBounds.rect.insetBy(dx: -1.5, dy: -0.5)
                    let shape = Corner.shape(Corner.small)
                    context.fill(shape.path(in: bounds), with: .color(color))
                }
                context.draw(line)
            }
        }
    }

    private let value: AttributedString

    init(_ value: AttributedString) {
        self.value = value
    }

    var body: some View {
        content.tint(ActivityPalette.link)
    }

    @ViewBuilder
    private var content: some View {
        if value.runs.contains(where: Self.isCode) {
            Text(LocalizedStringKey(stringInterpolation: fragments))
                .textRenderer(CodeBackground(color: ShuttleTheme.inlineCodeBackground))
        } else {
            Text(value)
        }
    }

    /// One flat text, since nested ones are resolved level by level.
    private var fragments: LocalizedStringKey.StringInterpolation {
        var fragments = LocalizedStringKey.StringInterpolation(literalCapacity: 0, interpolationCount: value.runs.count)
        for run in value.runs {
            let fragment = Text(AttributedString(value[run.range]))
            fragments.appendInterpolation(Self.isCode(run) ? fragment.customAttribute(CodeSpan()) : fragment)
        }
        return fragments
    }

    private static func isCode(_ run: AttributedString.Runs.Run) -> Bool {
        run.inlinePresentationIntent?.contains(.code) == true
    }
}

private func isOpenableLink(_ url: URL) -> Bool {
    ["http", "https", "mailto"].contains(url.scheme?.lowercased()) || LocalFile.isReference(url.absoluteString)
}

// Strips backticks a model sometimes leaves inside the URL of a `[text](url)` link.
func sanitizeMarkdownLinkURLs(_ text: String) -> String {
    guard text.utf8.contains(UInt8(ascii: "`")), text.contains("]("), let regex = backtickedLinkURL else { return text }
    let range = NSRange(text.startIndex..., in: text)
    var result = text
    for match in regex.matches(in: text, range: range).reversed() {
        guard let fullRange = Range(match.range, in: result),
              let labelRange = Range(match.range(at: 1), in: result),
              let urlRange = Range(match.range(at: 2), in: result) else { continue }
        let label = String(result[labelRange])
        let url = String(result[urlRange]).replacingOccurrences(of: "`", with: "")
        result.replaceSubrange(fullRange, with: "[\(label)](\(url))")
    }
    return result
}

private let backtickedLinkURL = try? NSRegularExpression(pattern: #"\[([^\]]*)\]\(([^)]*`[^)]*)\)"#)

private let markdownLinkDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

// MARK: - Blockquote View

private struct BlockquoteView: View {
    let content: AttributedString

    var body: some View {
        InlineMarkdownText(content)
            .lineSpacing(TypeSize.readingLineSpacing)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 13)
            .overlay(alignment: .leading) {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(ShuttleTheme.accent)
                    .frame(width: 3)
            }
    }
}

// MARK: - Table View

private struct MarkdownTableView: View {
    let headers: [String]
    let rows: [[String]]
    let alignments: [TextAlignment]
    private let usesShortLabelColumn: Bool

    init(headers: [String], rows: [[String]], alignments: [TextAlignment]) {
        self.headers = headers
        self.rows = rows
        self.alignments = alignments
        usesShortLabelColumn = headers.count == 2 && headers[0].count <= 12
            && rows.allSatisfy { ($0.first?.count ?? 0) <= 12 }
    }

    private static let readableColumn: CGFloat = 76
    /// This many columns fit wherever a reply shows, so nothing needs to be tried.
    private static let columnsThatAlwaysFit = 4

    var body: some View {
        let readableWidth = CGFloat(headers.count) * Self.readableColumn
        let fitted = table.frame(minWidth: readableWidth, idealWidth: readableWidth, maxWidth: .infinity)
        if headers.count <= Self.columnsThatAlwaysFit {
            fitted
        } else {
            // It lays out both tables again on every update of the thread around it.
            ViewThatFits(in: .horizontal) {
                fitted
                ScrollView(.horizontal) {
                    table.frame(width: CGFloat(headers.count) * 114)
                }
            }
        }
    }

    private var table: some View {
        VStack(spacing: 0) {
            tableRow(headers, isHeader: true)
            Hairline()
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                tableRow(row, isHeader: false)
                if index + 1 < rows.count { Rectangle().fill(ShuttleTheme.tableRowLine).frame(height: 1) }
            }
        }
        .textSelection(.enabled)
        .padding(.vertical, 4)
    }

    private func tableRow(_ values: [String], isHeader: Bool) -> some View {
        HStack(alignment: .top, spacing: 16) {
            ForEach(headers.indices, id: \.self) { index in
                cellView(text: index < values.count ? values[index] : "", isHeader: isHeader, alignment: alignments[index])
                    .frame(width: index == 0 && usesShortLabelColumn ? 104 : nil)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func cellView(text: String, isHeader: Bool, alignment: TextAlignment) -> some View {
        InlineMarkdownText(parseInlineMarkdown(text, size: TypeSize.body, weight: isHeader ? .semibold : .regular))
            .multilineTextAlignment(alignment)
            .font(.system(size: TypeSize.body, weight: isHeader ? .semibold : .regular))
            .foregroundStyle(ActivityPalette.text)
            .lineLimit(nil)
            .fixedSize(horizontal: false, vertical: true)
            .lineSpacing(3)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: alignment == .leading ? .leading : alignment == .trailing ? .trailing : .center)
    }
}

// MARK: - String Extension

private extension String {
    func trimmingTrailingNewlines() -> String {
        var result = self
        while result.hasSuffix("\n") {
            result.removeLast()
        }
        return result
    }
}
