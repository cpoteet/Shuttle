import Foundation
import ShuttleCore
import Testing
@testable import ClaudeEngine

@Suite struct ClaudeArgumentsTests {
    private let folder = URL(fileURLWithPath: "/tmp/project")
    private let base = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                         "--include-partial-messages", "--thinking-display", "summarized", "--replay-user-messages"]
    private static let noMods = ["--managed-settings", #"{"pluginConfigs":{"cc-plugin-sec-default@builtin":"#
        + #"{"options":{"allowManagedModsOnly":true}}}}"#]
    private let prompt = ["--permission-prompt-tool", "stdio", "--append-system-prompt", ClaudeInstructions.everySession]
        + noMods + tools + ["--allow-dangerously-skip-permissions"]
    private static let tools = ["--allowedTools", "mcp__shuttle"]

    @Test func newSessionWithDefaults() {
        let args = ClaudeArguments.build(SessionRequest(folder: folder), newSessionID: "abc", extra: [])
        #expect(args == base + ["--session-id", "abc"] + prompt)
    }

    @Test func aFolderNobodyTrustedGetsOnlyTheUsersOwnSettings() {
        let args = ClaudeArguments.build(SessionRequest(folder: folder), newSessionID: "abc",
                                         usesOwnSettingsOnly: true, extra: [])
        let flag = try? #require(args.firstIndex(of: "--setting-sources"))
        #expect(flag.map { Array(args[$0...].prefix(2)) } == ["--setting-sources", "user"])
        let none = ClaudeArguments.build(SessionRequest(folder: folder, hasNoFolder: true), newSessionID: "abc",
                                         usesOwnSettingsOnly: true, extra: [])
        #expect(none.contains("--setting-sources"))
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

    @Test(arguments: [ClaudeLiveSession.Purpose.session, .catalog, .defaults, .mode], [false, true])
    func modsAreBlockedInEveryLaunch(purpose: ClaudeLiveSession.Purpose, hasNoFolder: Bool) throws {
        let request = SessionRequest(folder: folder, hasNoFolder: hasNoFolder)
        let args = ClaudeArguments.build(request, purpose: purpose, newSessionID: "abc", extra: [])
        let flag = try #require(args.firstIndex(of: "--managed-settings"))
        #expect(Array(args[flag...].prefix(2)) == Self.noMods)
    }

    // MARK: - Families

    @Test(arguments: [FamilyRole.parent, .child])
    func aFamilyRoleChangesNoArgument(role: FamilyRole) {
        let request = SessionRequest(folder: folder, extraFolders: [URL(fileURLWithPath: "/tmp/B2")], familyRole: role,
                                     name: "Fix the login page")
        #expect(ClaudeArguments.build(request, newSessionID: "abc", extra: ["--x"])
            == base + ["--session-id", "abc"] + prompt + ["--add-dir", "/tmp/B2", "--name", "Fix the login page", "--x"])
    }

    @Test func aNameNeedsNoRoleAndAnEmptyOneIsUnset() {
        let named = SessionRequest(folder: folder, resumeSessionID: "old-id", name: "Named")
        #expect(ClaudeArguments.build(named, newSessionID: nil, extra: [])
            == base + ["--resume", "old-id"] + prompt + ["--name", "Named"])
        let empty = ClaudeArguments.build(SessionRequest(folder: folder, name: ""), newSessionID: "abc", extra: [])
        #expect(!empty.contains("--name"))
    }

    @Test(arguments: [ClaudeLiveSession.Purpose.catalog, .defaults])
    func aReadingGetsNoToolsAndNothingOfAFamily(purpose: ClaudeLiveSession.Purpose) {
        let request = SessionRequest(folder: folder, familyRole: .parent, name: "Named")
        let args = ClaudeArguments.build(request, purpose: purpose, newSessionID: "abc", extra: [])
        let withoutTools = prompt.filter { !Self.tools.contains($0) }
        #expect(args == Array(base.dropLast()) + ["--session-id", "abc"] + withoutTools)
        #expect(ClaudeArguments.familyRole(of: request, purpose: purpose) == nil)
    }

    @Test func aSessionWithoutAFolderHasNoFamily() {
        let request = SessionRequest(folder: folder, hasNoFolder: true, familyRole: .parent, name: "Named")
        #expect(ClaudeArguments.build(request, newSessionID: "abc", extra: [])
            == base + ["--session-id", "abc"] + noFolder("manual"))
        #expect(ClaudeArguments.familyRole(of: request, purpose: .session) == nil)
    }

    // MARK: - Without a folder

    private func noFolder(_ mode: String) -> [String] {
        ["--permission-mode", mode, "--permission-prompt-tool", "stdio",
         "--append-system-prompt", ClaudeNoFolder.instruction + "\n\n" + ClaudeInstructions.everySession]
            + Self.noMods + Self.tools + ["--settings", #"{"permissions":{"allow":["WebSearch","WebFetch"]}}"#]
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

    @Test func theShownFilesInstructionIsTheTestedOne() {
        #expect(AgentInstructions.shownFiles == """
            The user reads your replies in an app that shows pictures, sound and video in the reply itself. When the \
            user would want to see or hear such a file, for example a screenshot or a comparison you rendered, put \
            ![title](/absolute/path) on a line of its own, outside lists and code blocks. Do that instead of opening \
            the file in another app, describing it or imitating it with text. The app reads the file from that path \
            each time the conversation is shown, so never delete, move or overwrite a file you showed, also when you \
            clean up temporary files later, unless the user asks for it.
            """)
    }

    @Test func theShellCommandsInstructionIsTheTestedOne() {
        #expect(AgentInstructions.shellCommands == """
            When you give the user a shell command to run themselves, put it in a code block of its own labeled bash, \
            on one line, without a prompt sign, comments or output. The app shows a button that runs it in a new \
            shell that starts in the session's folder, so nothing carries over from one block to the next. A block \
            with only cd, export or an activate script therefore does nothing: join it with && to every command that \
            needs it. Independent commands each get their own block. Label a block that is not such a command, for \
            example output, with its own language or text, never bash.
            """)
    }

    @Test func theFileSearchesInstructionIsTheTestedOne() {
        #expect(AgentInstructions.fileSearches == """
            Never search the whole disk or the whole home folder, for example with find / or find ~, also not as a \
            fallback in a longer command. macOS then asks the user to let this app into their Desktop, Downloads, \
            music and cloud drives. Search the session's folder, and look for anything else only in the specific \
            folders where it is likely to be. If it isn't there, ask the user where it is. Search more widely only \
            when the user asks for it.
            """)
    }

    @Test func everySessionGetsEachInstruction() {
        #expect(AgentInstructions.everySession == [AgentInstructions.shownFiles, AgentInstructions.shellCommands,
                                                   AgentInstructions.fileSearches].joined(separator: "\n\n"))
    }

    @Test func theCloudSessionsInstructionIsTheTestedOne() {
        #expect(ClaudeInstructions.cloudSessions == """
            Claude Code sessions can also run in the cloud, and those leave no history on this Mac. When the user asks \
            about one, or about earlier work that may have been done in one, and you have the tool \
            mcp__claude-code-remote__list_events, read the session with it, paging back as far as you need. It takes \
            the session's ID, which is the end of its link: https://claude.ai/code/session_... Look for that link in \
            commit messages, also on branches that are not merged and, after git fetch, on remote ones. RemoteTrigger \
            lists the runs of scheduled tasks. If you don't find the ID, ask the user for the link. Only read: don't \
            start, message or resume a cloud session unless the user asks for that.
            """)
    }

    @Test func everyClaudeSessionAlsoHearsOfCloudSessions() {
        #expect(ClaudeInstructions.everySession
            == AgentInstructions.everySession + "\n\n" + ClaudeInstructions.cloudSessions)
    }

    @Test func theNoFolderInstructionIsTheTestedOne() {
        #expect(ClaudeNoFolder.instruction == """
            This conversation has no project folder. Only a new file needs a place: before you create one, ask the \
            user where to save it and wait for the answer; then use the absolute path they give. Do not save files \
            the user asked for in the current directory or in a temporary or scratch directory. Running commands, \
            reading files and changing files that already exist need no folder, so do those without asking where.
            """)
    }

    // MARK: - Environment

    @Test func theDesktopAppsMarkerIsDroppedAndTheRestKept() {
        let inherited = ["CLAUDE_CODE_ENTRYPOINT": "claude-desktop", "HOME": "/Users/ann"]
        let environment = ClaudeEngine.launchEnvironment(inherited, purpose: .session,
                                                         servers: ClaudeServerChoices(SessionRequest(folder: folder)))
        #expect(environment["CLAUDE_CODE_ENTRYPOINT"] == nil)
        #expect(environment["HOME"] == "/Users/ann")
    }
}
