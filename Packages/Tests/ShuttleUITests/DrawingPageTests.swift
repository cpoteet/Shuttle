import Foundation
import Testing
@testable import ShuttleUI

// See docs/notes/implementation-notes.md#drawings
@Suite struct DrawingPageTests {
    @Test func thePageHoldsTheDrawingUntouched() {
        let code = "<style>.a{color:var(--text-primary)}</style><p class=\"a\">1 < 2 & \\(x)</p><script>run()</script>"
        let page = DrawingPage.html(title: "A <b> & c", code: code)
        #expect(page.hasPrefix("<!DOCTYPE html>"))
        #expect(page.contains(code))
        #expect(page.contains("<title>A &lt;b&gt; &amp; c</title>"))
        #expect(page.contains("<meta charset=\"utf-8\">"))
    }

    @Test func theIconFontIsLoadedOnlyWhenUsed() {
        #expect(!DrawingPage.html(title: "a", code: "<p>title</p>").contains("tabler"))
        #expect(DrawingPage.html(title: "a", code: "<i class=\"ti ti-x\"></i>").contains("tabler-icons.min.css"))
    }

    @Test func everyColorHasALightAndADarkValue() {
        let page = DrawingPage.html(title: "a", code: "")
        for name in ["--text-primary", "--text-secondary", "--text-muted", "--surface-0", "--surface-1", "--surface-2",
                     "--surface-popover", "--border", "--border-strong", "--bg-neutral", "--bg-danger", "--text-success",
                     "--border-accent", "--fill-danger", "--on-danger", "--bg-tint-orange", "--bg-highlight",
                     "--fill-ghost-hover"] {
            #expect(page.components(separatedBy: name + ":").count == 3, "\(name)")
        }
    }

    @Test func theFileIsNamedAfterTheDrawingAndItsCode() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("shuttle-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = try DrawingPage.write(title: "../Edit/card: 1", code: "<p>1</p>", in: folder)
        let again = try DrawingPage.write(title: "../Edit/card: 1", code: "<p>1</p>", in: folder)
        let other = try DrawingPage.write(title: "../Edit/card: 1", code: "<p>2</p>", in: folder)
        #expect(first == again && first != other)
        #expect(first.deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL)
        #expect(first.lastPathComponent.hasPrefix("Edit card 1 ") && first.pathExtension == "html")
        #expect(try String(contentsOf: other, encoding: .utf8).contains("<p>2</p>"))
    }
}
