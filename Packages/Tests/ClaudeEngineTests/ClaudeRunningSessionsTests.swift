import Foundation
import Testing
@testable import ClaudeEngine

struct ClaudeRunningSessionsTests {
    private func root(_ files: [String: String]) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "ShuttleRunningSessions-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for (name, text) in files { try Data(text.utf8).write(to: root.appending(path: name)) }
        return root
    }

    @Test func onlyALiveProcessCounts() throws {
        let own = ProcessInfo.processInfo.processIdentifier
        let now = Date().timeIntervalSince1970 * 1000
        let ended = Process()
        ended.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try ended.run()
        ended.waitUntilExit()
        let root = try root([
            "\(own).json": #"{"pid": \#(own), "sessionId": "live", "startedAt": \#(now), "status": "idle"}"#,
            "1.json": #"{"pid": \#(ended.processIdentifier), "sessionId": "ended", "startedAt": \#(now)}"#,
            "2.json": #"{"pid": \#(own), "sessionId": "reused", "startedAt": 1000}"#,
            "3.json": #"{"pid": \#(own), "sessionId": "undated"}"#,
            "4.json": "not JSON",
            "5.key": "secret",
        ])
        defer { try? FileManager.default.removeItem(at: root) }
        let sessions = ClaudeRunningSessions(root: root)
        #expect(sessions.hasProcess(for: "live") == true)
        #expect(sessions.hasProcess(for: "undated") == true)
        #expect(sessions.hasProcess(for: "ended") == false)
        #expect(sessions.hasProcess(for: "reused") == false)
        #expect(sessions.hasProcess(for: "unknown") == false)
    }

    @Test func withoutTheFolderNobodyCanTell() {
        let missing = URL(fileURLWithPath: "/tmp/shuttle-no-such-folder-\(UUID().uuidString)")
        #expect(ClaudeRunningSessions(root: missing).hasProcess(for: "any") == nil)
    }

    @Test func theEngineAsksItsRoot() async throws {
        let own = ProcessInfo.processInfo.processIdentifier
        let root = try root(["\(own).json": #"{"pid": \#(own), "sessionId": "live"}"#])
        defer { try? FileManager.default.removeItem(at: root) }
        let engine = ClaudeEngine(sessionsRoot: root)
        #expect(await engine.hasProcess(for: "live") == true)
        #expect(engine.descriptor.capabilities.modesWithoutAsking == ["bypassPermissions"])
    }
}
