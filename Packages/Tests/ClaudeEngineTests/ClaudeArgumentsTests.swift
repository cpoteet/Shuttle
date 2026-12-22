import Foundation
import ShuttleCore
import Testing
@testable import ClaudeEngine

@Suite struct ClaudeArgumentsTests {
    private let folder = URL(fileURLWithPath: "/tmp/project")
    private let base = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                         "--include-partial-messages", "--thinking-display", "summarized"]
    private let prompt = ["--permission-prompt-tool", "stdio", "--allow-dangerously-skip-permissions"]

    @Test func newSessionWithDefaults() {
        let args = ClaudeArguments.build(SessionRequest(folder: folder), newSessionID: "abc", extra: [])
        #expect(args == base + ["--session-id", "abc"] + prompt)
    }

    @Test func newSessionAddsSetOptionsThenExtra() {
        let request = SessionRequest(folder: folder, model: "haiku", effort: "high", permissionMode: "plan")
        let args = ClaudeArguments.build(request, newSessionID: "abc", extra: ["--allowedTools", "Bash"])
        #expect(args == base + ["--session-id", "abc", "--model", "haiku", "--effort", "high",
                                "--permission-mode", "plan"] + prompt + ["--allowedTools", "Bash"])
    }

    @Test func eachOptionAppearsOnlyWhenSet() {
        let args = ClaudeArguments.build(SessionRequest(folder: folder, effort: "low"), newSessionID: "abc", extra: [])
        #expect(args == base + ["--session-id", "abc", "--effort", "low"] + prompt)
    }

    @Test func emptyOptionCountsAsUnset() {
        let args = ClaudeArguments.build(SessionRequest(folder: folder, model: ""), newSessionID: "abc", extra: [])
        #expect(args == base + ["--session-id", "abc"] + prompt)
    }

    @Test func resumeUsesResumeAndNoSessionID() {
        let request = SessionRequest(folder: folder, resumeSessionID: "old-id", model: "haiku")
        let args = ClaudeArguments.build(request, newSessionID: nil, extra: [])
        #expect(args == base + ["--resume", "old-id", "--model", "haiku"] + prompt)
        #expect(!args.contains("--session-id"))
    }

    @Test func resumeWinsOverANewSessionID() {
        let request = SessionRequest(folder: folder, resumeSessionID: "old-id")
        let args = ClaudeArguments.build(request, newSessionID: "abc", extra: [])
        #expect(args == base + ["--resume", "old-id"] + prompt)
    }

    @Test func defaultModeUsesTheFlagName() {
        let manual = ClaudeArguments.build(SessionRequest(folder: folder, permissionMode: "default"),
                                           newSessionID: "abc", extra: [])
        #expect(manual == base + ["--session-id", "abc", "--permission-mode", "manual"] + prompt)
        let plan = ClaudeArguments.build(SessionRequest(folder: folder, permissionMode: "plan"),
                                         newSessionID: "abc", extra: [])
        #expect(plan == base + ["--session-id", "abc", "--permission-mode", "plan"] + prompt)
    }

    @Test func argumentsCarryAddDirAndAllowBypass() {
        let request = SessionRequest(folder: folder, permissionMode: "bypassPermissions", fastMode: true,
                                     extraFolders: [URL(fileURLWithPath: "/tmp/B2"), URL(fileURLWithPath: "/tmp/with space")])
        let args = ClaudeArguments.build(request, newSessionID: "abc", extra: ["--x"])
        #expect(args == base + ["--session-id", "abc", "--permission-mode", "bypassPermissions"] + prompt
            + ["--add-dir", "/tmp/B2", "--add-dir", "/tmp/with space", "--x"])
        #expect(!args.contains { $0.localizedCaseInsensitiveContains("fast") })
    }

    // MARK: - Without a folder

    private func noFolder(_ mode: String) -> [String] {
        ["--permission-mode", mode, "--permission-prompt-tool", "stdio",
         "--settings", #"{"permissions":{"allow":["WebSearch","WebFetch"]}}"#,
         "--append-system-prompt", ClaudeNoFolder.instruction]
    }

    @Test(arguments: [nil, "", "default", "acceptEdits", "auto", "dontAsk", "bypassPermissions", "of-tomorrow"],
          [nil, "old-id"])
    func withoutAFolderEveryModeButPlanAsks(mode: String?, resume: String?) {
        let request = SessionRequest(folder: folder, resumeSessionID: resume, model: "haiku", effort: "low",
                                     permissionMode: mode, previousPermissionMode: "bypassPermissions",
                                     fastMode: true, extraFolders: [URL(fileURLWithPath: "/tmp/B2")],
                                     droppedFolders: [URL(fileURLWithPath: "/tmp/B3")], hasNoFolder: true)
        let args = ClaudeArguments.build(request, newSessionID: "abc", extra: ["--x"])
        let id = resume.map { ["--resume", $0] } ?? ["--session-id", "abc"]
        #expect(args == base + id + ["--model", "haiku", "--effort", "low"] + noFolder("manual") + ["--x"])
    }

    @Test(arguments: [nil, "old-id"])
    func planStaysPlanWithoutAFolder(resume: String?) {
        let id = resume.map { ["--resume", $0] } ?? ["--session-id", "abc"]
        for (mode, shown) in [("plan", nil), (nil, "plan"), ("plan", "auto")] as [(String?, String?)] {
            let request = SessionRequest(folder: folder, resumeSessionID: resume, permissionMode: mode,
                                         extraFolders: [URL(fileURLWithPath: "/tmp/B2")],
                                         shownPermissionMode: shown, hasNoFolder: true)
            #expect(ClaudeArguments.build(request, newSessionID: "abc", extra: []) == base + id + noFolder("plan"))
        }
    }

    @Test func theNoFolderInstructionIsTheTestedOne() {
        #expect(ClaudeNoFolder.instruction == """
            This conversation has no project folder. Before you create or change any file, ask the user where to save \
            it and wait for the answer; then use the absolute path they give. Do not save files the user asked for in \
            the current directory or in a temporary or scratch directory.
            """)
    }
}
