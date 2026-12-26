import AppKit
import Foundation
import ShuttleCore
import Testing
import UniformTypeIdentifiers
@testable import ShuttleUI

@MainActor
struct ComposerDraftTests {
    private static func command(_ name: String, hint: String? = nil,
                                group: ShuttleCore.CommandGroup? = nil) -> SlashCommand {
        SlashCommand(name: name, summary: name, argumentHint: hint, aliases: [], isAvailable: true, group: group)
    }

    private static let skill = command("review-helper", group: .skill)

    private static func draft(_ marked: String) -> ComposerDraft {
        let draft = ComposerDraft()
        let marked = MarkedText(marked)
        draft.typed(marked.text, selection: marked.selection)
        return draft
    }

    /// The draft's text with "|" at the cursor.
    private static func marked(_ draft: ComposerDraft) -> String {
        (draft.text as NSString).replacingCharacters(in: draft.selection, with: "|")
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

    // MARK: - At the cursor

    @Test func settingTheTextPutsTheCursorAtItsEnd() {
        let draft = Self.draft("one| two")
        #expect(Self.marked(draft) == "one| two")
        draft.text = "👩‍💻 three"
        #expect(Self.marked(draft) == "👩‍💻 three|")
    }

    @Test(arguments: [
        ("a /re| b", "a /review-helper| b"),
        ("a /re|view b", "a /review-helper| view b"),
        ("a /re|, b", "a /review-helper|, b"),
        ("a /re|", "a /review-helper |"),
        ("/re|", "/review-helper |"),
        ("/re| b", "/review-helper| b"),
        ("👩‍💻 é\n/re|\nb", "👩‍💻 é\n/review-helper|\nb"),
    ])
    func completingLeavesTheRestAlone(before: String, after: String) throws {
        let draft = Self.draft(before)
        draft.complete(try #require(draft.openToken), with: Self.skill)
        #expect(Self.marked(draft) == after)
        #expect(draft.openToken == nil)
    }

    @Test func aHintLeavesRoomForItsArgumentAtTheEnd() throws {
        let hinted = Self.command("compact", hint: "[instructions]")
        for (before, after) in [("/co|", "/compact |"), ("/co| on tests", "/compact| on tests")] {
            let draft = Self.draft(before)
            draft.complete(try #require(draft.openToken), with: hinted)
            #expect(Self.marked(draft) == after)
        }
    }

    @Test(arguments: [
        ("fix | now", "fix /review-helper| now"),
        ("fix| now", "fix /review-helper| now"),
        ("fix |now", "fix /review-helper| now"),
        ("fix it|", "fix it /review-helper |"),
        ("|", "/review-helper |"),
        ("fix /re| now", "fix /review-helper| now"),
        ("fix /re|", "fix /review-helper |"),
        ("see /Users/chris|", "see /Users/chris /review-helper |"),
    ])
    func plusMenuInsertsASkillAtTheCursor(before: String, after: String) {
        let draft = Self.draft(before)
        draft.insert(Self.skill)
        #expect(Self.marked(draft) == after)
        #expect(draft.openToken == nil)
    }

    @Test func plusMenuPutsACommandInFront() {
        let draft = Self.draft("focus| on tests")
        draft.insert(Self.command("compact", group: .command))
        #expect(Self.marked(draft) == "/compact focus on tests|")
    }

    @Test func insertedTextIsSpacedFromItsNeighbors() {
        for (before, after) in [("|", "/tmp/a|"), ("see|this", "see /tmp/a| this"), ("see |.", "see /tmp/a|."),
                                ("see |that| now", "see /tmp/a| now")] {
            let draft = Self.draft(before)
            draft.insert(text: "/tmp/a")
            #expect(Self.marked(draft) == after)
            #expect(draft.openToken == nil)
        }
    }

    @Test func aFolderPathGoesInAtTheCursor() {
        let folder = URL(fileURLWithPath: "/Users/someone/My Notes/../Trip plans/", isDirectory: true)
        for (before, after) in [("|", "/Users/someone/Trip plans|"),
                                ("Save it in |", "Save it in /Users/someone/Trip plans|"),
                                ("in|please", "in /Users/someone/Trip plans| please"),
                                ("in | please", "in /Users/someone/Trip plans| please")] {
            let draft = Self.draft(before)
            draft.insert(folder: folder)
            #expect(Self.marked(draft) == after)
            #expect(draft.openToken == nil)
        }
    }

    @Test func aFolderPathNeverReplacesSelectedText() {
        for (before, after) in [("Sum up |my notes| today", "Sum up my notes /work/other| today"),
                                ("Sum up |my notes|", "Sum up my notes /work/other|"),
                                ("|Sum up |my notes", "Sum up /work/other| my notes"),
                                ("|Sum up my notes|", "Sum up my notes /work/other|"),
                                ("|né 👩‍👩‍👧|, too", "né 👩‍👩‍👧 /work/other|, too")] {
            let draft = Self.draft(before)
            draft.insert(folder: URL(fileURLWithPath: "/work/other", isDirectory: true))
            #expect(Self.marked(draft) == after)
            #expect(draft.selection.length == 0)
        }
    }

    @Test(arguments: [ComposerPasteboard.Use.paste, .drop]) func pastedAndDroppedFoldersKeepSelectedText(
        use: ComposerPasteboard.Use) async throws {
        try await Self.withFolder { root, intake in
            let board = Self.pasteboard { $0.writeObjects([root as NSURL]) }
            defer { board.releaseGlobally() }
            let draft = Self.draft("Sum up |my notes| today")
            let folders = FolderIntake(draft: draft, hasNoFolder: true) { _ in Issue.record("added") }
            #expect(draft.take(board, for: use, intake: intake, onExtraFolder: folders.take))
            for _ in 0..<300 where draft.text == "Sum up my notes today" {
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(draft.text == "Sum up my notes \(FolderMenuItems.absolutePath(root)) today")
        }
    }

    @Test func aFolderChosenAfterTheSessionMovedStillFindsTheDraft() {
        let drafts = ComposerDrafts()
        drafts.draft(for: "a").text = "Look at"
        let whilePanelIsOpen = FolderIntake(draft: drafts.draft(for: "a"), hasNoFolder: true) { _ in
            Issue.record("added")
        }
        drafts.move(from: "a", to: "b")
        whilePanelIsOpen.take(URL(fileURLWithPath: "/work/other", isDirectory: true))
        #expect(drafts.draft(for: "b").text == "Look at /work/other")
        #expect(drafts.draft(for: "a").text.isEmpty)
    }

    @Test(arguments: [true, false]) func withoutAFolderNoneIsAdded(hasNoFolder: Bool) {
        let folder = URL(fileURLWithPath: "/work/other", isDirectory: true)
        let draft = Self.draft("Look at |")
        var added: [URL] = []
        var panels = 0
        let intake = FolderIntake(draft: draft, hasNoFolder: hasNoFolder) { added.append($0) }
        intake.take(folder)
        #expect(added == (hasNoFolder ? [] : [folder]))
        #expect(draft.text == (hasNoFolder ? "Look at /work/other" : "Look at "))
        #expect(draft.notice == nil)
        intake.command { panels += 1 }
        #expect(panels == (hasNoFolder ? 0 : 1))
        #expect(draft.notice
                == (hasNoFolder ? "Adding a folder isn’t available without a project folder." : nil))
    }

    @Test func foldersDroppedTogetherAreSpacedApart() async throws {
        try await Self.withFolder { root, intake in
            let folders = ["one", "two words"].map { root.appendingPathComponent($0, isDirectory: true) }
            for folder in folders {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            }
            let draft = Self.draft("Compare |.")
            await draft.add(fileURLs: folders, intake: intake) { draft.insert(folder: $0) }
            let paths = folders.map(FolderMenuItems.absolutePath)
            #expect(draft.text == "Compare \(paths[0]) \(paths[1]).")
            #expect(draft.attachments.isEmpty)
        }
    }

    @Test func aFolderPastedElsewhereInTheWindowGoesToTheCursor() async throws {
        try await Self.withFolder { root, intake in
            let board = Self.pasteboard { $0.writeObjects([root as NSURL]) }
            defer { board.releaseGlobally() }
            let fallback = ComposerPasteFallback(pasteboard: board)
            let draft = Self.draft("Look at| today")
            fallback.target = { ComposerPasteTarget(draft: draft, intake: intake) { draft.insert(folder: $0) } }
            fallback.paste(nil)
            for _ in 0..<300 where draft.text == "Look at today" {
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(draft.text == "Look at \(FolderMenuItems.absolutePath(root)) today")
        }
    }

    // MARK: - When the list is open

    @Test func onlyTypingOpensTheList() {
        let draft = ComposerDraft()
        for _ in 0..<2 {
            draft.text = "fix /re"
            #expect(draft.openToken == nil)
        }
        draft.typed("fix /rev", selection: NSRange(location: 8, length: 0))
        #expect(draft.openToken?.query == "rev")
        draft.text = draft.text
        #expect(draft.openToken == nil)
    }

    @Test func movingTheCursorIntoAWordOpensNothing() {
        let draft = Self.draft("use /review-helper on it|")
        for location in [18, 10, 5] {
            draft.typed(draft.text, selection: NSRange(location: location, length: 0))
            #expect(draft.openToken == nil)
        }
        draft.typed("use /xreview-helper on it", selection: NSRange(location: 6, length: 0))
        #expect(draft.openToken?.query == "x")
    }

    @Test func aClosedWordStaysClosedWhileTheTextMoves() throws {
        let draft = Self.draft("fix /re|")
        draft.closeList(for: try #require(draft.openToken))
        #expect(draft.openToken == nil)
        draft.typed("so fix /re", selection: NSRange(location: 3, length: 0))
        draft.typed("so fix /rev", selection: NSRange(location: 11, length: 0))
        #expect(draft.openToken == nil)
        draft.typed("so fix /rev /", selection: NSRange(location: 13, length: 0))
        #expect(draft.openToken?.range.location == 12)
        draft.typed("so fix ", selection: NSRange(location: 7, length: 0))
        draft.typed("so fix /", selection: NSRange(location: 8, length: 0))
        #expect(draft.openToken != nil)
    }

    @Test func aSlashTypedOverAClosedWordOpensTheList() throws {
        for (before, selected) in [("/re|", NSRange(location: 0, length: 3)),
                                   ("👩‍💻 /re|", NSRange(location: 6, length: 3))] {
            let draft = Self.draft(before)
            draft.closeList(for: try #require(draft.openToken))
            draft.typed(draft.text, selection: selected)
            let text = (draft.text as NSString).replacingCharacters(in: selected, with: "/")
            draft.typed(text, selection: NSRange(location: text.utf16.count, length: 0))
            #expect(draft.openToken?.query == "")
        }
    }

    @Test func typingOverALetterOfAClosedWordKeepsItClosed() throws {
        let draft = Self.draft("fix /re|")
        draft.closeList(for: try #require(draft.openToken))
        draft.typed(draft.text, selection: NSRange(location: 5, length: 2))
        draft.typed("fix /t", selection: NSRange(location: 6, length: 0))
        #expect(draft.openToken == nil)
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
            for _ in 0..<100 where draft.notice != nil { try await Task.sleep(for: .milliseconds(20)) }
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
