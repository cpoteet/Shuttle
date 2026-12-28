import AppKit
import Foundation
import ShuttleCore
import UniformTypeIdentifiers

@MainActor
public final class ComposerDrafts {
    private var drafts: [String: ComposerDraft] = [:]
    private var edits: [String: MessageEdit] = [:]

    // See docs/notes/implementation-notes.md#saved-drafts
    private let store: DraftStore?
    private let saveDelay: Duration
    private let now: () -> Date
    private let startPlace: (String) -> StartPlace?
    private var waitingStart: (key: String, place: StartPlace, draft: ComposerDraft)?
    private var nextSave: Task<Void, Never>?
    private(set) var hasUnsavedChanges = false

    /// Kept in memory only.
    public init() {
        store = nil
        saveDelay = .zero
        now = { Date() }
        startPlace = { _ in nil }
    }

    /// `startPlace` tells where a session is that has no message yet.
    public init(file: URL, intake: AttachmentIntake, saveDelay: Duration = .seconds(2),
                now: @escaping () -> Date = { Date() }, startPlace: @escaping (String) -> StartPlace?) {
        let store = DraftStore(file: file, intake: intake)
        self.store = store
        self.saveDelay = saveDelay
        self.now = now
        self.startPlace = startPlace
        for (key, saved) in store.load(now: now()) {
            let draft = ComposerDraft(saved)
            follow(draft)
            if let place = saved.start { waitingStart = (key, place, draft) } else { drafts[key] = draft }
        }
    }

    public func draft(for key: String) -> ComposerDraft {
        if let draft = drafts[key] { return draft }
        let draft = ComposerDraft()
        follow(draft)
        drafts[key] = draft
        return draft
    }

    // MARK: - Saving

    /// Where to open the start page for a draft whose session is gone since the last launch.
    public var start: StartPlace? { waitingStart?.place }

    /// Gives that draft to the session opened for it.
    public func openedStart(as key: String) {
        guard let waiting = waitingStart else { return }
        waitingStart = nil
        drafts[key] = waiting.draft
        noteChange()
    }

    public var filesInUse: [URL] {
        (Array(drafts.values) + [waitingStart?.draft].compactMap(\.self))
            .flatMap(\.attachments).compactMap(\.fileURL)
    }

    /// Returns once every draft is on disk.
    public func saveNow() {
        store?.saveNow(takeChanges())
    }

    private func follow(_ draft: ComposerDraft) {
        guard store != nil else { return }
        draft.onChange = { [weak self, weak draft] in
            guard let self else { return }
            draft?.changedAt = now()
            noteChange()
        }
    }

    private func noteChange() {
        guard let store else { return }
        hasUnsavedChanges = true
        guard nextSave == nil else { return }
        nextSave = Task { [weak self, saveDelay] in
            try? await Task.sleep(for: saveDelay)
            guard !Task.isCancelled, let self else { return }
            store.save(takeChanges())
        }
    }

    private func takeChanges() -> [String: SavedDraft] {
        nextSave?.cancel()
        nextSave = nil
        hasUnsavedChanges = false
        var saved: [String: SavedDraft] = [:]
        for (key, draft) in drafts where !draft.isEmpty { saved[key] = draft.saved(start: startPlace(key)) }
        if let waitingStart { saved[waitingStart.key] = waitingStart.draft.saved(start: waitingStart.place) }
        return saved
    }

    // MARK: - Sessions

    /// The session's edit of an earlier message; when it closes, the message box takes the focus.
    public func edit(for key: String) -> MessageEdit {
        if let edit = edits[key] { return edit }
        let edit = MessageEdit()
        edit.onClose = { [weak self] in self?.draft(for: key).takeFocus() }
        edits[key] = edit
        return edit
    }

    /// Puts the message a fork was made before in its message box.
    public func fill(_ fork: (ref: SessionRef, message: UserMessage?)) {
        if let message = fork.message { draft(for: fork.ref.sessionID).fill(with: message) }
    }

    public func discard(_ key: String) {
        if drafts.removeValue(forKey: key) != nil { noteChange() }
        edits[key] = nil
    }

    /// Hands a draft to another key, replacing any draft there.
    public func move(from key: String, to newKey: String) {
        guard key != newKey, let draft = drafts.removeValue(forKey: key) else { return }
        drafts[newKey] = draft
        noteChange()
    }
}

@MainActor @Observable
public final class ComposerDraft {
    /// Setting it puts the cursor at the end; the text view reports what is typed with `typed(_:selection:)`.
    public var text: String {
        get { content }
        set { replaceContent(with: newValue, selection: NSRange(location: newValue.utf16.count, length: 0)) }
    }
    /// In UTF-16 offsets, as the text view counts.
    public private(set) var selection = NSRange(location: 0, length: 0)
    public private(set) var attachments: [Attachment] = [] { didSet { onChange?() } }
    /// Why something could not be attached or sent; clears itself.
    public private(set) var notice: String?
    public internal(set) var pendingIntakes = 0
    public internal(set) var isSending = false
    /// Grows when something outside the message box wants the focus there.
    private(set) var focusRequests = 0

    private var content = ""
    /// Whether the text view changed the text last, and the cursor hasn't moved since.
    private var isTyping = false
    /// Where the words start whose command list Escape closed.
    private var closedSlashes: Set<Int> = []

    /// Runs when the text or the attachments changed.
    @ObservationIgnored fileprivate var onChange: (() -> Void)?
    @ObservationIgnored fileprivate var changedAt = Date()

    @ObservationIgnored private let noticeDuration: Duration
    @ObservationIgnored private var noticeGeneration = 0

    public init(noticeDuration: Duration = .seconds(4)) {
        self.noticeDuration = noticeDuration
    }

    fileprivate convenience init(_ saved: SavedDraft) {
        self.init()
        text = saved.text
        attachments = saved.attachments
        changedAt = saved.changedAt
    }

    fileprivate func saved(start: StartPlace?) -> SavedDraft {
        SavedDraft(text: text, attachments: attachments, changedAt: changedAt, start: start)
    }

    public var isEmpty: Bool {
        attachments.isEmpty && text.allSatisfy(\.isWhitespace)
    }

    /// Nothing would be lost with it.
    public var isUntouched: Bool { isEmpty && pendingIntakes == 0 && !isSending }

    // MARK: - Text

    func typed(_ text: String, selection: NSRange) {
        if text != content {
            replaceContent(with: text, selection: selection)
            isTyping = true
        } else if selection != self.selection {
            self.selection = selection
            isTyping = false
        }
    }

    private func replaceContent(with text: String, selection: NSRange) {
        if !closedSlashes.isEmpty {
            let edit = TextEdit(typingOver: self.selection, from: content, to: text)
                ?? TextEdit(from: content, to: text)
            closedSlashes = Set(closedSlashes.compactMap(edit.moved))
        }
        content = text
        self.selection = selection
        isTyping = false
        onChange?()
    }

    /// The "/word" the command list is for. See docs/notes/implementation-notes.md#composer
    var openToken: SlashToken? {
        guard isTyping, let token = SlashToken.at(selection, in: content),
              !closedSlashes.contains(token.range.location) else { return nil }
        return token
    }

    func closeListUntilTyping() {
        if isTyping { isTyping = false }
    }

    func closeList(for token: SlashToken) {
        closedSlashes.insert(token.range.location)
    }

    func complete(_ token: SlashToken, with command: SlashCommand) {
        let endsTheText = NSMaxRange(token.range) == content.utf16.count
        replace(token.range, with: "/" + command.name + (endsTheText ? " " : ""))
    }

    /// A skill or plugin command goes to the cursor, any other in front, where it replaces a command.
    public func insert(_ command: SlashCommand) {
        guard command.isMentionable else {
            var rest = Substring(text)
            if rest.hasPrefix("/") { rest = rest.drop { !$0.isWhitespace } }
            text = "/\(command.name) " + rest.drop(while: \.isWhitespace)
            return
        }
        if let token = SlashToken.at(selection, in: content),
           !SlashCompletion.matches(for: token, in: [command]).isEmpty {
            complete(token, with: command)
        } else {
            insert(text: "/" + command.name)
        }
        if selection.location == content.utf16.count, content.last?.isWhitespace == false { text += " " }
    }

    /// At the cursor, spaced from its neighbors.
    public func insert(text: String) {
        replace(selection, with: text)
    }

    /// After what is there already; the message box then takes the focus.
    public func append(paragraph: String) {
        let kept = text.trimmingCharacters(in: .whitespacesAndNewlines)
        text = kept.isEmpty ? paragraph : kept + "\n\n" + paragraph
        focusRequests += 1
    }

    func takeFocus() { focusRequests += 1 }

    /// A message to send again, in place of what is there.
    public func fill(with message: UserMessage) {
        text = message.text
        attachments = message.attachments
        focusRequests += 1
    }

    /// The folder's path at the end of the selection, which stays; the message box then takes the focus.
    public func insert(folder: URL) {
        replace(NSRange(location: NSMaxRange(selection), length: 0), with: FolderMenuItems.absolutePath(folder))
        focusRequests += 1
    }

    private func replace(_ range: NSRange, with text: String) {
        guard let range = Range(range, in: content) else { return }
        var text = text
        if let before = content[..<range.lowerBound].last, !before.isWhitespace { text = " " + text }
        let cursor = content[..<range.lowerBound].utf16.count + text.utf16.count
        if let after = content[range.upperBound...].first, !SkillMentions.endsAName(after) { text += " " }
        replaceContent(with: content.replacingCharacters(in: range, with: text),
                       selection: NSRange(location: cursor, length: 0))
    }

    public func remove(_ id: UUID) {
        attachments.removeAll { $0.id == id }
    }

    // MARK: - Intake

    public func add(fileURLs: [URL], intake: AttachmentIntake, onExtraFolder: (URL) -> Void) async {
        guard !fileURLs.isEmpty else { return }
        pendingIntakes += 1
        let outcomes = await Task.detached { fileURLs.map { intake.intake(fileURL: $0) } }.value
        pendingIntakes -= 1
        apply(outcomes, onExtraFolder: onExtraFolder)
    }

    public func add(imageData: Data, typeIdentifier: String, intake: AttachmentIntake) async {
        pendingIntakes += 1
        let outcome = await Task.detached { intake.intake(imageData: imageData, typeIdentifier: typeIdentifier) }.value
        pendingIntakes -= 1
        apply([outcome]) { _ in }
    }

    /// false when the text view should paste or drop the pasteboard's text itself.
    public func paste(from pasteboard: NSPasteboard, intake: AttachmentIntake,
                      onExtraFolder: @escaping (URL) -> Void) -> Bool {
        take(pasteboard, for: .paste, intake: intake, onExtraFolder: onExtraFolder)
    }

    func take(_ pasteboard: NSPasteboard, for use: ComposerPasteboard.Use, intake: AttachmentIntake,
              onExtraFolder: @escaping (URL) -> Void) -> Bool {
        switch ComposerPasteboard.content(of: pasteboard, for: use) {
        case .files(let urls):
            Task { await add(fileURLs: urls, intake: intake, onExtraFolder: onExtraFolder) }
        case .image(let data, let typeIdentifier):
            Task { await add(imageData: data, typeIdentifier: typeIdentifier, intake: intake) }
        case nil:
            return false
        }
        return true
    }

    private func apply(_ outcomes: [AttachmentIntake.Outcome], onExtraFolder: (URL) -> Void) {
        var refusals: [String] = []
        for outcome in outcomes {
            switch outcome {
            case .attachment(let attachment): attachments.append(attachment)
            case .extraFolder(let folder): onExtraFolder(folder)
            case .refused(let message): refusals.append(message)
            }
        }
        if !refusals.isEmpty { show(refusals.joined(separator: " ")) }
    }

    // MARK: - Send

    func append(_ attachments: [Attachment]) {
        self.attachments.append(contentsOf: attachments)
    }

    /// After a send: drops what was sent, keeping anything added or typed meanwhile.
    func consume(text sent: String, attachmentIDs: Set<UUID>) {
        if text.trimmingCharacters(in: .whitespacesAndNewlines) == sent { text = "" }
        attachments.removeAll { attachmentIDs.contains($0.id) }
    }

    public func show(_ message: String) {
        notice = message
        noticeGeneration += 1
        let generation = noticeGeneration
        let duration = noticeDuration
        Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard let self, noticeGeneration == generation else { return }
            notice = nil
        }
    }
}

nonisolated enum ComposerPasteboard {
    enum Content: Equatable {
        case files([URL])
        case image(Data, typeIdentifier: String)
    }

    enum Use {
        case paste
        case drop
    }

    /// File URLs first: a file copied in Finder also carries its icon as an image.
    static func content(of pasteboard: NSPasteboard, for use: Use) -> Content? {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL], !urls.isEmpty {
            return .files(urls)
        }
        let types = pasteboard.types ?? []
        let text = use == .paste && types.contains(.string) ? pasteboard.string(forType: .string) : nil
        for type in imageTypes(among: types, text: text, for: use) {
            guard let data = pasteboard.data(forType: type) else { continue }
            return .image(data, typeIdentifier: type.rawValue)
        }
        return nil
    }

    // See docs/notes/implementation-notes.md#composer
    static func imageTypes(among types: [NSPasteboard.PasteboardType], text: String?,
                           for use: Use) -> [NSPasteboard.PasteboardType] {
        if use == .paste, types.contains(.string), !(text.map(isLoneURL) ?? false) { return [] }
        return types.filter { UTType($0.rawValue)?.conforms(to: .image) == true }
    }

    static func isLoneURL(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.contains(where: \.isWhitespace), let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased() else { return false }
        switch scheme {
        case "http", "https": return url.host?.isEmpty == false
        case "file": return !url.path.isEmpty
        default: return false
        }
    }
}
