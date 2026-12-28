import Foundation
import ShuttleCore

nonisolated struct SavedDraft: Sendable {
    let text: String
    let attachments: [Attachment]
    let changedAt: Date
    /// Set when its session had no message, so that it won't be there at the next launch.
    let start: StartPlace?
}

// See docs/notes/implementation-notes.md#saved-drafts
nonisolated final class DraftStore: Sendable {
    static let maxAge: TimeInterval = 30 * 86400

    private struct Entry: Codable {
        let text: String
        let attachments: [File]
        let changedAt: Date
        let start: StartPlace?
    }

    private struct File: Codable {
        let id: UUID
        let kind: Attachment.Kind
        let name: String
        let mediaType: String?
        let path: String
    }

    private let file: URL
    private let intake: AttachmentIntake
    private let queue = DispatchQueue(label: "Shuttle.DraftStore")

    init(file: URL, intake: AttachmentIntake) {
        self.file = file
        self.intake = intake
    }

    /// By session id, without those too old at `now` and with only the latest of those that had no message.
    func load(now: Date) -> [String: SavedDraft] {
        guard let data = try? Data(contentsOf: file) else { return [:] }
        guard let entries = try? JSONDecoder().decode([String: Entry].self, from: data) else {
            let setAside = file.deletingLastPathComponent().appending(path: file.lastPathComponent + ".unreadable")
            _ = try? FileManager.default.replaceItemAt(setAside, withItemAt: file)
            return [:]
        }
        let recent = entries.filter { now.timeIntervalSince($0.value.changedAt) <= Self.maxAge }
        let latestStart = recent.filter { $0.value.start != nil }.max { $0.value.changedAt < $1.value.changedAt }?.key
        return recent.filter { $0.value.start == nil || $0.key == latestStart }.mapValues { entry in
            SavedDraft(text: entry.text, attachments: entry.attachments.map {
                Attachment(id: $0.id, kind: $0.kind, name: $0.name, mediaType: $0.mediaType,
                           fileURL: URL(fileURLWithPath: $0.path), data: nil)
            }, changedAt: entry.changedAt, start: entry.start)
        }
    }

    func save(_ drafts: [String: SavedDraft]) {
        queue.async { self.write(drafts) }
    }

    /// Returns once it is on disk.
    func saveNow(_ drafts: [String: SavedDraft]) {
        queue.sync { write(drafts) }
    }

    private func write(_ drafts: [String: SavedDraft]) {
        guard !drafts.isEmpty else {
            try? FileManager.default.removeItem(at: file)
            return
        }
        let entries = drafts.mapValues { draft in
            Entry(text: draft.text, attachments: draft.attachments.compactMap { attachment in
                intake.storedFile(of: attachment).map {
                    File(id: attachment.id, kind: attachment.kind, name: attachment.name,
                         mediaType: attachment.mediaType, path: $0.path)
                }
            }, changedAt: draft.changedAt, start: draft.start)
        }
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }
}
