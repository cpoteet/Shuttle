import Foundation
import ShuttleCore

// See docs/notes/implementation-notes.md#checklist-store
enum ClaudeChecklistStore {
    /// nil when the session has no store folder under `root`.
    static func read(sessionID: String, root: URL) -> Checklist? {
        guard UUID(uuidString: sessionID) != nil else { return nil }
        let folder = root.appendingPathComponent(sessionID, isDirectory: true)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue,
              let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return nil }

        var updatedAt: Date?
        var entries: [(order: Int?, stem: String, item: ChecklistItem)] = []
        for name in names where name.hasSuffix(".json") || name == ".highwatermark" {
            let file = folder.appendingPathComponent(name)
            if let modified = modificationDate(of: file), modified > (updatedAt ?? .distantPast) {
                updatedAt = modified
            }
            guard name.hasSuffix(".json"), !name.hasPrefix(".") else { continue }
            let stem = String(name.dropLast(".json".count))
            guard let data = try? Data(contentsOf: file),
                  let task = try? JSONDecoder().decode(StoredTask.self, from: data) else { continue }
            entries.append((Int(stem), stem, task.item(fallbackID: stem)))
        }
        entries.sort { lhs, rhs in
            switch (lhs.order, rhs.order) {
            case let (left?, right?): left != right ? left < right : lhs.stem < rhs.stem
            case (.some, nil): true
            case (nil, .some): false
            case (nil, nil): lhs.stem < rhs.stem
            }
        }
        return Checklist(items: entries.map(\.item), updatedAt: updatedAt)
    }

    private static func modificationDate(of file: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
    }

    /// One `<id>.json` file; every field is optional, so an odd value never drops the task.
    private struct StoredTask: Decodable {
        let id: String?
        let subject: String?
        let activeForm: String?
        let owner: String?
        let status: String?
        let blockedBy: [String]

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = container.lenient(String.self, forKey: .id)
            subject = container.lenient(String.self, forKey: .subject)
            activeForm = container.lenient(String.self, forKey: .activeForm)
            owner = container.lenient(String.self, forKey: .owner)
            status = container.lenient(String.self, forKey: .status)
            blockedBy = container.lossyArray(of: String.self, forKey: .blockedBy)?.elements ?? []
        }

        enum CodingKeys: String, CodingKey { case id, subject, activeForm, owner, status, blockedBy }

        func item(fallbackID: String) -> ChecklistItem {
            let status: ChecklistStatus = switch self.status {
            case nil, "pending": .pending
            case "in_progress": .active
            case "completed": .done
            case let other?: .other(other)
            }
            return ChecklistItem(id: id.flatMap { $0.isEmpty ? nil : $0 } ?? fallbackID, title: subject ?? "",
                                 activeTitle: activeForm.flatMap { $0.isEmpty ? nil : $0 }, status: status,
                                 owner: owner.flatMap { $0.isEmpty ? nil : $0 }, blockedBy: blockedBy)
        }
    }
}
