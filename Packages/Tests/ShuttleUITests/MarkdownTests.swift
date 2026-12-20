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
            .codeBlock(language: "swift", code: "let x = 1")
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

    @Test func explicitLinksKeepOnlyWebAndMailSchemes() {
        let value = parseInlineMarkdown("[a](https://a.example) [b](HTTP://b.example) [c](mailto:me@example.com) "
            + "[d](file:///etc/hosts) [e](x-apple.systempreferences:com.apple.preference.security) [f](notes.md)")
        #expect(String(value.characters) == "a b c d e f")
        #expect(value.runs.compactMap { $0.link?.absoluteString }
            == ["https://a.example", "HTTP://b.example", "mailto:me@example.com"])
    }

    @Test func unclosedFenceWhileStreaming() throws {
        let source = "Here is the change:\n\n```swift\nlet x = 1\nfunc run() {"
        #expect(MarkdownContentView.parseBlocks(from: source) == [
            .text("Here is the change:"),
            .spacer,
            .codeBlock(language: "swift", code: "let x = 1\nfunc run() {")
        ])
        let groups = MarkdownContentView(text: source, cacheResult: false).groups
        let last = try #require(groups.last)
        guard case .codeBlock(let language, let code) = last else {
            Issue.record("Expected a code block, got \(last)")
            return
        }
        #expect(language == "swift")
        #expect(code == "let x = 1\nfunc run() {")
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
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(2)
        while host.fittingSize.height <= initialHeight + 20 && clock.now < deadline {
            try await Task.sleep(for: .milliseconds(30))
        }
        #expect(host.fittingSize.height > initialHeight + 20)
    }
}
