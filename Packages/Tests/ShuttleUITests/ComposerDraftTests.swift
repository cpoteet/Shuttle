import AppKit
import Foundation
import ShuttleCore
import Testing
import UniformTypeIdentifiers
@testable import ShuttleUI

@MainActor
struct ComposerDraftTests {
    private static func command(_ name: String) -> SlashCommand {
        SlashCommand(name: name, summary: name, argumentHint: nil, aliases: [], isAvailable: true)
    }

    private static func withFolder(_ body: (URL, AttachmentIntake) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("shuttle-composer-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try await body(root, AttachmentIntake(store: root.appendingPathComponent("store", isDirectory: true)))
    }

    @Test func draftMovesToAnotherKey() {
        let drafts = ComposerDrafts()
        let draft = drafts.draft(for: "a")
        draft.text = "keep me"
        drafts.move(from: "a", to: "b")
        #expect(drafts.draft(for: "b") === draft)
        #expect(drafts.draft(for: "a").text.isEmpty)
        drafts.move(from: "b", to: "b")
        #expect(drafts.draft(for: "b") === draft)
    }

    @Test func draftsAreKeptPerKey() {
        let drafts = ComposerDrafts()
        drafts.draft(for: "a").text = "first"
        drafts.draft(for: "b").text = "second"
        #expect(drafts.draft(for: "a").text == "first")
        #expect(drafts.draft(for: "b").text == "second")
        #expect(drafts.draft(for: "a") === drafts.draft(for: "a"))
    }

    @Test func insertingACommandReplacesAPartialOne() {
        let draft = ComposerDraft()
        draft.insert(Self.command("compact"))
        #expect(draft.text == "/compact ")
        draft.text = "/co"
        draft.insert(Self.command("compact"))
        #expect(draft.text == "/compact ")
        draft.text = "/model sonnet"
        draft.insert(Self.command("compact"))
        #expect(draft.text == "/compact sonnet")
    }

    @Test func insertingACommandKeepsTypedText() {
        let draft = ComposerDraft()
        draft.text = "focus on tests"
        draft.insert(Self.command("compact"))
        #expect(draft.text == "/compact focus on tests")
    }

    @Test func fileBecomesAnAttachment() async throws {
        try await Self.withFolder { root, intake in
            let file = root.appendingPathComponent("notes.txt")
            try Data("hi".utf8).write(to: file)
            let draft = ComposerDraft()
            await draft.add(fileURLs: [file], intake: intake) { _ in Issue.record("not a folder") }
            #expect(draft.attachments.map(\.name) == ["notes.txt"])
            #expect(draft.pendingIntakes == 0)
        }
    }

    @Test func folderGoesToTheExtraFolderHandler() async throws {
        try await Self.withFolder { root, intake in
            let folder = root.appendingPathComponent("other", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let draft = ComposerDraft()
            var folders: [URL] = []
            await draft.add(fileURLs: [folder], intake: intake) { folders.append($0) }
            #expect(folders.map(\.lastPathComponent) == ["other"])
            #expect(draft.attachments.isEmpty)
        }
    }

    @Test func refusedIntakeShowsItsMessageForAWhile() async throws {
        try await Self.withFolder { root, intake in
            let draft = ComposerDraft(noticeDuration: .milliseconds(50))
            await draft.add(fileURLs: [root.appendingPathComponent("gone.png")], intake: intake) { _ in }
            #expect(draft.notice == "gone.png can't be read.")
            #expect(draft.attachments.isEmpty)
            let deadline = ContinuousClock.now + .seconds(3)
            while draft.notice != nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
            #expect(draft.notice == nil)
        }
    }

    @Test func pastedImageDataBecomesAnAttachment() async throws {
        try await Self.withFolder { _, intake in
            let draft = ComposerDraft()
            await draft.add(imageData: Self.png, typeIdentifier: UTType.png.identifier, intake: intake)
            #expect(draft.attachments.map(\.kind) == [.image])
        }
    }

    @Test func sendingRemovesOnlyWhatWasSent() {
        let draft = ComposerDraft()
        let sent = Attachment(kind: .file, name: "a", mediaType: nil, fileURL: nil, data: nil)
        let added = Attachment(kind: .file, name: "b", mediaType: nil, fileURL: nil, data: nil)
        draft.text = "hello"
        draft.append([sent, added])
        draft.consume(text: "hello", attachmentIDs: [sent.id])
        #expect(draft.text.isEmpty)
        #expect(draft.attachments == [added])
        draft.text = "changed"
        draft.consume(text: "hello", attachmentIDs: [])
        #expect(draft.text == "changed")
    }

    @Test func emptyMeansNoTextAndNoAttachments() {
        let draft = ComposerDraft()
        draft.text = "  \n"
        #expect(draft.isEmpty)
        draft.append([Attachment(kind: .file, name: "a", mediaType: nil, fileURL: nil, data: nil)])
        #expect(!draft.isEmpty)
    }

    // MARK: - Pasteboard

    private static var png: Data {
        let image = NSImage(size: NSSize(width: 4, height: 4), flipped: false) { rect in
            NSColor.red.setFill()
            rect.fill()
            return true
        }
        let rep = NSBitmapImageRep(data: image.tiffRepresentation!)!
        return rep.representation(using: .png, properties: [:])!
    }

    private static func pasteboard(_ fill: (NSPasteboard) -> Void) -> NSPasteboard {
        let board = NSPasteboard(name: NSPasteboard.Name("shuttle-test-\(UUID().uuidString)"))
        board.clearContents()
        fill(board)
        return board
    }

    // MARK: - Paste from anywhere in the window

    private static func pasteMenuItem() -> NSMenuItem {
        NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
    }

    @Test func pasteFallbackFollowsTheWindowOnce() {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled],
                              backing: .buffered, defer: true)
        let before = window.nextResponder
        let fallback = ComposerPasteFallback(pasteboard: Self.pasteboard { _ in })
        fallback.install(in: window)
        fallback.install(in: window)
        #expect(window.nextResponder === fallback)
        #expect(fallback.nextResponder === before)
        #expect(window.tryToPerform(#selector(NSText.paste(_:)), with: nil))
    }

    @Test func pasteFallbackAttachesAnImageToTheShownDraft() async throws {
        try await Self.withFolder { _, intake in
            let board = Self.pasteboard { $0.setData(Self.png, forType: .png) }
            defer { board.releaseGlobally() }
            let fallback = ComposerPasteFallback(pasteboard: board)
            #expect(!fallback.validateMenuItem(Self.pasteMenuItem()))
            let draft = ComposerDraft()
            fallback.target = { ComposerPasteTarget(draft: draft, intake: intake) { _ in } }
            #expect(fallback.validateMenuItem(Self.pasteMenuItem()))
            fallback.paste(nil)
            for _ in 0..<300 where draft.attachments.isEmpty {
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(draft.attachments.map(\.kind) == [.image])
            #expect(draft.text.isEmpty)
        }
    }

    @Test func pasteFallbackAppendsPlainText() async throws {
        try await Self.withFolder { _, intake in
            let board = Self.pasteboard { $0.setString(" and more", forType: .string) }
            defer { board.releaseGlobally() }
            let fallback = ComposerPasteFallback(pasteboard: board)
            let draft = ComposerDraft()
            draft.text = "Fix this"
            fallback.target = { ComposerPasteTarget(draft: draft, intake: intake) { _ in } }
            #expect(fallback.validateMenuItem(Self.pasteMenuItem()))
            fallback.paste(nil)
            #expect(draft.text == "Fix this and more")
            #expect(draft.attachments.isEmpty)
        }
    }

    @Test func emptyPasteboardDisablesTheFallback() async throws {
        try await Self.withFolder { _, intake in
            let board = Self.pasteboard { _ in }
            defer { board.releaseGlobally() }
            let fallback = ComposerPasteFallback(pasteboard: board)
            fallback.target = { ComposerPasteTarget(draft: ComposerDraft(), intake: intake) { _ in } }
            #expect(!fallback.validateMenuItem(Self.pasteMenuItem()))
        }
    }

    @Test func fileURLsWinOverTheirIconImage() {
        let file = URL(fileURLWithPath: "/tmp/report.pdf")
        let board = Self.pasteboard { board in
            board.writeObjects([file as NSURL])
            board.setData(Self.png, forType: .png)
        }
        #expect(ComposerPasteboard.content(of: board, for: .paste) == .files([file]))
        board.releaseGlobally()
    }

    @Test func pastedImageWithoutTextIsReadWithItsType() {
        let board = Self.pasteboard { $0.setData(Self.png, forType: .png) }
        #expect(ComposerPasteboard.content(of: board, for: .paste)
            == .image(Self.png, typeIdentifier: UTType.png.identifier))
        board.releaseGlobally()
    }

    @Test func pastedTextWinsOverItsImage() {
        let board = Self.pasteboard { board in
            board.setData(Self.png, forType: .png)
            board.setString("A1\tB1", forType: .string)
        }
        #expect(ComposerPasteboard.content(of: board, for: .paste) == nil)
        #expect(ComposerPasteboard.content(of: board, for: .drop)
            == .image(Self.png, typeIdentifier: UTType.png.identifier))
        board.releaseGlobally()
    }

    /// A browser's Copy Image: the image, its URL, and the same URL as plain text.
    @Test func copiedImageWinsOverItsLoneURL() {
        let address = "https://example.com/images/cat.png"
        let board = Self.pasteboard { board in
            board.declareTypes([.png, .tiff, .URL, .string], owner: nil)
            board.setData(Self.png, forType: .png)
            board.setData(Self.png, forType: .tiff)
            board.setString(address, forType: .URL)
            board.setString(" \(address)\n", forType: .string)
        }
        #expect(ComposerPasteboard.content(of: board, for: .paste)
            == .image(Self.png, typeIdentifier: UTType.png.identifier))
        board.releaseGlobally()
    }

    @Test func imageWithProseThatHoldsAURLPastesText() {
        let board = Self.pasteboard { board in
            board.setData(Self.png, forType: .png)
            board.setString("Revenue by month, see https://example.com/q4", forType: .string)
        }
        #expect(ComposerPasteboard.content(of: board, for: .paste) == nil)
        board.releaseGlobally()
    }

    @Test func plainTextIsLeftToTheTextView() {
        let board = Self.pasteboard { $0.setString("hello", forType: .string) }
        #expect(ComposerPasteboard.content(of: board, for: .paste) == nil)
        #expect(ComposerPasteboard.content(of: board, for: .drop) == nil)
        board.releaseGlobally()
    }

    @Test func pasteOrderIsFilesThenTextThenImage() {
        let png = NSPasteboard.PasteboardType.png
        let tiff = NSPasteboard.PasteboardType.tiff
        #expect(ComposerPasteboard.imageTypes(among: [png, tiff], text: nil, for: .paste) == [png, tiff])
        #expect(ComposerPasteboard.imageTypes(among: [.html, .string, tiff], text: "A1", for: .paste).isEmpty)
        #expect(ComposerPasteboard.imageTypes(among: [.html, .string, tiff], text: "A1", for: .drop) == [tiff])
        #expect(ComposerPasteboard.imageTypes(among: [.string], text: "A1", for: .paste).isEmpty)
        let url = "https://example.com/a.png"
        #expect(ComposerPasteboard.imageTypes(among: [png, .URL, .string], text: url, for: .paste) == [png])
        #expect(ComposerPasteboard.imageTypes(among: [.string], text: url, for: .paste).isEmpty)
        for text in ["file:///Users/me/a.png", "\tHTTP://example.com\n"] {
            #expect(ComposerPasteboard.imageTypes(among: [png, .string], text: text, for: .paste) == [png], "\(text)")
        }
        for text in ["https://example.com a cat", "ftp://example.com/a.png", "example.com/a.png", "https://", ""] {
            #expect(ComposerPasteboard.imageTypes(among: [png, .string], text: text, for: .paste).isEmpty, "\(text)")
        }
    }

    // MARK: - Text height

    @Test func textGrowsFromOneLineToEightThenStops() {
        let one = ComposerTextView.height(for: "", width: 400)
        #expect(one == ComposerTextView.height(for: "a", width: 400))
        let two = ComposerTextView.height(for: "a\nb", width: 400)
        #expect(two > one)
        #expect(ComposerTextView.height(for: "a\n", width: 400) == two)
        let eight = ComposerTextView.height(for: Array(repeating: "line", count: 8).joined(separator: "\n"),
                                            width: 400)
        let twenty = ComposerTextView.height(for: Array(repeating: "line", count: 20).joined(separator: "\n"),
                                             width: 400)
        #expect(eight > two)
        #expect(twenty == eight)
        #expect(ComposerTextView.height(for: String(repeating: "word ", count: 400), width: 400) == eight)
    }
}
