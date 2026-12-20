import Foundation
import ShuttleCore
import Testing
@testable import ClaudeEngine

@Suite struct ClaudeUndoTests {
    private static func fixture(_ name: String, _ ext: String) throws -> URL {
        try #require(Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Fixtures"))
    }

    /// A session on `fake-claude-control.sh` answering per `control`, logging stdin to `stdin.log`; always closed.
    private func withRewindSession(_ control: String,
                                   _ body: (ClaudeLiveSession, URL) async throws -> Void) async throws {
        try await withTempFolder { folder in
            var environment = ProcessInfo.processInfo.environment
            environment["FAKE_CONTROL"] = control
            environment["FAKE_STDIN_LOG"] = "stdin.log"
            let session = try ClaudeLiveSession(
                executable: try Self.fixture("fake-claude-control", "sh"), arguments: [], environment: environment,
                folder: folder, closeGrace: .seconds(2), killGrace: .seconds(2))
            do {
                try await body(session, folder)
            } catch {
                await session.close()
                throw error
            }
            await session.close()
        }
    }

    private static func requests(_ folder: URL) throws -> [NSDictionary] {
        let text = try String(contentsOf: folder.appendingPathComponent("stdin.log"), encoding: .utf8)
        return text.split(separator: "\n").compactMap {
            (try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? NSDictionary)?["request"] as? NSDictionary
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func rewindRequestShape() async throws {
        try await withRewindSession("ok") { session, folder in
            let messageID = UUID()
            let lowercase = messageID.uuidString.lowercased()
            _ = try await session.undoFiles(before: messageID, preview: true)
            _ = try await session.undoFiles(before: messageID, preview: false)
            let expected: [NSDictionary] = [
                ["subtype": "rewind_files", "user_message_id": lowercase, "dry_run": true],
                ["subtype": "rewind_files", "user_message_id": lowercase],
            ]
            #expect(try Self.requests(folder) == expected)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func previewDecodes() async throws {
        try await withRewindSession("ok") { session, _ in
            let preview = try await session.undoFiles(before: UUID(), preview: true)
            #expect(preview == FileUndo(canUndo: true, files: ["/tmp/a.txt"], error: nil))
            let rewind = try await session.undoFiles(before: UUID(), preview: false)
            #expect(rewind == FileUndo(canUndo: true, files: [], error: nil))
        }
    }

    @Test func noCheckpointDecodes() {
        let payload: JSONValue = ["canRewind": false, "error": "No file checkpoint found for this message."]
        let expected = FileUndo(canUndo: false, files: [], error: "No file checkpoint found for this message.")
        #expect(ClaudeControl.fileUndo(from: payload, preview: true) == expected)
        #expect(ClaudeControl.fileUndo(from: payload, preview: false) == expected)
    }

    @Test func oddRepliesNeverClaimARestore() {
        #expect(ClaudeControl.fileUndo(from: nil, preview: true).canUndo == false)
        #expect(ClaudeControl.fileUndo(from: ["filesChanged": "x"], preview: true).canUndo == false)
        #expect(ClaudeControl.fileUndo(from: ["canRewind": true, "filesChanged": [1, "/a"]], preview: true)
            == FileUndo(canUndo: true, files: ["/a"], error: nil))
        let refused = ClaudeControl.fileUndo(from: ["canRewind": false], preview: false)
        #expect(refused.canUndo == false)
        #expect(refused.error != nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func rejectedRewindThrowsItsText() async throws {
        try await withRewindSession("error") { session, _ in
            let rejected = ClaudeEngineError.controlRejected("Unsupported control request subtype: rewind_files")
            await #expect(throws: rejected) {
                _ = try await session.undoFiles(before: UUID(), preview: true)
            }
        }
    }

    @Test func rewindRepliesFromFixture() throws {
        let text = try String(contentsOf: Self.fixture("claude-rewind-files-bash-edit", "ndjson"), encoding: .utf8)
        var replies: [String: FileUndo] = [:]
        for line in text.split(separator: "\n") {
            guard case let .controlResponse(id, .success(payload)) = ClaudeWireEvent.decode(Data(line.utf8)) else {
                continue
            }
            replies[id] = ClaudeControl.fileUndo(from: payload, preview: id.hasPrefix("dry-"))
        }
        let folder = "/Users/me/Documents/Claude/Shuttle/.superpowers/spikes/runs/p3-rewind-bash-edit/"
        let notes = folder + "notes.txt"
        let other = folder + "other.txt"
        let restored = FileUndo(canUndo: true, files: [], error: nil)
        #expect(replies == [
            "dry-u2-a": FileUndo(canUndo: true, files: [notes], error: nil),
            "dry-u2-b": FileUndo(canUndo: true, files: [notes, other], error: nil),
            "dry-u3": FileUndo(canUndo: true, files: [notes, other], error: nil),
            "rw-u3": restored,
            "rw-u2": restored,
            "rw-u2-again": restored,
        ])
    }
}
