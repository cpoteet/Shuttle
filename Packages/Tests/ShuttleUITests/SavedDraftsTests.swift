import Foundation
import ShuttleCore
import Testing
@testable import ShuttleUI

@MainActor
final class SavedDraftsTests {
    private let root = FileManager.default.temporaryDirectory
        .appending(path: "shuttle-saved-drafts-\(UUID().uuidString)", directoryHint: .isDirectory)
    private var now = Date(timeIntervalSince1970: 1_800_000_000)
    private var places: [String: StartPlace] = [:]
    private let place = StartPlace(projectID: UUID(), engine: EngineID(rawValue: "a"))

    private var file: URL { root.appending(path: "drafts.json") }
    private var intake: AttachmentIntake {
        AttachmentIntake(store: root.appending(path: "Attachments", directoryHint: .isDirectory))
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    private func launch(saveDelay: Duration = .seconds(3600)) -> ComposerDrafts {
        ComposerDrafts(file: file, intake: intake, saveDelay: saveDelay, now: { [unowned self] in now },
                       startPlace: { [unowned self] in places[$0] })
    }

    private func attachment(_ name: String, fileURL: URL? = nil, data: Data? = nil) -> ShuttleCore.Attachment {
        ShuttleCore.Attachment(kind: .image, name: name, mediaType: "image/png", fileURL: fileURL, data: data)
    }

    // MARK: - Quit and reopen

    @Test func unsentTextComesBackInItsSession() {
        let drafts = launch()
        drafts.draft(for: "a").text = "half a thought"
        drafts.draft(for: "b").text = "another\nwith two lines"
        drafts.saveNow()

        let reopened = launch()
        #expect(reopened.draft(for: "a").text == "half a thought")
        #expect(reopened.draft(for: "b").text == "another\nwith two lines")
        #expect(reopened.draft(for: "c").isEmpty)
    }

    @Test func aRestoredCommandOpensNoList() {
        let drafts = launch()
        drafts.draft(for: "a").text = "/comp"
        drafts.saveNow()
        let draft = launch().draft(for: "a")
        #expect(draft.openToken == nil)
        #expect(draft.selection == NSRange(location: 5, length: 0))
    }

    @Test func typingIsSavedWithoutAQuit() async throws {
        let drafts = launch(saveDelay: .milliseconds(20))
        drafts.draft(for: "a").typed("typed", selection: NSRange(location: 5, length: 0))
        for _ in 0..<200 where !FileManager.default.fileExists(atPath: file.path) {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(launch().draft(for: "a").text == "typed")
    }

    @Test func movingTheCursorSavesNothing() {
        let drafts = launch()
        let draft = drafts.draft(for: "a")
        draft.text = "typed"
        drafts.saveNow()
        #expect(!drafts.hasUnsavedChanges)
        draft.typed("typed", selection: NSRange(location: 0, length: 0))
        draft.show("a notice")
        #expect(!drafts.hasUnsavedChanges)
    }

    @Test func aSentMessageStaysGone() {
        let drafts = launch()
        drafts.draft(for: "a").text = "send me"
        drafts.saveNow()
        drafts.draft(for: "a").consume(text: "send me", attachmentIDs: [])
        drafts.saveNow()
        #expect(launch().draft(for: "a").isEmpty)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func aDiscardedDraftStaysGone() {
        let drafts = launch()
        drafts.draft(for: "a").text = "in a session that gets deleted"
        drafts.saveNow()
        drafts.discard("a")
        drafts.saveNow()
        #expect(launch().draft(for: "a").isEmpty)
    }

    @Test func aMovedDraftComesBackUnderItsNewSession() {
        let drafts = launch()
        drafts.draft(for: "a").text = "moved"
        drafts.saveNow()
        drafts.move(from: "a", to: "b")
        drafts.saveNow()
        let reopened = launch()
        #expect(reopened.draft(for: "a").isEmpty)
        #expect(reopened.draft(for: "b").text == "moved")
    }

    @Test func anEditOfAnEarlierMessageIsNotSaved() {
        let drafts = launch()
        drafts.edit(for: "a").begin(UserMessage(id: UUID(), text: "sent before", attachments: []))
        drafts.edit(for: "a").draft.text = "sent before, edited"
        drafts.saveNow()
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func aFileThatCantBeReadIsSetAside() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: file)
        let drafts = launch()
        #expect(drafts.draft(for: "a").isEmpty)
        #expect(FileManager.default.fileExists(atPath: file.path + ".unreadable"))
    }

    // MARK: - Age

    @Test func aDraftIsDroppedAfterThirtyDaysWithoutAChange() {
        let day: TimeInterval = 86400
        let drafts = launch()
        drafts.draft(for: "old").text = "old"
        now += 20 * day
        drafts.draft(for: "newer").text = "newer"
        drafts.saveNow()

        now += 9 * day
        let reopened = launch()
        #expect(reopened.draft(for: "old").text == "old")
        reopened.draft(for: "newest").text = "a save doesn't make the others younger"
        reopened.saveNow()

        now += 2 * day
        let later = launch()
        #expect(later.draft(for: "old").isEmpty)
        #expect(later.draft(for: "newer").text == "newer")
    }

    // MARK: - Sessions that never had a message

    @Test func theLatestUnsentStartComesBackOnce() {
        places = ["a": place, "b": StartPlace(projectID: nil, engine: place.engine)]
        let drafts = launch()
        drafts.draft(for: "b").text = "first"
        now += 60
        drafts.draft(for: "a").text = "latest"
        now += 60
        drafts.draft(for: "saved").text = "in a session with messages"
        drafts.saveNow()

        places = [:]
        let reopened = launch()
        #expect(reopened.start == place)
        reopened.openedStart(as: "new")
        #expect(reopened.start == nil)
        #expect(reopened.draft(for: "new").text == "latest")
        #expect(reopened.draft(for: "a").isEmpty && reopened.draft(for: "b").isEmpty)
        #expect(reopened.draft(for: "saved").text == "in a session with messages")
    }

    @Test func aStartNobodyOpenedYetIsKept() {
        places = ["a": place]
        let drafts = launch()
        drafts.draft(for: "a").text = "waiting"
        drafts.saveNow()

        places = [:]
        let reopened = launch()
        reopened.draft(for: "other").text = "typed after a clicked notification"
        reopened.saveNow()
        #expect(launch().start == place)
    }

    // MARK: - Attachments

    @Test func attachmentsComeBackInOrder() throws {
        let kept = [attachment("one.png", fileURL: root.appending(path: "one.png")),
                    ShuttleCore.Attachment(kind: .file, name: "notes é.md", mediaType: nil,
                               fileURL: root.appending(path: "notes é.md"), data: nil)]
        let drafts = launch()
        drafts.draft(for: "a").append(kept)
        drafts.saveNow()
        let restored = launch().draft(for: "a")
        #expect(restored.attachments.map(\.id) == kept.map(\.id))
        #expect(restored.attachments.map(\.kind) == kept.map(\.kind))
        #expect(restored.attachments.map(\.name) == kept.map(\.name))
        #expect(restored.attachments.map(\.mediaType) == kept.map(\.mediaType))
        #expect(restored.attachments.map(\.fileURL?.path) == kept.map(\.fileURL?.path))
    }

    @Test func inlineBytesComeBackFromAFile() throws {
        let drafts = launch()
        drafts.draft(for: "a").fill(with: UserMessage(id: UUID(), text: "again",
                                                      attachments: [attachment("image", data: Data([1, 2, 3]))]))
        drafts.saveNow()
        let restored = try #require(launch().draft(for: "a").attachments.first)
        #expect(try Data(contentsOf: #require(restored.fileURL)) == Data([1, 2, 3]))
        let saved = try String(contentsOf: file, encoding: .utf8)
        #expect(!saved.contains(Data([1, 2, 3]).base64EncodedString()))
    }

    @Test func removingAnAttachmentIsSaved() {
        let picture = attachment("one.png", fileURL: root.appending(path: "one.png"))
        let drafts = launch()
        drafts.draft(for: "a").append([picture])
        drafts.saveNow()
        drafts.draft(for: "a").remove(picture.id)
        #expect(drafts.hasUnsavedChanges)
        drafts.saveNow()
        #expect(launch().draft(for: "a").isEmpty)
    }

    @Test func filesOfRestoredDraftsAreInUse() {
        places = ["old start": place, "start": place]
        func picture(_ name: String) -> ShuttleCore.Attachment { attachment(name, fileURL: root.appending(path: name)) }
        let drafts = launch()
        drafts.draft(for: "old start").append([picture("dropped.png")])
        now += 60
        drafts.draft(for: "start").append([picture("start.png")])
        drafts.draft(for: "a").append([picture("a.png")])
        drafts.saveNow()
        #expect(Set(launch().filesInUse.map(\.lastPathComponent)) == ["start.png", "a.png"])
    }
}
