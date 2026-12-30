import Foundation

// See docs/notes/implementation-notes.md#saved-task-lists
final class ActivityStore: Sendable {
    private let usageFile: URL
    private let tasksFolder: URL
    private let queue = DispatchQueue(label: "Shuttle.ActivityStore")

    init(storage: URL) {
        usageFile = storage.appending(path: "usage.json")
        tasksFolder = storage.appending(path: "tasks", directoryHint: .isDirectory)
    }

    // MARK: - Plan usage

    /// By engine id; see docs/notes/implementation-notes.md#plan-usage
    func loadUsage() -> [String: PlanUsage] {
        queue.sync {
            guard let data = try? Data(contentsOf: usageFile),
                  let stored = try? JSONDecoder().decode([String: Lenient<StoredUsage>].self, from: data) else {
                return [:]
            }
            return stored.compactMapValues { $0.value?.usage }
        }
    }

    func saveUsage(_ usage: [String: PlanUsage]) {
        let file = usageFile
        queue.async { Self.write(usage, to: file) }
    }

    // MARK: - Task lists

    func tasks(of sessionID: String) async -> [TaskItem] {
        guard let file = tasksFile(of: sessionID) else { return [] }
        return await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: Self.readTasks(file)) }
        }
    }

    /// Blocks until the writes queued before the call are done, then reads.
    func tasksNow(of sessionID: String) -> [TaskItem] {
        guard let file = tasksFile(of: sessionID) else { return [] }
        return queue.sync { Self.readTasks(file) }
    }

    /// Rows that can't be decoded are skipped.
    private static func readTasks(_ file: URL) -> [TaskItem] {
        guard let data = try? Data(contentsOf: file),
              let rows = try? JSONDecoder().decode([Lenient<TaskItem>].self, from: data) else { return [] }
        return rows.compactMap(\.value)
    }

    func saveTasks(_ tasks: [TaskItem], of sessionID: String) {
        guard let file = tasksFile(of: sessionID) else { return }
        queue.async { Self.write(tasks, to: file) }
    }

    func removeTasks(of sessionID: String) {
        guard let file = tasksFile(of: sessionID) else { return }
        queue.async { try? FileManager.default.removeItem(at: file) }
    }

    /// Returns once every write queued before the call is on disk.
    func written() async {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume() }
        }
    }

    /// Blocks until every write queued before the call is on disk.
    func writtenNow() {
        queue.sync {}
    }

    /// The rows a saved list keeps: every running row, then the most recently finished up to `limit` in all.
    static func kept(_ tasks: [TaskItem], limit: Int = 200) -> [TaskItem] {
        guard tasks.count > limit else { return tasks }
        let finished = tasks.indices.filter { tasks[$0].status != .running }
        let room = max(0, limit - (tasks.count - finished.count))
        let newest = finished
            .sorted { (Self.recency(tasks[$0]), $0) < (Self.recency(tasks[$1]), $1) }
            .suffix(room)
        let keep = Set(newest)
        return tasks.indices.filter { tasks[$0].status == .running || keep.contains($0) }.map { tasks[$0] }
    }

    private static func recency(_ task: TaskItem) -> Date {
        task.endedAt ?? task.startedAt ?? .distantPast
    }

    /// nil for an id that is not a plain file name.
    private func tasksFile(of sessionID: String) -> URL? {
        Self.isPlainName(sessionID) ? tasksFolder.appending(path: sessionID + ".json") : nil
    }

    static func isPlainName(_ sessionID: String) -> Bool {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        return !sessionID.isEmpty && !sessionID.hasPrefix(".") && sessionID.unicodeScalars.allSatisfy(allowed.contains)
    }

    private static func write(_ value: some Encodable, to file: URL) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }
}

/// nil when the value can't be decoded, so one bad element does not fail its array or dictionary.
private struct Lenient<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: any Decoder) throws {
        value = try? Value(from: decoder)
    }
}

/// `PlanUsage` as saved, read so that a file from another build still loads.
private struct StoredUsage: Decodable {
    let usage: PlanUsage

    private enum CodingKeys: String, CodingKey { case planName, windows, readAt, isComplete }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let windows = try container.decodeIfPresent([Lenient<StoredWindow>].self, forKey: .windows) ?? []
        usage = PlanUsage(planName: try? container.decodeIfPresent(String.self, forKey: .planName),
                          windows: windows.compactMap { $0.value?.window },
                          readAt: try container.decode(Date.self, forKey: .readAt),
                          isComplete: (try? container.decodeIfPresent(Bool.self, forKey: .isComplete)) ?? false)
    }
}

private struct StoredWindow: Decodable {
    let window: UsageWindow

    private enum CodingKeys: String, CodingKey { case key, title, fraction, resetsAt, severity }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let key = try container.decode(String.self, forKey: .key)
        let severity = (try? container.decodeIfPresent(String.self, forKey: .severity))
            .flatMap { UsageSeverity(rawValue: $0) }
        window = UsageWindow(key: key, title: (try? container.decodeIfPresent(String.self, forKey: .title)) ?? key,
                             fraction: try container.decode(Double.self, forKey: .fraction),
                             resetsAt: try? container.decodeIfPresent(Date.self, forKey: .resetsAt),
                             severity: severity ?? .normal)
    }
}
