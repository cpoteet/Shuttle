import Foundation
import Synchronization

public enum DriftReason: String, Codable, Sendable {
    case unrecognized
    case unreadable
    /// A request answered with a no that nobody was asked about.
    case refused
}

public struct DriftFinding: Sendable, Equatable {
    public let name: String
    public let reason: DriftReason

    public init(name: String, reason: DriftReason) {
        self.name = name
        self.reason = reason
    }
}

// See docs/notes/implementation-notes.md#drift-record
public struct DriftEntry: Codable, Sendable, Equatable {
    public let engine: String
    public let name: String
    public let reason: DriftReason
    public let cliVersion: String?
    public var count: Int
    public let firstSeen: Date
    public var lastSeen: Date

    public init(engine: String, name: String, reason: DriftReason, cliVersion: String?, count: Int, firstSeen: Date,
                lastSeen: Date) {
        self.engine = engine
        self.name = name
        self.reason = reason
        self.cliVersion = cliVersion
        self.count = count
        self.firstSeen = firstSeen
        self.lastSeen = lastSeen
    }

    /// "1 kind of request refused, 2 unrecognized message types"; a name seen on several versions counts once.
    public static func summary(_ entries: [DriftEntry]) -> String? {
        let parts = [DriftReason.refused, .unrecognized, .unreadable].compactMap { reason -> String? in
            let names = Set(entries.filter { $0.reason == reason }.map(\.name)).count
            guard names > 0 else { return nil }
            if reason == .refused { return "\(names) kind\(names == 1 ? "" : "s") of request refused" }
            return "\(names) \(reason.rawValue) message type\(names == 1 ? "" : "s")"
        }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    /// One line per entry, last seen first, for a bug report.
    public static func report(_ entries: [DriftEntry]) -> String {
        let day = Date.ISO8601FormatStyle(timeZone: .gmt).year().month().day()
        return entries.sorted { $0.lastSeen > $1.lastSeen }.map { entry in
            let version = entry.cliVersion ?? "(version unknown)"
            let first = entry.firstSeen.formatted(day)
            let last = entry.lastSeen.formatted(day)
            let days = first == last ? first : "\(first) to \(last)"
            return "\(entry.engine) \(version): \(entry.reason.rawValue) \(entry.name), "
                + "seen \(entry.count) time\(entry.count == 1 ? "" : "s"), \(days)"
        }.joined(separator: "\n")
    }
}

// See docs/notes/implementation-notes.md#drift-record
public final class DriftRecorder: Sendable {
    private struct Key: Hashable {
        let engine: String
        let name: String
        let reason: DriftReason
        let cliVersion: String?
    }

    private struct State {
        var isLoaded = false
        var order: [Key] = []
        var byKey: [Key: DriftEntry] = [:]
        var writeCount = 0
        /// Names the engines know by now, by engine.
        var learned: [String: Set<String>] = [:]

        var entries: [DriftEntry] { order.compactMap { byKey[$0] } }
    }

    private let file: URL?
    private let maxEntries: Int
    private let maxNameLength: Int
    private let keepFor: TimeInterval
    private let now: @Sendable () -> Date
    private let state = Mutex(State())

    /// `file: nil` keeps the record in memory. A name not seen for `keepFor` seconds is dropped.
    public init(file: URL?, maxEntries: Int = 200, maxNameLength: Int = 80, keepFor: TimeInterval = 30 * 86_400,
                now: @escaping @Sendable () -> Date = Date.init) {
        self.file = file
        self.maxEntries = maxEntries
        self.maxNameLength = maxNameLength
        self.keepFor = keepFor
        self.now = now
    }

    var writeCount: Int { state.withLock { $0.writeCount } }

    /// Names that are recognized now, so what an older Shuttle recorded of them is left out.
    public func learn(_ names: Set<String>, of engine: EngineID) {
        state.withLock { $0.learned[engine.rawValue, default: []].formUnion(names) }
    }

    public func note(engine: EngineID, name: String, reason: DriftReason, cliVersion: String?) {
        let key = Key(engine: engine.rawValue, name: String(name.prefix(maxNameLength)), reason: reason,
                      cliVersion: cliVersion.map { String($0.prefix(maxNameLength)) })
        let time = now()
        state.withLock { state in
            load(&state)
            dropOld(&state, at: time)
            if state.byKey[key] != nil {
                state.byKey[key]?.count += 1
                state.byKey[key]?.lastSeen = time
                return
            }
            guard state.order.count < maxEntries else { return }
            state.order.append(key)
            state.byKey[key] = DriftEntry(engine: key.engine, name: key.name, reason: reason,
                                          cliVersion: key.cliVersion, count: 1, firstSeen: time, lastSeen: time)
            write(&state)
        }
    }

    public func entries() -> [DriftEntry] {
        let time = now()
        return state.withLock { state in
            load(&state)
            dropOld(&state, at: time)
            return state.entries
        }
    }

    public func flush() {
        state.withLock { state in
            guard state.isLoaded else { return }
            write(&state)
        }
    }

    private func load(_ state: inout State) {
        guard !state.isLoaded else { return }
        state.isLoaded = true
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let file, let data = try? Data(contentsOf: file),
              let stored = try? decoder.decode([DriftEntry].self, from: data) else { return }
        for entry in stored.prefix(maxEntries) {
            let key = Key(engine: entry.engine, name: entry.name, reason: entry.reason, cliVersion: entry.cliVersion)
            let isLearned = entry.reason == .unrecognized && state.learned[entry.engine]?.contains(entry.name) == true
            guard state.byKey[key] == nil, !isLearned else { continue }
            state.order.append(key)
            state.byKey[key] = entry
        }
    }

    private func dropOld(_ state: inout State, at time: Date) {
        let oldest = time.addingTimeInterval(-keepFor)
        guard state.byKey.values.contains(where: { $0.lastSeen < oldest }) else { return }
        state.order.removeAll { key in state.byKey[key].map { $0.lastSeen < oldest } ?? true }
        state.byKey = state.byKey.filter { $0.value.lastSeen >= oldest }
    }

    private func write(_ state: inout State) {
        guard let file else { return }
        state.writeCount += 1
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(state.entries) else { return }
        try? data.write(to: file, options: .atomic)
    }
}
