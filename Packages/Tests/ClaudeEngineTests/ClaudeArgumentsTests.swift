import Foundation
import ShuttleCore
import Testing
@testable import ClaudeEngine

@Suite struct ClaudeArgumentsTests {
    private let folder = URL(fileURLWithPath: "/tmp/project")
    private let base = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose"]

    @Test func newSessionWithDefaults() {
        let args = ClaudeArguments.build(SessionRequest(folder: folder), newSessionID: "abc", extra: [])
        #expect(args == base + ["--session-id", "abc"])
    }

    @Test func newSessionAddsSetOptionsThenExtra() {
        let request = SessionRequest(folder: folder, model: "haiku", effort: "high", permissionMode: "plan")
        let args = ClaudeArguments.build(request, newSessionID: "abc", extra: ["--allowedTools", "Bash"])
        #expect(args == base + ["--session-id", "abc", "--model", "haiku", "--effort", "high",
                                "--permission-mode", "plan", "--allowedTools", "Bash"])
    }

    @Test func eachOptionAppearsOnlyWhenSet() {
        let args = ClaudeArguments.build(SessionRequest(folder: folder, effort: "low"), newSessionID: "abc", extra: [])
        #expect(args == base + ["--session-id", "abc", "--effort", "low"])
    }

    @Test func emptyOptionCountsAsUnset() {
        let args = ClaudeArguments.build(SessionRequest(folder: folder, model: ""), newSessionID: "abc", extra: [])
        #expect(args == base + ["--session-id", "abc"])
    }

    @Test func resumeUsesResumeAndNoSessionID() {
        let request = SessionRequest(folder: folder, resumeSessionID: "old-id", model: "haiku")
        let args = ClaudeArguments.build(request, newSessionID: nil, extra: [])
        #expect(args == base + ["--resume", "old-id", "--model", "haiku"])
        #expect(!args.contains("--session-id"))
    }

    @Test func resumeWinsOverANewSessionID() {
        let request = SessionRequest(folder: folder, resumeSessionID: "old-id")
        let args = ClaudeArguments.build(request, newSessionID: "abc", extra: [])
        #expect(args == base + ["--resume", "old-id"])
    }
}
