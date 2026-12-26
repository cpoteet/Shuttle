import Foundation

// See docs/notes/implementation-notes.md#the-mode-of-a-saved-claude-session
/// The mode each folder's sessions start in, asked once for the sessions opened within `lifetime`.
actor ClaudeFolderModes {
    private struct Reading {
        let id = UUID()
        let startedAt: Date
        let answer: Task<String?, Never>
    }

    private let lifetime: TimeInterval
    private let now: @Sendable () -> Date
    private var readings: [String: Reading] = [:]

    init(lifetime: TimeInterval = 60, now: @escaping @Sendable () -> Date = Date.init) {
        self.lifetime = lifetime
        self.now = now
    }

    func mode(in folder: URL, ask: @escaping @Sendable () async -> String?) async -> String? {
        let key = folder.standardizedFileURL.path
        if let reading = readings[key], (0..<lifetime).contains(now().timeIntervalSince(reading.startedAt)) {
            return await reading.answer.value
        }
        let reading = Reading(startedAt: now(), answer: Task { await ask() })
        readings[key] = reading
        let mode = await reading.answer.value
        if mode == nil, readings[key]?.id == reading.id { readings[key] = nil }
        return mode
    }

    func forget() {
        readings = [:]
    }
}
