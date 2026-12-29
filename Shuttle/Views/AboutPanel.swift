import AppKit
import ShuttleCore

enum AboutPanel {
    static func show() {
        NSApp.activate()
        // An empty build number, since a release's is the same as its version.
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits, .version: ""])
    }

    private static var credits: NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.paragraphSpacing = 6
        let links = [("Website", ShuttleLinks.website), ("What’s New", ShuttleLinks.whatsNew),
                     ("Privacy", ShuttleLinks.privacy), ("GitHub", ShuttleLinks.gitHub)]
            .map { AttributedString($0, attributes: AttributeContainer([.link: $1])) }

        var text = AttributedString("A small, native Mac app for the Claude Code and Codex you already have.\n")
        for (index, link) in links.enumerated() {
            if index > 0 { text += AttributedString("  ·  ") }
            text += link
        }
        text += AttributedString("\nNot made by or affiliated with Anthropic or OpenAI.")
        text.mergeAttributes(AttributeContainer([
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: style,
        ]))
        return NSAttributedString(text)
    }
}
