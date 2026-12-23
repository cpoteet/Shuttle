import Foundation
import Synchronization
import Testing
@testable import ShuttleCore

@Suite struct DriftRecorderTests {
    private final class Clock: Sendable {
        private let time = Mutex(Date(timeIntervalSince1970: 1_800_000_000))
        var now: Date { time.withLock { $0 } }
        func advance(_ seconds: TimeInterval) { time.withLock { $0 += seconds } }
    }

    private static func withFile(_ body: (URL) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("shuttle-drift-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await body(folder.appendingPathComponent("drift.json"))
    }

    private static func stored(_ file: URL) throws -> [DriftEntry] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode([DriftEntry].self, from: Data(contentsOf: file))
    }

    @Test func noteAddsAnEntry() async {
        let clock = Clock()
        let recorder = DriftRecorder(file: nil, now: { clock.now })
        recorder.note(engine: .fake, name: "system:new_thing", reason: .unrecognized, cliVersion: "1.2.3")
        #expect(recorder.entries() == [
            DriftEntry(engine: "fake", name: "system:new_thing", reason: .unrecognized, cliVersion: "1.2.3", count: 1,
                       firstSeen: clock.now, lastSeen: clock.now),
        ])
    }

    /// What an older Shuttle didn't know and this one does.
    @Test func aLearnedNameLeavesTheRecord() async throws {
        try await Self.withFile { file in
            let old = DriftRecorder(file: file)
            old.note(engine: .fake, name: "system:known_now", reason: .unrecognized, cliVersion: "1.0.0")
            old.note(engine: .fake, name: "system:still_new", reason: .unrecognized, cliVersion: "1.0.0")
            old.note(engine: .fake, name: "request:known_now", reason: .refused, cliVersion: "1.0.0")
            let new = DriftRecorder(file: file)
            new.learn(["system:known_now", "request:known_now"], of: .fake)
            #expect(new.entries().map(\.name) == ["system:still_new", "request:known_now"])
            #expect(DriftEntry.summary(new.entries()) == "1 kind of request refused, 1 unrecognized message type")
        }
    }

    @Test func repeatedNotesCount() async {
        let clock = Clock()
        let start = clock.now
        let recorder = DriftRecorder(file: nil, now: { clock.now })
        for _ in 0..<3 {
            recorder.note(engine: .fake, name: "type:x", reason: .unrecognized, cliVersion: nil)
            clock.advance(60)
        }
        let entry = recorder.entries().first
        #expect(entry?.count == 3)
        #expect(entry?.firstSeen == start)
        #expect(entry?.lastSeen == start.addingTimeInterval(120))
    }

    @Test func manyNotesOfOneNameWriteOnce() async throws {
        try await Self.withFile { file in
            let recorder = DriftRecorder(file: file)
            for _ in 0..<10_000 {
                recorder.note(engine: .fake, name: "delta:new", reason: .unrecognized, cliVersion: "1.0.0")
            }
            #expect(recorder.writeCount == 1)
            try #expect(Self.stored(file).map(\.count) == [1])
            recorder.flush()
            #expect(recorder.writeCount == 2)
            try #expect(Self.stored(file).map(\.count) == [10_000])
        }
    }

    @Test func newNameWritesAtOnce() async throws {
        try await Self.withFile { file in
            let recorder = DriftRecorder(file: file)
            recorder.note(engine: .fake, name: "type:a", reason: .unrecognized, cliVersion: nil)
            recorder.note(engine: .fake, name: "type:b", reason: .unrecognized, cliVersion: nil)
            try #expect(Self.stored(file).map(\.name) == ["type:a", "type:b"])
        }
    }

    @Test func entriesSurviveARestart() async throws {
        try await Self.withFile { file in
            let first = DriftRecorder(file: file)
            first.note(engine: .fake, name: "type:a", reason: .unrecognized, cliVersion: nil)
            first.note(engine: .fake, name: "type:a", reason: .unrecognized, cliVersion: nil)
            first.flush()

            let second = DriftRecorder(file: file)
            second.note(engine: .fake, name: "type:a", reason: .unrecognized, cliVersion: nil)
            #expect(second.entries().map(\.count) == [3])
        }
    }

    @Test func namesNotSeenForThirtyDaysAreDropped() async throws {
        try await Self.withFile { file in
            let clock = Clock()
            let first = DriftRecorder(file: file, now: { clock.now })
            first.note(engine: .fake, name: "type:old", reason: .unrecognized, cliVersion: nil)
            clock.advance(86_400 * 20)
            first.note(engine: .fake, name: "type:recent", reason: .unrecognized, cliVersion: nil)
            first.flush()
            clock.advance(86_400 * 11)

            #expect(first.entries().map(\.name) == ["type:recent"])
            #expect(DriftRecorder(file: file, now: { clock.now }).entries().map(\.name) == ["type:recent"])
        }
    }

    @Test func aMissingFolderIsMade() async throws {
        try await Self.withFile { file in
            let nested = file.deletingLastPathComponent().appendingPathComponent("made/later/drift.json")
            DriftRecorder(file: nested).note(engine: .fake, name: "type:a", reason: .unrecognized, cliVersion: nil)
            try #expect(Self.stored(nested).map(\.name) == ["type:a"])
        }
    }

    @Test func corruptFileStartsEmpty() async throws {
        try await Self.withFile { file in
            try Data("not json".utf8).write(to: file)
            let recorder = DriftRecorder(file: file)
            #expect(recorder.entries().isEmpty)
            recorder.note(engine: .fake, name: "type:a", reason: .unrecognized, cliVersion: nil)
            try #expect(Self.stored(file).map(\.name) == ["type:a"])
        }
    }

    @Test func aFileThatCannotBeWrittenIsIgnored() async {
        let recorder = DriftRecorder(file: URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)/drift.json"))
        recorder.note(engine: .fake, name: "type:a", reason: .unrecognized, cliVersion: nil)
        recorder.flush()
        #expect(recorder.entries().count == 1)
    }

    @Test func entriesStopAtTheCap() async {
        let recorder = DriftRecorder(file: nil, maxEntries: 2)
        for name in ["type:a", "type:b", "type:c", "type:a"] {
            recorder.note(engine: .fake, name: name, reason: .unrecognized, cliVersion: nil)
        }
        let entries = recorder.entries()
        #expect(entries.map(\.name) == ["type:a", "type:b"])
        #expect(entries.map(\.count) == [2, 1])
    }

    @Test func longNamesAreCut() async {
        let recorder = DriftRecorder(file: nil)
        let long = "type:" + String(repeating: "x", count: 500)
        recorder.note(engine: .fake, name: long, reason: .unrecognized, cliVersion: String(repeating: "9", count: 500))
        recorder.note(engine: .fake, name: long, reason: .unrecognized, cliVersion: String(repeating: "9", count: 500))
        let entry = recorder.entries().first
        #expect(entry?.name == String(long.prefix(80)))
        #expect(entry?.cliVersion?.count == 80)
        #expect(entry?.count == 2)
    }

    @Test func reasonsAndVersionsAreSeparateEntries() async {
        let recorder = DriftRecorder(file: nil)
        recorder.note(engine: .fake, name: "type:a", reason: .unrecognized, cliVersion: "1.0.0")
        recorder.note(engine: .fake, name: "type:a", reason: .unreadable, cliVersion: "1.0.0")
        recorder.note(engine: .fake, name: "type:a", reason: .unrecognized, cliVersion: "1.0.1")
        recorder.note(engine: .otherFake, name: "type:a", reason: .unrecognized, cliVersion: "1.0.0")
        #expect(recorder.entries().count == 4)
    }

    @Test func entryStoresNamesOnly() {
        let entry = DriftEntry(engine: "fake", name: "type:a", reason: .unrecognized, cliVersion: nil, count: 1,
                               firstSeen: .now, lastSeen: .now)
        #expect(Mirror(reflecting: entry).children.compactMap(\.label)
            == ["engine", "name", "reason", "cliVersion", "count", "firstSeen", "lastSeen"])
    }

    @Test func summaryCountsNamesByReason() {
        func entry(_ name: String, _ reason: DriftReason, version: String? = "1.0.0") -> DriftEntry {
            DriftEntry(engine: "fake", name: name, reason: reason, cliVersion: version, count: 1, firstSeen: .now,
                       lastSeen: .now)
        }
        #expect(DriftEntry.summary([]) == nil)
        #expect(DriftEntry.summary([entry("type:a", .unrecognized)]) == "1 unrecognized message type")
        #expect(DriftEntry.summary([entry("type:a", .unrecognized), entry("type:a", .unrecognized, version: "1.0.1"),
                                    entry("type:b", .unrecognized)]) == "2 unrecognized message types")
        #expect(DriftEntry.summary([entry("type:a", .unreadable)]) == "1 unreadable message type")
        #expect(DriftEntry.summary([entry("type:a", .unrecognized), entry("type:b", .unreadable),
                                    entry("type:c", .unreadable)])
            == "1 unrecognized message type, 2 unreadable message types")
    }

    @Test func reportListsNewestFirst() {
        let old = Date(timeIntervalSince1970: 1_800_000_000)
        let entries = [
            DriftEntry(engine: "fake", name: "type:a", reason: .unrecognized, cliVersion: "1.0.0", count: 12,
                       firstSeen: old, lastSeen: old),
            DriftEntry(engine: "fake", name: "system:b", reason: .unreadable, cliVersion: nil, count: 2,
                       firstSeen: old, lastSeen: old.addingTimeInterval(86_400 * 2)),
        ]
        #expect(DriftEntry.report(entries) == """
            fake (version unknown): unreadable system:b, seen 2 times, 2027-01-15 to 2027-01-17
            fake 1.0.0: unrecognized type:a, seen 12 times, 2027-01-15
            """)
    }
}
