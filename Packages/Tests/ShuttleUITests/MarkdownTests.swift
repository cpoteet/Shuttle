// Copied from Clarc (https://github.com/ttnear/Clarc), Packages/Tests/ClarcChatKitTests/MarkdownResponseTests.swift, Apache License 2.0. Changed: English text, web preview test dropped, streaming fence test added.

import AppKit
import SwiftUI
import Testing
@testable import ShuttleUI

@MainActor
struct MarkdownTests {
    @Test func fencesPreserveBlankLinesAndShorterFences() {
        let source = "  ````md\r\n\r\n```\r\n\r\n  ````\r\n~~~swift\nlet x = 1"
        #expect(MarkdownContentView.parseBlocks(from: source) == [
            .codeBlock(language: "md", code: "\n```\n"),
            .codeBlock(language: "swift", code: "let x = 1", isClosed: false)
        ])
    }

    @Test func escapedPipesAndDataRowsSurvive() {
        let source = "| A | B |\n| :- | -: |\n| a\\|b | `c\\|d` |\n| --- | --- |"
        #expect(MarkdownContentView.parseBlocks(from: source) == [
            .table(headers: ["A", "B"], rows: [["a|b", "`c|d`"], ["---", "---"]], alignments: [.leading, .trailing])
        ])
        #expect(MarkdownContentView.parseBlocks(from: "A | B\n---") == [.text("A | B"), .horizontalRule])
    }

    @Test func linksPreserveVisibleTextAndCode() {
        let value = parseInlineMarkdown("Café https://example.com, `https://code.example` [docs](https://docs.example)")
        #expect(String(value.characters) == "Café https://example.com, https://code.example docs")
        #expect(value.runs.compactMap { $0.link?.host } == ["example.com", "docs.example"])
    }

    @Test func explicitLinksKeepOnlyWebMailAndFiles() {
        let value = parseInlineMarkdown("[a](https://a.example) [b](HTTP://b.example) [c](mailto:me@example.com) "
            + "[d](file:///etc/hosts) [e](x-apple.systempreferences:com.apple.preference.security) [f](notes.md) "
            + "[g](javascript:alert) [h](#top) [i](a.swift:12)")
        #expect(String(value.characters) == "a b c d e f g h i")
        #expect(value.runs.compactMap { $0.link?.absoluteString }
            == ["https://a.example", "HTTP://b.example", "mailto:me@example.com", "file:///etc/hosts", "notes.md", "a.swift:12"])
    }

    @Test func unclosedFenceWhileStreaming() throws {
        let source = "Here is the change:\n\n```swift\nlet x = 1\nfunc run() {"
        #expect(MarkdownContentView.parseBlocks(from: source) == [
            .text("Here is the change:"),
            .spacer,
            .codeBlock(language: "swift", code: "let x = 1\nfunc run() {", isClosed: false)
        ])
        let groups = MarkdownContentView(text: source, cacheResult: false).groups
        let last = try #require(groups.last)
        guard case .codeBlock(let language, let code, _) = last else {
            Issue.record("Expected a code block, got \(last)")
            return
        }
        #expect(language == "swift")
        #expect(code == "let x = 1\nfunc run() {")
    }

    // MARK: - Streaming

    private static let pieces = [
        "# Title\n", "Some **bold** text", " with `code` | and a pipe\n", "\n", "\n\n", "- item | one\n", "- [x] done\n",
        "2. second\n", "| A | B |\n", "|---|---|\n", "| 1 | 2 |\n", "```swift\n", "let x = 1\n", "```\n", "~~~\n", "> quote\n",
        ">\n", "---\n", "* * *\r\n", "Café 👩‍👩‍👧 https://example.com\r\n", "   \n", "[a](https://b`c`.example)\n", "end",
    ]

    @Test func aStreamedReplyGetsTheSameGroupsAsItsWholeText() {
        var random = SeededRandom(state: 7)
        for _ in 0..<40 {
            let source = (0..<30).map { _ in Self.pieces.randomElement(using: &random) ?? "" }.joined()
            let parser = StreamingMarkdownParser()
            var end = source.startIndex
            while end < source.endIndex {
                end = source.index(end, offsetBy: Int.random(in: 1...9, using: &random), limitedBy: source.endIndex)
                    ?? source.endIndex
                let shown = String(source[..<end])
                #expect(parser.groups(for: shown) == MarkdownContentView.buildRenderGroups(for: shown), "\(shown.debugDescription)")
            }
        }
    }

    @Test func aStreamedReplyThatIsReplacedStartsOver() {
        let parser = StreamingMarkdownParser()
        _ = parser.groups(for: "# One\n\n- a\n- b\n")
        let other = "# Two\n\n- c\n"
        #expect(parser.groups(for: other) == MarkdownContentView.buildRenderGroups(for: other))
    }

    private struct SeededRandom: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state ^ (state >> 31)
        }
    }

    @Test func tableWrapsWhenWindowNarrows() throws {
        let source = "| Setting | Description |\n| --- | --- |\n| Model | "
            + String(repeating: "Uses the model you picked for this session. ", count: 5) + "|"
        let renderer = ImageRenderer(content: MarkdownView(source))
        renderer.proposedSize = ProposedViewSize(width: 680, height: nil)
        let wide = try #require(renderer.cgImage)
        renderer.proposedSize = ProposedViewSize(width: 320, height: nil)
        let narrow = try #require(renderer.cgImage)
        #expect(narrow.width <= 321)
        #expect(narrow.height > wide.height)
    }

    @Test func streamingMarkdownUpdatesAfterFirstLayout() async throws {
        let host = NSHostingView(rootView: MarkdownView("**First line**", isStreaming: true).frame(width: 320))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.displayIfNeeded()
        let initialHeight = host.fittingSize.height
        host.rootView = MarkdownView("## Result\n\n- First item\n- Second item", isStreaming: true).frame(width: 320)
        for _ in 0..<70 where host.fittingSize.height <= initialHeight + 20 {
            try await Task.sleep(for: .milliseconds(30))
        }
        #expect(host.fittingSize.height > initialHeight + 20)
    }
}
