import AppKit
import Foundation
import ShuttleCore
import UniformTypeIdentifiers

@MainActor
public final class ComposerDrafts {
    private var drafts: [String: ComposerDraft] = [:]

    public init() {}

    public func draft(for key: String) -> ComposerDraft {
        if let draft = drafts[key] { return draft }
        let draft = ComposerDraft()
        drafts[key] = draft
        return draft
    }

    public func discard(_ key: String) {
        drafts[key] = nil
    }

    /// Hands a draft to another key, replacing any draft there.
    public func move(from key: String, to newKey: String) {
        guard key != newKey, let draft = drafts.removeValue(forKey: key) else { return }
        drafts[newKey] = draft
    }
}

@MainActor @Observable
public final class ComposerDraft {
    public var text = ""
    public private(set) var attachments: [Attachment] = []
    /// Why something could not be attached or sent; clears itself.
    public private(set) var notice: String?
    public internal(set) var pendingIntakes = 0
    public internal(set) var isSending = false

    @ObservationIgnored private let noticeDuration: Duration
    @ObservationIgnored private var noticeGeneration = 0

    public init(noticeDuration: Duration = .seconds(4)) {
        self.noticeDuration = noticeDuration
    }

    public var isEmpty: Bool {
        attachments.isEmpty && text.allSatisfy(\.isWhitespace)
    }

    /// Puts `/name ` first, replacing a command already there.
    public func insert(_ command: SlashCommand) {
        var rest = Substring(text)
        if rest.hasPrefix("/") { rest = rest.drop { !$0.isWhitespace } }
        let tail = rest.drop(while: \.isWhitespace)
        text = "/\(command.name) " + tail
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
