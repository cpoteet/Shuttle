# Shuttle Plan 1: Foundation Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A new Shuttle repo whose app opens a folder, holds one long-lived Claude Code session, and shows its replies, tool calls, background tasks (start to finish, including the CLI's own follow-up turn), session stats and plan usage in a plain window.

**Architecture:** Three layers from the spec. `ShuttleCore` holds the agent-neutral engine contract (`AgentEngine`, `LiveSession`, `EngineEvent`) and the session state (`SessionModel`, a pure event reducer, driven by `SessionController`). `ClaudeEngine` turns the CLI's NDJSON into `EngineEvent`s and keeps one CLI process per session. The app target shows a deliberately plain window; Plans 3–5 replace it with the designed interface.

**Tech Stack:** Swift 6.4 toolchain, SwiftUI, macOS 15+, Xcode 27 project with a synchronized folder group plus a local Swift package (tools 6.2), swift-testing. Apple frameworks only.

**Spec:** `docs/superpowers/specs/2026-12-19-shuttle-design.md` (approved 2026-12-19). Mockup: https://claude.ai/artifact/KrqmjNF3zfkhRbWo3c8GBV

## Global Constraints

- Folder `~/Documents/Claude/Shuttle`, git branch `main`.
- Bundle ID `com.siolon.Shuttle`, team `NRCW9A2622`, manual signing, `Developer ID Application`, set in `Shuttle.xcconfig`.
- macOS 15.0 minimum; Swift 6 language mode; App Sandbox off; Hardened Runtime on.
- No third-party dependencies (no Sparkle).
- License: Apache 2.0. Keep Clarc's `LICENSE` text, add a `NOTICE` crediting Clarc (https://github.com/ttnear/Clarc), keep Clarc copyright headers on any file copied from it.
- All committed text in English.
- **Chris's rules override the skill's commit steps:** never commit unless Chris asks; before any commit run `codex review --uncommitted -c model="gpt-6.3-astra" -c model_reasoning_effort="high"`, verify each finding, then commit. Each task below ends with "Report", not "Commit". End every reply that changed files with a "What changed" list.
- Display settings never change what the agent sees.

## Review Focus

1. **The CLI dies early** (not signed in, bad flag, crash): the window shows the CLI's error text, nothing stays "running", and the session reads as not live. Test in Task 5 (`exitsEarlyReportsFailureAndEnds`) and Task 3 (`endedStopsRunningWork`).
2. **A stdout line arrives in pieces or is huge** (a 2 MB tool result): decoded once, intact. Test in Task 4 (`splitAndHugeLinesDecodeOnce`).
3. **An unknown or malformed line sits between good ones:** skipped; the events after it still arrive. Test in Task 4 (`malformedLineIsSkipped`).
4. **Task events arrive out of order** (the running-tasks list before `task_started`, a finish with no start): one row per task with the right final status. Test in Task 3 (`outOfOrderTaskEventsMakeOneRow`).
5. **Launched from Finder, PATH lacks Homebrew:** `claude` is still found through the fixed candidates or the login shell; if it truly isn't installed, the window says so. Test in Task 2 (`findsViaLoginShellWhenNotInCandidates`, `reportsMissing`).

---

## File structure

```
Shuttle/
  LICENSE  NOTICE  README.md  CLAUDE.md  .gitignore
  Shuttle.xcconfig
  Shuttle.xcodeproj/                    app target "Shuttle", synchronized group Shuttle/, local package Packages/
  scripts/build.sh                      Debug build -> build/Shuttle.app
  Shuttle/                              app target sources (synchronized folder)
    ShuttleApp.swift
    Views/RootView.swift                folder choice, then the dev session window
    Views/DevThreadView.swift           plain thread rows + message box
    Views/DevActivityView.swift         plain task list, stats, usage
    Assets.xcassets/
  Packages/
    Package.swift                       products ShuttleCore, ClaudeEngine
    Sources/ShuttleCore/
      Engine/AgentEngine.swift          AgentEngine, LiveSession, EngineDescriptor, EngineAvailability, SessionRequest, UserInput
      Engine/EngineEvent.swift          EngineEvent and its payload types
      Session/SessionModel.swift        @Observable state + apply(_:)
      Session/SessionStats.swift
      Session/SessionController.swift   runs a LiveSession, feeds SessionModel
      CLI/CLILocator.swift              finds CLIs, builds the subprocess environment
      CLI/ShellRunner.swift
    Sources/ClaudeEngine/
      ClaudeEngine.swift                AgentEngine conformance
      ClaudeArguments.swift
      ClaudeLiveSession.swift           process, stdin writer, stdout reader
      Wire/NDJSONLineBuffer.swift
      Wire/JSONValue.swift              copied from Clarc ClarcCore/Models/JSONValue.swift
      Wire/ClaudeWireEvent.swift        Decodable wire events
      Wire/ClaudeEventMapper.swift      wire -> EngineEvent, tracks turn state
    Tests/ShuttleCoreTests/
    Tests/ClaudeEngineTests/
      Fixtures/claude-background-bash-stdin-open.ndjson
      Fixtures/claude-background-bash-stdin-closed.ndjson
      Fixtures/fake-claude.sh
  docs/superpowers/specs/2026-12-19-shuttle-design.md
  docs/superpowers/plans/2026-12-19-shuttle-01-foundation.md
  docs/spikes/                          Task 6 findings
```

---

### Task 1: Repo, identity, empty window

**Files:**
- Create: everything at the top level of the tree above, `Shuttle/ShuttleApp.swift`, `Packages/Package.swift`, one placeholder source file per package target, `Packages/Tests/ShuttleCoreTests/SmokeTests.swift`
- Move: `~/Documents/Claude/Clarc/docs/superpowers/specs/2026-12-19-shuttle-design.md`, `.../plans/2026-12-19-shuttle-01-foundation.md` and `.../specs/fixtures/shuttle/*.ndjson` into Shuttle (`docs/...` and `Packages/Tests/ClaudeEngineTests/Fixtures/`). They are uncommitted in Clarc; delete the Clarc copies after copying.

**Interfaces:**
- Produces: package products `ShuttleCore`, `ClaudeEngine`; app target `Shuttle` linking both; `scripts/build.sh`.

- [ ] **Step 1:** `mkdir ~/Documents/Claude/Shuttle && cd` there, `git init -b main`. Copy Clarc's `LICENSE`. Write `NOTICE` ("Shuttle includes code from Clarc, https://github.com/ttnear/Clarc, licensed under the Apache License 2.0."). `.gitignore`: `build/`, `.build/`, `.superpowers/`, `xcuserdata/`, `*.xcuserstate`, `.DS_Store`.
- [ ] **Step 2:** `CLAUDE.md`: one paragraph on what Shuttle is (from the spec's Intent), the build and test commands below, the layer rule ("interface and session core never mention a specific CLI; that lives in engine modules"), and Chris's rules from Global Constraints.
- [ ] **Step 3:** `Packages/Package.swift`: tools 6.2, `platforms: [.macOS(.v15)]`, targets `ShuttleCore` (no deps), `ClaudeEngine` (deps `ShuttleCore`), test targets `ShuttleCoreTests`, `ClaudeEngineTests` (resources `.copy("Fixtures")`). Swift 6 language mode. `SmokeTests.swift`: `@Test func packageBuilds() { #expect(true) }`.
- [ ] **Step 4:** Run `cd Packages && swift test`. Expected: `packageBuilds` passes.
- [ ] **Step 5:** `Shuttle.xcconfig` with the Global Constraints identity values plus `MACOSX_DEPLOYMENT_TARGET = 15.0`, `SWIFT_VERSION = 6.0`, `ENABLE_APP_SANDBOX = NO`, `ENABLE_HARDENED_RUNTIME = YES`, `GENERATE_INFOPLIST_FILE = YES`, `INFOPLIST_KEY_CFBundleDisplayName = Shuttle`, `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`.
- [ ] **Step 6:** `Shuttle.xcodeproj`: build it by adapting `~/Documents/Claude/Clarc/Clarc.xcodeproj/project.pbxproj` (objectVersion 77, `PBXFileSystemSynchronizedRootGroup`): one app target `Shuttle` whose synchronized group is `Shuttle/`, base configuration `Shuttle.xcconfig` for Debug and Release, a local package reference to `Packages`, linking `ShuttleCore` and `ClaudeEngine`. No test target in the project (tests live in the package). Remove every Clarc file reference, SwiftTerm and Sparkle. Fresh object IDs.
- [ ] **Step 7:** `ShuttleApp.swift`: `@main struct ShuttleApp: App` with a `WindowGroup` showing `Text("Shuttle")`. `scripts/build.sh`: Clarc's `build-fork.sh` with Clarc → Shuttle (scheme `Shuttle`, `-derivedDataPath build/DD`, copy to `build/Shuttle.app`).
- [ ] **Step 8:** Run `scripts/build.sh`, then `codesign -dv build/Shuttle.app 2>&1 | grep -E "Identifier|TeamIdentifier"`. Expected: `Identifier=com.siolon.Shuttle`, `TeamIdentifier=NRCW9A2622`. `open build/Shuttle.app` shows a window reading "Shuttle".
- [ ] **Step 9: Report** what changed. No commit.

### Task 2: Finding the CLIs

**Files:**
- Create: `Packages/Sources/ShuttleCore/CLI/ShellRunner.swift`, `.../CLI/CLILocator.swift`
- Test: `Packages/Tests/ShuttleCoreTests/CLILocatorTests.swift`
- Reference: Clarc `Clarc/Services/ClaudeService.swift` lines ~80–200 (`resolvedShellPath`, `readUserShellPath`, `latestNvmBinDirectory`, `candidatePaths`, `findClaudeBinary`).

**Interfaces:**
- Produces:
  - `public protocol ShellRunner: Sendable { func run(_ script: String) async throws -> String }` and `public struct LoginShell: ShellRunner` (runs `/bin/zsh -ilc <script>`, returns stdout).
  - `public actor CLILocator { public init(shell: any ShellRunner = LoginShell(), fileManager: FileManager = .default, home: String = NSHomeDirectory()); public func environment() async -> [String: String]; public func locate(_ name: String) async -> URL? }`
  - `public static let shared = CLILocator()`

- [ ] **Step 1: Write the failing tests** with a `FakeShell` (returns canned output per script, records calls) and a temp directory of fake executables:
  - `findsInCandidateFolder`: an executable `claude` in a temp folder passed as a candidate → `locate("claude")` returns it; the shell is never asked.
  - `findsViaLoginShellWhenNotInCandidates`: no candidate; `FakeShell` answers `whence -p claude` with the temp path → returns it.
  - `reportsMissing`: no candidate, shell returns "" → `nil`.
  - `environmentPathPutsLoginShellFirst`: shell answers `print -rn -- $PATH` with `/a:/b`; `environment()["PATH"]` starts with `/a:/b` and contains no duplicate entries; the shell is asked once across two calls.
- [ ] **Step 2:** Run `swift test --filter CLILocatorTests`. Expected: FAIL (types missing).
- [ ] **Step 3: Implement.** Port Clarc's logic: candidates `/usr/local/bin/<name>`, `/opt/homebrew/bin/<name>`, `<home>/.local/bin/<name>`, `<home>/.npm-global/bin/<name>` (an `init` parameter `candidateFolders: [String]?` lets tests replace them); PATH = login-shell PATH, then Homebrew and `.local/bin`, then the newest nvm `bin`, then the process PATH, de-duplicated; cache the PATH after the first read.
- [ ] **Step 4:** Run the tests. Expected: PASS.
- [ ] **Step 5: Report.**

### Task 3: Engine contract and session state

**Files:**
- Create: `Packages/Sources/ShuttleCore/Engine/AgentEngine.swift`, `.../Engine/EngineEvent.swift`, `.../Session/SessionModel.swift`, `.../Session/SessionStats.swift`, `.../Session/SessionController.swift`
- Test: `Packages/Tests/ShuttleCoreTests/SessionModelTests.swift`, `SessionControllerTests.swift`

**Interfaces:**
- Produces (all `public`, value types `Sendable` and `Equatable`):
  - `struct EngineID: Hashable { let rawValue: String }` with `static let claude = EngineID(rawValue: "claude")`, `static let codex = EngineID(rawValue: "codex")`.
  - `struct EngineDescriptor { let id: EngineID; let displayName: String; let cliName: String }`
  - `enum EngineAvailability { case installed(executable: URL); case missing(cliName: String) }`
  - `struct SessionRequest { var folder: URL; var resumeSessionID: String?; var model: String?; var effort: String?; var permissionMode: String? }`
  - `struct UserInput { var text: String }`
  - `protocol AgentEngine: Sendable { var descriptor: EngineDescriptor { get }; func availability() async -> EngineAvailability; func open(_ request: SessionRequest) async throws -> any LiveSession }`
  - `protocol LiveSession: AnyObject, Sendable { var events: AsyncStream<EngineEvent> { get }; func send(_ input: UserInput) async throws; func close() async }`
  - `enum TurnOrigin { case user, agent }`
  - `enum TaskKind { case command, subagent, other }`
  - `enum TaskStatus { case running, completed, failed, stopped, ended }` (`ended` = finished, outcome not reported)
  - `struct TaskSnapshot { let id: String; let kind: TaskKind; let description: String; let toolCallID: String?; let startedAt: Date? }`
  - `struct TurnUsage { let inputTokens, outputTokens, cacheCreationTokens, cacheReadTokens: Int; let durationMs: Int?; let isError: Bool }`
  - `struct UsageWindow { let name: String; let fraction: Double; let resetsAt: Date? }` (`name` is the wire key: `five_hour`, `seven_day`)
  - `enum EngineEvent { case sessionStarted(id: String, model: String?); case turnStarted(TurnOrigin); case assistantText(messageID: String, text: String); case toolCall(id: String, name: String, summary: String); case toolResult(toolCallID: String, isError: Bool); case turnFinished(TurnUsage); case taskStarted(TaskSnapshot); case taskUpdated(id: String, status: TaskStatus, endedAt: Date?); case taskFinished(id: String, status: TaskStatus, outputFile: String?, summary: String?); case runningTasks([TaskSnapshot]); case planUsage([UsageWindow]); case failure(message: String); case ended(exitCode: Int32) }`
  - `struct SessionStats { var inputTokens, outputTokens, cacheCreationTokens, cacheReadTokens: Int; var activeMs: Int; var totalTokens: Int { get }; var cacheHitFraction: Double? { get } }` (`cacheRead / (input + cacheCreation + cacheRead)`, `nil` when that sum is 0)
  - `enum ThreadItem: Identifiable { case user(id: UUID, text: String); case assistant(id: String, text: String); case tool(id: String, name: String, summary: String, isError: Bool?) }`
  - `struct TaskItem: Identifiable { let id: String; var kind: TaskKind; var description: String; var status: TaskStatus; var startedAt: Date?; var endedAt: Date?; var outputFile: String?; var summary: String? }`
  - `@MainActor @Observable final class SessionModel { var sessionID: String?; var model: String?; var items: [ThreadItem]; var isTurnRunning: Bool; var isLive: Bool; var tasks: [TaskItem]; var stats: SessionStats; var usage: [UsageWindow]; var lastError: String?; func recordUserMessage(_ text: String); func apply(_ event: EngineEvent) }`
  - `@MainActor final class SessionController { init(engine: any AgentEngine, request: SessionRequest); let model: SessionModel; func start() async; func send(_ text: String) async; func close() async }`

- [ ] **Step 1: Write the failing `SessionModelTests`** (each builds a model, applies events, asserts):
  - `followUpTurnStaysInSession`: sessionStarted("s1"), turnStarted(.user), assistantText, turnFinished, turnStarted(.agent), assistantText("m2", "done"), turnFinished → `sessionID == "s1"`, two assistant items, `isTurnRunning == false`, `stats.activeMs` = sum of both durations.
  - `taskLifecycle`: taskStarted(id "t1", kind .command) → one task `.running`; taskUpdated("t1", .completed, date) → `.completed`, `endedAt` set; taskFinished("t1", .completed, "/tmp/out", "ok") → still one row, `outputFile == "/tmp/out"`.
  - `outOfOrderTaskEventsMakeOneRow`: runningTasks([t1]) then taskStarted(t1) → one row; taskFinished("t9", .failed, nil, nil) with no start → a `t9` row `.failed`.
  - `runningListDropsStaleRunners`: tasks t1, t2 running; runningTasks([t2]) → t1 becomes `.ended` (unless already finished), t2 stays `.running`.
  - `statsAndCacheHit`: turnFinished(input 4, output 201, cacheCreation 48079, cacheRead 43951, 1698 ms) → `totalTokens == 92235`, `cacheHitFraction` ≈ 43951/92034.
  - `planUsageReplaces`: two planUsage events → `usage` equals the second.
  - `endedStopsRunningWork`: a running task and an open turn, then failure("not signed in"), ended(1) → task `.stopped`, `isTurnRunning == false`, `isLive == false`, `lastError == "not signed in"`.
- [ ] **Step 2:** Run `swift test --filter SessionModelTests`. Expected: FAIL.
- [ ] **Step 3: Implement** the types and `apply`. Rules: `turnStarted` sets `isTurnRunning`; `turnFinished` clears it and adds usage to stats (`durationMs` nil adds 0); `sessionStarted` sets `isLive`; tasks keyed by id, merged in place, order of first sight; `taskStarted` on an existing row updates fields but never moves a finished status back to running; `toolResult` sets the matching tool item's `isError`.
- [ ] **Step 4:** Run. Expected: PASS.
- [ ] **Step 5: Write `SessionControllerTests`** with a `FakeEngine`/`FakeLiveSession` (events from an array, records sent text):
  - `sendRecordsUserMessageAndForwards`: `start()`, `send("hi")` → `model.items.first` is `.user` with "hi"; fake received "hi".
  - `eventsReachModel`: fake emits sessionStarted, turnStarted, assistantText → model reflects them (await until `model.items.count == 1` with a 2 s timeout).
- [ ] **Step 6:** Implement `SessionController`: `start()` opens the session and spawns a task that iterates `events` and calls `model.apply` on the main actor; `send` records then forwards; on open failure set `lastError`.
- [ ] **Step 7:** Run all package tests. Expected: PASS.
- [ ] **Step 8: Report.**

### Task 4: Decoding the Claude stream

**Files:**
- Create: `Packages/Sources/ClaudeEngine/Wire/NDJSONLineBuffer.swift`, `.../Wire/JSONValue.swift` (copy Clarc `Packages/Sources/ClarcCore/Models/JSONValue.swift`, keep its header, make it internal), `.../Wire/ClaudeWireEvent.swift`, `.../Wire/ClaudeEventMapper.swift`
- Test: `Packages/Tests/ClaudeEngineTests/NDJSONLineBufferTests.swift`, `ClaudeEventMapperTests.swift`

**Interfaces:**
- Consumes: `EngineEvent` and payload types (Task 3).
- Produces: `struct NDJSONLineBuffer { mutating func append(_ data: Data) -> [Data]; mutating func finish() -> Data? }`; `struct ClaudeEventMapper { mutating func userMessageSent() -> [EngineEvent]; mutating func map(line: Data) -> [EngineEvent] }` (decodes internally; undecodable lines return `[]`).

- [ ] **Step 1: Write the failing buffer tests:** `splitAndHugeLinesDecodeOnce` (one JSON line delivered in three chunks, then a 2 MB line in 64 KB chunks → exactly two complete lines, byte-identical); `emptyLinesIgnored`; `finishReturnsTrailingPartial`.
- [ ] **Step 2: Write the failing mapper tests** against `Fixtures/claude-background-bash-stdin-open.ndjson` (feed every line through one mapper, after `userMessageSent()`):
  - `backgroundBashFixtureEvents`: the event list contains, in order: `.turnStarted(.user)`, `.sessionStarted(id: "af0eb387-90b8-487a-bb42-d636fb099523", model: …)` (only once though the file has two `init` lines), `.toolCall(name: "Bash", summary: "sleep 8 && echo bg-done")`, `.runningTasks([bdftg20uy])`, `.taskStarted(id: "bdftg20uy", kind: .command)`, `.turnFinished` with `inputTokens 4, outputTokens 201, cacheCreationTokens 48079, cacheReadTokens 43951`, `.taskUpdated("bdftg20uy", .completed, …)`, `.taskFinished("bdftg20uy", .completed, outputFile: <path>, summary: <text>)`, `.runningTasks([])`, `.turnStarted(.agent)`, an `.assistantText` beginning "The background command finished", a second `.turnFinished`.
  - `planUsageFromRateLimitEvent`: the `rate_limit_event` line yields `.planUsage` with `five_hour` 0.0 and `seven_day` 0.05, `resetsAt` = Unix 1798210800 for `seven_day`.
  - `stdinClosedFixtureAlsoFinishesTask`: the closed fixture yields `.taskFinished(…, .completed, …)` and two `.turnFinished`.
  - `malformedLineIsSkipped`: `{"type":"assistant"` (truncated), then `{"type":"mystery"}`, then a valid `result` line → only the `.turnFinished`.
- [ ] **Step 3:** Run `swift test --filter ClaudeEngineTests`. Expected: FAIL.
- [ ] **Step 4: Implement.** Wire decoding covers `system` (subtypes `init`, `task_started`, `task_updated`, `task_notification`, `background_tasks_changed`; others ignored), `assistant` (`message.id`, content blocks `text`, `tool_use` with `id`/`name`/`input`, others ignored), `user` (`tool_result` blocks: `tool_use_id`, `is_error`), `result` (per-turn `usage`, `duration_ms`, `is_error`; `total_cost_usd` and `modelUsage` are cumulative, don't add them up), `rate_limit_event` (`rate_limit_info.unifiedWindows`). Mapper rules: first `init` → `sessionStarted`; any `assistant` while no turn is open → `turnStarted(.agent)` first; `result` closes the turn; `assistantText` id = `"\(message.id)#\(blockIndex)"`; tool summary = `input.command` for Bash, `input.file_path` for Read/Edit/Write, `input.description` for Agent/Task, else the tool name; `task_type` `local_bash` → `.command`, `local_agent` → `.subagent`, else `.other` (Task 6 confirms the subagent value); status strings `running`, `completed`, `failed`, `killed`/`stopped` map to the matching case, anything else `.ended`; times in ms → `Date`.
- [ ] **Step 5:** Run. Expected: PASS.
- [ ] **Step 6: Report.**

### Task 5: The long-lived Claude session

**Files:**
- Create: `Packages/Sources/ClaudeEngine/ClaudeArguments.swift`, `ClaudeLiveSession.swift`, `ClaudeEngine.swift`, `Packages/Tests/ClaudeEngineTests/Fixtures/fake-claude.sh`
- Test: `Packages/Tests/ClaudeEngineTests/ClaudeArgumentsTests.swift`, `ClaudeLiveSessionTests.swift`, `LiveClaudeTests.swift`

**Interfaces:**
- Consumes: `CLILocator` (Task 2), contract types (Task 3), `NDJSONLineBuffer` and `ClaudeEventMapper` (Task 4).
- Produces: `public struct ClaudeEngine: AgentEngine { public init(locator: CLILocator = .shared, executableOverride: URL? = nil, extraArguments: [String] = [], extraEnvironment: [String: String] = [:]) }` (the last three are for tests); descriptor `EngineDescriptor(id: .claude, displayName: "Claude", cliName: "claude")`. `enum ClaudeArguments { static func build(_ request: SessionRequest, newSessionID: String?, extra: [String]) -> [String] }`.

- [ ] **Step 1: Write the failing `ClaudeArgumentsTests`:** `newSession` → exactly `["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose", "--session-id", "<id>"]` plus `--model`, `--effort`, `--permission-mode` only when set, then `extra`; `resume` → `--resume <id>` and no `--session-id`.
- [ ] **Step 2: Write `fake-claude.sh`:** prints `$@` to stderr, reads one line from stdin, `cat`s the fixture named by `$FAKE_FIXTURE`, then `cat > /dev/null` until stdin closes and exits `${FAKE_EXIT:-0}`; if `FAKE_STDERR` is set it prints that to stderr and exits 1 before reading stdin.
- [ ] **Step 3: Write the failing `ClaudeLiveSessionTests`** (engine built with `executableOverride` = the script and `extraEnvironment` setting `FAKE_FIXTURE` etc.):
  - `streamsFixtureAndStaysOpenAfterResult`: open, send "go", collect events until the second `.turnFinished` → the same sequence as `backgroundBashFixtureEvents`; no `.ended` yet; then `close()` → the stream's last event is `.ended(exitCode: 0)`.
  - `writesUserMessageAsJSONLine`: the script variant that echoes its first stdin line to a temp file → the file holds `{"type":"user","message":{"role":"user","content":[{"type":"text","text":"go"}]}}` (keys in any order).
  - `exitsEarlyReportsFailureAndEnds`: `FAKE_STDERR="Not logged in"` → `.failure(message:)` containing "Not logged in", then `.ended(exitCode: 1)`.
- [ ] **Step 4:** Run. Expected: FAIL.
- [ ] **Step 5: Implement `ClaudeLiveSession`** as an actor: spawn via `Process` with `CLILocator.environment()`, cwd = `request.folder`; stdout `readabilityHandler` → buffer → mapper → `continuation.yield`; keep the last 4 KB of stderr; on termination yield `.failure(stderr tail)` when the exit code is non-zero and stderr isn't empty, then `.ended`, then finish the stream. `send` writes one JSON line and yields `mapper.userMessageSent()`. Stdin stays open after `result`. `close()` closes stdin, waits up to 5 s, then `terminate()`. `ClaudeEngine.open` generates a UUID for new sessions.
- [ ] **Step 6:** Run. Expected: PASS.
- [ ] **Step 7: Write `LiveClaudeTests.backgroundTaskEndToEnd`**, skipped unless `SHUTTLE_LIVE_TESTS=1`: real `claude`, model `haiku`, temp folder, `extraArguments: ["--allowedTools", "Bash"]`, the prompt used for the fixture ("Use the Bash tool with run_in_background=true to run: sleep 8 && echo bg-done. Then immediately reply with the single word started. Do not wait for it."). Within 90 s: a `.taskStarted`, a `.taskFinished(…, .completed, …)` and two `.turnFinished`.
- [ ] **Step 8:** Run `SHUTTLE_LIVE_TESTS=1 swift test --filter LiveClaudeTests`. Expected: PASS. Paste the event summary into the report.
- [ ] **Step 9: Report.**

### Task 6: Spike, the Claude control channel

A spike: it produces findings and fixtures, not shipped code. Throwaway scripts go in `.superpowers/spikes/` (ignored).

**Files:**
- Create: `docs/spikes/2026-12-claude-control-channel.md`; new scrubbed fixtures in `Packages/Tests/ClaudeEngineTests/Fixtures/` (paths under the home folder replaced with `/Users/me`; drop `hook_*` and `commands_changed` lines; keep only `type, subtype, session_id, uuid, model, cwd, permissionMode, claude_code_version, fast_mode_state, written_at` on `init`).

- [ ] **Step 1:** List candidate control messages from the installed CLI: `LC_ALL=C grep -aoE '"?(can_use_tool|set_permission_mode|set_model|interrupt|stop_task|rewind_files|rewindFiles|control_request|control_response|set_max_thinking_tokens)"?' "$(readlink -f "$(command -v claude)")" | sort | uniq -c`.
- [ ] **Step 2: Answer each question with a real run and a saved fixture,** recording the exact JSON sent and received:
  1. Permission prompts with `--permission-prompts host` (and `--permission-prompt-tool stdio` if needed): request shape; allow, deny, and allow-for-session responses.
  2. Host-to-CLI control: interrupt, set model, set permission mode, set effort, stop a background task, rewind files to a user message (needs `fileCheckpointingEnabled`?). For each: works / doesn't, and the message.
  3. A user message written to stdin mid-turn: queued for the next turn, or folded into the current one?
  4. Events for a background subagent (`task_type` value), a failing background command, and a stopped task.
  5. `--permission-mode auto` with no terminal: does it run, and what happens on a prompt?
  6. Whether the live process can answer `/context` (for the meter) or report available models.
- [ ] **Step 3:** Write the findings doc: one section per question with the verdict, the wire messages, the fixture file name, and the consequence for Plans 2–7 (for example "permissions: use host prompts, not the HTTP hook server").
- [ ] **Step 4: Report** the verdicts to Chris in plain words.

### Task 7: A plain window that proves it end to end

**Files:**
- Create: `Shuttle/Views/RootView.swift`, `DevThreadView.swift`, `DevActivityView.swift`
- Modify: `Shuttle/ShuttleApp.swift`

**Interfaces:**
- Consumes: `SessionController`, `SessionModel` (Task 3), `ClaudeEngine` (Task 5).

- [ ] **Step 1:** `RootView`: when no folder is chosen, a "Choose folder…" button (`NSOpenPanel`, directories only). Once chosen, if `ClaudeEngine().availability()` is `.missing`, show "Claude Code isn't installed (looked for `claude`)." Otherwise create a `SessionController` with permission mode `auto` and show an `HSplitView` of `DevThreadView` and `DevActivityView`. Closing the window calls `close()`.
- [ ] **Step 2:** `DevThreadView`: a scrolling list of `ThreadItem`s (user text, assistant text, tool rows as "name: summary" with a red mark when `isError == true`), a "Working…" line while `isTurnRunning`, `lastError` in red, and a text field with Send (Return sends).
- [ ] **Step 3:** `DevActivityView` (fixed 300 pt): tasks (description, kind, status, elapsed or duration), then "This session" (Tokens, Cache hit as a percent or "—", Active), then plan usage (window name, percent, reset time).
- [ ] **Step 4:** Run `scripts/build.sh && open build/Shuttle.app`. Pick a scratch folder. Send the Task 5 prompt. Expected: the Bash tool row; "started"; one task running, then completed about 8 s later; a second reply arrives by itself; Tokens and Active go up after each reply; plan usage shows two windows. If `auto` doesn't run commands non-interactively (Task 6 Q5), use the mode the spike recommends and note it.
- [ ] **Step 5:** Screenshot the window after the follow-up reply into the report.
- [ ] **Step 6: Report.** Plan 1 is done when Steps 4–5 pass and all package tests pass.

---

## The plans after this one

Each gets its own plan once the one before it is done, because Task 6's findings decide their details.

2. **Controls and permissions:** permission approvals and agent questions through the mechanism Task 6 picks; interrupt; switching model, effort and permission mode in place; send while working; stop a task.
3. **Thread and sidebar:** port Clarc's markdown, syntax highlighting, diffs, tool rows, work summary and density; streaming text; the project/session sidebar with search, history from the CLI's session files, rename and delete; the changed-files card with Undo.
4. **Message box and menus:** the + menu, model picker, folder menu, attachments with auto-preview, slash-command autocomplete, per the mockup.
5. **Activity panel and notifications:** the designed Background tasks and Usage sections (including This session and Lines), quit-with-work-running, idle shutdown, saved task lists and stats, notifications.
6. **Codex engine:** one app-server connection per session on the same contract: models, approvals, history via `thread/list` and `thread/read`, token usage for the meter, tasks and plan usage where reported.
7. **Context meter, Settings, polish:** the `/context` breakdown popover, the one-page Settings, light and dark, final visual pass against the mockup.
