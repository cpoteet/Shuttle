# Shuttle Plan 5: Activity Panel Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The Activity panel from the mockup (312 pt, toggled from a title-bar "Tasks" button with the running count): Claude's checklist first, then Background tasks (running cards, finished rows, stop, output and transcript links), then Usage (plan limits per window, then This session). Running tasks also show as chips in the reply that started them. Around it: This session stats rebuilt from history, the task list saved per session, plan usage kept app-wide, idle shutdown of live processes, notifications, a quit confirmation, and a sweep of unused attachment files. Plan 2's `DevActivityView` goes away.

**Architecture:** `ShuttleCore` gains agent-neutral types for task progress and output, the checklist, plan usage and session notices, and the session model applies them. `SessionController` learns to suspend an idle session back to "no process" and resume it on the next send. `Workspace` keeps plan usage app-wide, saves task lists, runs the idle check and reports notices. `ClaudeEngine` decodes the richer task events, `get_usage`, the CLI's checklist store and the history's token counts, and reads subagent transcripts. `ShuttleUI` holds the panel, its formatting and the output viewer; the app wires the toolbar, notifications and quit.

**Tech Stack:** Swift 6.4 toolchain, SwiftUI with AppKit where needed, macOS 15+, local Swift package (tools 6.2), swift-testing, UserNotifications. Apple frameworks only.

**Spec:** `docs/superpowers/specs/2026-12-19-shuttle-design.md` (goals 2, 2a; "Session core" Tasks, Session stats, Task list lifetime, Quitting, Notifications; "Interface" Window, Activity panel, Thread). Mockup: https://claude.ai/artifact/KrqmjNF3zfkhRbWo3c8GBV, local copy `.superpowers/mockup/Main.dc.html` (git-ignored; the `<aside aria-label="Activity">` block and the chips under "Started both in the background" give sizes, colors and copy). Captures: `docs/spikes/2026-12-claude-control-channel.md` **Q13 is this plan's capture section** (Q4 and Q8 before it). Why the code is the way it is: `docs/notes/implementation-notes.md`. Ledger and rulings: `.superpowers/sdd/2026-12-20-shuttle-05-activity-panel/progress.md`.

## Global Constraints

- Folder `~/Documents/Claude/Shuttle`, git branch `main`. macOS 15.0 minimum; Swift 6 language mode; App Sandbox off; Hardened Runtime on. No third-party dependencies.
- **Layer rule:** `ShuttleCore`, `ShuttleUI` and the app never mention a specific CLI, its tool names, commands, modes, flags, file layout or wire format. Views may display names and text that came from an engine, never branch on them. Paths to output and transcripts are opaque `URL`s an engine supplies.
- **Comment rule (Chris):** no comment by default; add one only when naming and structure can't make the code clear. One line at most. Anything longer goes in `docs/notes/implementation-notes.md` under a heading, and the code may point at it in one line (`// See docs/notes/implementation-notes.md#idle-shutdown`). Never restate what the code does. Never narrate the change or the conversation ("new", "fixed", "as requested", "ported"). `// MARK: -` labels are fine. The Clarc origin header is exempt.
- **Clarc files:** a file copied or adapted from Clarc starts with `// Copied from Clarc (https://github.com/ttnear/Clarc), <Clarc path>, Apache License 2.0. Changed: <what, in a few words>.`
- **No commits:** never commit, never change git state. Each task ends with "Report".
- **Real CLI data is off limits to tests:** no test reads, writes or deletes anything under the real `~/.claude`. Every path into CLI storage (projects root, tasks root) takes an injectable root. Fixtures only.
- Real-CLI runs unset every `CLAUDE*`, `ANTHROPIC*` and `MCP_*` variable and run in scratch folders under `.superpowers/spikes/runs/`, on `--model haiku`. Stop only processes you started, by PID; never `pkill claude`.
- Display settings never change what the agent sees.
- Never read, keep or log `initialize.account` fields other than `subscriptionType`, nor `get_usage`'s `behaviors`, billing or dollar fields.
- **Chris's decisions (2026-12-20):** the checklist is the first section of the panel, then Background tasks, then Usage; the checklist section is hidden when the session has none. Tokens and Cache hit count the main thread only. This session stats are rebuilt from history at every load, never saved; the task list is saved.
- Copy (mockup and rulings): panel title "Activity"; sections "Checklist", "Background tasks", "Usage"; group labels "Running · 2", "Finished · 4" (uppercase in the view); "No background tasks"; card links "View transcript →", "View output →"; stop button accessibility "Stop <title>"; usage header "Plan usage limits · Max" ("Plan usage limits" with no plan name), link "See all →"; window rows "5-hour limit", "Weekly · all models", "Weekly · Fable"; reset lines "Resets at 1:00 PM" (today), "Resets Dec 25, 10:00 AM" (other days); "This session" rows "Tokens", "Cache hit", "Active", "Lines"; staleness "Updated 12m ago"; no reading yet "No usage reading yet"; title-bar button "Tasks" with a count badge; quit "2 tasks still running. Quit and stop them?" / "1 task still running. Quit and stop it?" with "Quit" and "Cancel".
- Parked as plausible but unverified, not findings unless reproduced: SIGKILL escalation hitting only the CLI; pipe readers held by a grandchild; a turn left open after a failed stdin write; a partly unreadable background-task list; a control that times out but is written later; a control overtaking a queued message; the interrupt flag not cleared on a rejected interrupt; the Plan 3 and Plan 4 parked items in their rulings files.

## Review Focus

1. **The panel never shows a task as running after it ended**, and never shows work it shouldn't: a foreground command or a subagent-owned command never becomes a row (not even an `.other` row from a later event); a stopped task ends from the CLI's task events, not the stop reply; a suspend or session end closes nothing that was running because suspend refuses while anything runs. Tests: Task 2 `foregroundCommandEventsEmitNothing`, `subagentOwnedTaskEventsEmitNothing`; Task 1 `stopEndsRowOnlyFromTaskEvents`; Task 4 `suspendRefusedWhileAnythingRuns`.
2. **Live and history agree on This session:** the same session gives the same Tokens, Cache hit and Lines from the live fixture and from its history file, and Active within one second. Tests: Task 3 `historyStatsMatchLiveResults` (`claude-p5-usage-turns.ndjson` vs `claude-p5-history-usage.jsonl`).
3. **Idle shutdown then send:** after a suspend, a send resumes the same session id with the thread intact, no error, no "session has ended", and a send that lands during the suspend is delivered exactly once after the reopen. Tests: Task 4 `sendAfterSuspendResumesSameSession`, `sendDuringSuspendIsDeliveredOnce`, `newSessionSuspendsToResume`.
4. **Notices fire only when they should:** a reply that was interrupted, a task the user stopped, a foreground subagent finishing mid-turn and a suspend give no notice; a finished reply, a background task completed or failed, and a new approval or question each give one. Tests: Task 4 `noticesForReplyTaskAndApproval`, `noNoticeForInterruptStopOrSuspend`.
5. **Checklist accuracy:** two steps in progress both read active, a deleted step disappears, a subagent-created step appears, "updated" is the newest task file's time (not `.lock`), and a session whose store is gone falls back to the history's tool results. Tests: Task 2 `checklistFromStore`, Task 3 `checklistFallsBackToHistoryReplay`.

## Execution notes for the controller

- Ledger: `.superpowers/sdd/2026-12-20-shuttle-05-activity-panel/progress.md` (git-ignored); `pkg.sh snap` / `pkg.sh diff LABEL BASETREE` there.
- Every implementer and reviewer runs on Opus; the final whole-plan review runs on Fable.
- Task reviews by risk: review Tasks 1 (contract every later task and Plan 6 build on), 2 (wire formats), 3 (history and live agree), 4 (controller concurrency: suspend), 5 (workspace persistence, timers). Skip 6, 7, 8 (UI and wiring; the window run in Task 9 and the final review cover them).
- Order and parallelism: 1 → (2 ∥ 6) → (3 ∥ 4) → (5 ∥ 7) → 8 → 9. Parallel pairs touch disjoint files except `docs/notes/implementation-notes.md` (each adds its own headings).
- Tests: `cd Packages && swift test`. App: `scripts/build.sh`.

---

## File structure

```
Packages/Sources/ShuttleCore/
  Engine/EngineEvent.swift        T1: TaskSnapshot.isBackground, TaskProgress, TaskOutput, PlanUsage, UsageWindow, Checklist, TurnUsage.tokensKnown, events
  Engine/ThreadTypes.swift        T1: ToolKind.checklist
  Engine/AgentEngine.swift        T1: EngineDescriptor.usagePageURL, AgentEngine.transcript(_:)
  Session/SessionModel.swift      T1: TaskItem fields + Codable, checklist, stats, restoreTasks, running counts; T4: suspend hooks
  Session/SessionStats.swift      T1: tokensKnown, lines
  Session/SessionNotice.swift     T4 (create)
  Session/SessionController.swift T4: suspend, lastActivityAt, notices, onPlanUsage, onTasksChanged, read-only
  Activity/TaskLogTail.swift      T6 (create)
  Workspace/Workspace.swift       T5: plan usage, task store, idle check, running work, notices, transcript controller
  Workspace/ActivityStore.swift   T5 (create): usage.json, tasks/<id>.json
  Attachments/AttachmentIntake.swift   T5: removeStoredFiles(olderThan:)
Packages/Sources/ClaudeEngine/
  Wire/ClaudeWireEvent.swift, Wire/ClaudeEventMapper.swift, Wire/ClaudeTools.swift   T2
  Wire/ClaudeUsage.swift          T2 (create): get_usage and rate_limit_event → PlanUsage
  Wire/ClaudeChecklistStore.swift T2 (create): read <tasks root>/<session id>/
  ClaudeLiveSession.swift, ClaudeEngine.swift, Wire/ClaudeControl.swift, Wire/ClaudeInitialize.swift   T2
  History/ClaudeHistoryReader.swift   T3: usage per message id, checklist at load, transcript mode
  ClaudeEngine.swift              T3: transcript(_:)
Packages/Sources/ShuttleUI/
  Activity/ActivityFormat.swift, ActivityPanel.swift, ChecklistSection.swift, TaskSections.swift, UsageSection.swift   T6
  Activity/TaskOutputSheet.swift  T7
  Thread/ThreadRows.swift, ThreadView.swift, TaskChipsView.swift (create), WorkSummary.swift, ChangedFilesCard.swift   T7
Shuttle/ShuttleApp.swift, Shuttle/Views/MainWindow.swift, Shuttle/Services/NotificationService.swift (create)   T8
Shuttle/Views/DevActivityView.swift   T8 (delete)
```

---

### Task 1: Contract and model for tasks, checklist, plan usage and stats

**Files:**
- Modify: `Packages/Sources/ShuttleCore/Engine/EngineEvent.swift`, `Engine/ThreadTypes.swift`, `Engine/AgentEngine.swift`, `Session/SessionModel.swift`, `Session/SessionStats.swift`
- Modify (compile only): `Packages/Sources/ClaudeEngine/**` call sites, `Shuttle/Views/DevActivityView.swift` (drop its plan-usage section; Task 8 deletes the file), every test that builds these types
- Test: `Packages/Tests/ShuttleCoreTests/SessionModelTests.swift`, `ActivityContractTests.swift` (create)
- Notes: `docs/notes/implementation-notes.md` — update "Running-tasks list ends only listed rows" and "Task status precedence"; add "Task rows", "Checklist", "Plan usage", "Session stats"

**Interfaces:**
- Produces (all `public`, `Sendable`, `Equatable`; the ones marked Codable are saved to disk by Task 5):
  - `TaskSnapshot` gains `isBackground: Bool` (init parameter, default `true`).
  - `enum TaskOutput: Codable { case log(URL), transcript(URL) }` — a plain-text log Shuttle tails itself, or a transcript only the engine can read.
  - `struct TaskProgress { id: String; activity: String?; output: TaskOutput? }`; event `case taskProgress(TaskProgress)` (nil fields leave the row's value alone).
  - `enum UsageSeverity: Codable { case normal, warning, critical }`; `struct UsageWindow: Codable { key: String; title: String; fraction: Double; resetsAt: Date?; severity: UsageSeverity }` (replaces today's `UsageWindow`).
  - `struct PlanUsage: Codable { planName: String?; windows: [UsageWindow]; readAt: Date; isComplete: Bool }` and `func merged(onto older: PlanUsage?) -> PlanUsage`: a complete reading replaces; a partial one replaces windows by `key`, keeps the older windows it lacks (in their order, new keys appended), and keeps the older `planName` when its own is nil. Event `case planUsage(PlanUsage)` replaces `planUsage([UsageWindow])`.
  - `enum ChecklistStatus: Codable { case pending, active, done, other(String) }`; `struct ChecklistItem: Identifiable { id: String; title: String; activeTitle: String?; status: ChecklistStatus; owner: String?; blockedBy: [String] }`; `struct Checklist { items: [ChecklistItem]; updatedAt: Date? }`; event `case checklist(Checklist)`.
  - `TurnUsage` gains `tokensKnown: Bool` (init parameter, default `true`).
  - `ToolKind.checklist`.
  - `EngineDescriptor` gains `usagePageURL: URL?` (init parameter, default nil).
  - `AgentEngine` gains `func transcript(_ output: TaskOutput) async throws -> [HistoryEntry]` (engines that keep none throw).
  - `TaskItem` gains `isBackground: Bool`, `activity: String?`, `output: TaskOutput?`, and is `Codable`; `TaskKind`, `TaskStatus` become `Codable`.
  - `SessionStats` gains `tokensKnown: Bool = true`, `linesAdded: Int = 0`, `linesRemoved: Int = 0`.
  - `SessionModel`: `public internal(set) var checklist: Checklist?`; `public var runningTasks: [TaskItem]` (status `.running`); `public var runningWorkCount: Int` = running tasks, plus 1 when a turn runs and no running task is a foreground one; `public func restoreTasks(_ saved: [TaskItem])`; `model.usage` is removed (plan usage moves to the workspace in Task 5; the model ignores `.planUsage`, the controller forwards it in Task 4).

- [ ] **Step 1: Write the failing tests** in `ActivityContractTests.swift` and `SessionModelTests.swift`:
  - `partialPlanUsageKeepsMissingWindows`: older complete reading with keys `session`, `weekly_all`, `weekly_scoped:fable`; a partial reading with `session` (0.8) and `weekly_all` merged onto it keeps three windows in the old order, `session` at 0.8, and the older plan name.
  - `completePlanUsageReplaces`: a complete reading without `weekly_scoped:fable` drops it.
  - `taskProgressSetsActivityAndOutput`: `.taskStarted` then `.taskProgress(id, activity: "Reading a.swift", output: .transcript(url))` sets both; a later progress with `activity: nil` keeps the activity.
  - `stopEndsRowOnlyFromTaskEvents`: `noteStopRequested` leaves the row running; `.taskUpdated(…, .stopped, endedAt)` ends it.
  - `foregroundTaskIsNotEndedByList`: a running `isBackground: false` row stays running through `.runningTasks([])`.
  - `checklistEventReplacesChecklist`, and `emptyChecklistIsKept` (an empty list is not nil; the view hides it).
  - `historyStatsSurviveLoad`: `loadHistory` with two `.turnFinished` events (tokens 10/20/30/40 and 1/2/3/4, durations 1000 and 500) leaves `stats.totalTokens == 110`, `activeMs == 1500`, `tokensKnown == true`; with one `tokensKnown: false` turn, `tokensKnown == false` and the known counts still add.
  - `linesCountEachToolResultOnce`: a tool result with a file change of +3/−1 applied, then the same result applied again, gives `linesAdded 3, linesRemoved 1`; history replay gives the same.
  - `runningWorkCountsForegroundSubagentOnce`: an open turn with one running foreground subagent counts 1; an open turn with one background command counts 2; no turn and one background task counts 1.
  - `restoreTasksAddsMissingAndEndsRunning`: restoring `[a running, b completed]` onto a model with `b` already present adds `a` as `.ended` (end date kept if it had one) and leaves `b` as it was.
  - `taskItemRoundTripsThroughJSON` (output `.log` and `.transcript`, every status).

- [ ] **Step 2: Run them to verify they fail.** `cd Packages && swift test --filter "ActivityContractTests|SessionModelTests"` — fails to compile.

- [ ] **Step 3: Implement the types and the model changes.** `loadHistory` keeps the stats the replay built (no reset). Lines are counted in `apply(.toolResult)` only when the call had no result yet. `apply(.planUsage)` does nothing in the model. Fix every call site so `swift test` and `scripts/build.sh` compile (ClaudeEngine maps today's rate-limit windows to the new `UsageWindow` with `key` = wire name and `title` = wire name until Task 2; `transcript(_:)` throws in `ClaudeEngine` and test fakes until Task 3). Write the notes headings named above.

- [ ] **Step 4: Run all tests and the build.** `cd Packages && swift test` — all pass; `scripts/build.sh` — succeeds with 0 warnings.

- [ ] **Step 5: Report.**

---

### Task 2: Claude wire: task rows, activity, output, checklist store, plan usage

**Files:**
- Modify: `Packages/Sources/ClaudeEngine/Wire/ClaudeWireEvent.swift`, `Wire/ClaudeEventMapper.swift`, `Wire/ClaudeTools.swift`, `Wire/ClaudeControl.swift`, `Wire/ClaudeInitialize.swift`, `ClaudeLiveSession.swift`, `ClaudeEngine.swift`
- Create: `Wire/ClaudeUsage.swift`, `Wire/ClaudeChecklistStore.swift`
- Test: `Packages/Tests/ClaudeEngineTests/TaskEventTests.swift`, `ChecklistStoreTests.swift`, `PlanUsageTests.swift` (create)
- Notes: add "Task events", "Checklist store", "Plan usage from the CLI"

**Interfaces:**
- Consumes: Task 1 types.
- Produces: `ClaudeEngine.init` gains `tasksRoot: URL = defaultTasksRoot` (`~/.claude/tasks`) and `descriptor.usagePageURL = https://claude.ai/settings/usage`. `ClaudeChecklistStore.read(sessionID: String, root: URL) -> Checklist?` (nil when the folder is missing; used by Task 3 too). `ClaudeUsage.planUsage(fromGetUsage: JSONValue, readAt: Date) -> PlanUsage?` and `ClaudeUsage.planUsage(fromRateLimit:readAt:) -> PlanUsage?`.

Rules (from Q13 and the ledger rulings R1, R6–R9):
- **Rows:** a `task_started` with `owned_by_subagent: true`, or with `task_type: "local_bash"` and `is_backgrounded: false`, is hidden: the mapper remembers its id and drops every later event for it (`task_updated`, `task_notification`, `task_progress`, list entries), so no row ever appears. Every other task maps with `isBackground` from `is_backgrounded` (missing → true). A `background_tasks_changed` entry whose id is hidden is left out of the list.
- **Activity:** `task_progress.description` → `.taskProgress(activity:)`.
- **Output:** a Bash `tool_result` whose `tool_use_result.backgroundOutputPath` is set gives `.log(URL)` for the task with that `tool_use_id`; emit `.taskProgress(output:)` once both the path and the task are known, in whichever order they arrive. A `local_agent` task gets `.transcript(<projects dir for the session's folder>/<session id>/subagents/agent-<task_id>.jsonl)` at `task_started` (use `ClaudeProjectDirectory`'s naming).
- **Checklist:** `TaskCreate`, `TaskUpdate`, `TaskGet`, `TaskList` map to `ToolKind.checklist`. The live session re-reads the store (`<tasksRoot>/<session id>/`) after any tool result for a `TaskCreate`/`TaskUpdate` call, main thread or subagent (remember tool names from subagent `tool_use` lines even though their rows are skipped), and after every `result`; it emits `.checklist` only when the read differs from the last one. Read the store off the stdout reader's path (a detached read that emits through the session's normal emit).
- **Store read:** every `<n>.json`, ordered by numeric id; `status` pending → `.pending`, in_progress → `.active`, completed → `.done`, anything else `.other(raw)`; `subject` → title, `activeForm` → activeTitle, `owner`, `blockedBy`. `updatedAt` = newest modification time of the `*.json` files and `.highwatermark` (never `.lock`). An unreadable file is skipped. A folder with no task files gives an empty list.
- **Plan usage:** after the `initialize` reply and after every `result`, send `{"subtype":"get_usage"}` as an unwaited control (never on the send-order chain, never counted busy, a failure or error reply ignored). Map `rate_limits.limits[]`: kind `session` → key `session`, title "5-hour limit"; `weekly_all` → `weekly_all`, "Weekly · all models"; `weekly_scoped` → key `weekly_scoped:<scope_key or display_name lowercased>`, title "Weekly · <scope.model.display_name>"; fraction = `percent_precise ?? percent` / 100; `resets_at` ISO-8601; severity from `severity` (`warning`, `critical`, else normal). Plan name from `subscription_type`, display-cased with any leading "Claude " removed ("max" → "Max", "Claude Max" → "Max"); `initialize.account.subscriptionType` gives the same name when `get_usage` hasn't answered. These readings are complete. A `rate_limit_event` maps `five_hour` → key `session`, `seven_day` → `weekly_all` with the same titles, severity from `status` (`allowed` normal, `allowed_warning` warning, `rejected` critical), and is partial. Never decode `behaviors` or dollar fields.

- [ ] **Step 1: Write the failing tests**, replaying fixtures through the mapper or `fake-claude.sh` as the existing engine tests do:
  - `foregroundCommandEventsEmitNothing` (`claude-p5-stop-foreground-bash.ndjson`: no `taskStarted`/`taskUpdated`/`taskFinished`/`taskProgress` for `bw97hxekm`).
  - `subagentOwnedTaskEventsEmitNothing` (`claude-background-subagent.ndjson` `blrnvbw1g`; `claude-p5-subagent-nested-background-bash.ndjson`: the nested id is absent from `.runningTasks` lists too).
  - `foregroundSubagentIsAForegroundRow` (`claude-p5-foreground-subagent-activity.ndjson`: `isBackground == false`, activity lines in order, transcript URL under the injected projects root).
  - `backgroundCommandGetsLogOutput` (`claude-p5-background-bash-output.ndjson`: `.log` with the fixture's path).
  - `checklistFromStore` (copy `Fixtures/claude-p5-task-store/<id>/` to a temp root; touch `.lock` to a later date; read gives ids 1, 2, 4, 5 in order, 4 has `activeTitle "Listing files"`, `owner "main"`, `blockedBy ["1"]`, `updatedAt` = 5.json's mtime, not `.lock`'s); `missingStoreReadsNil`; `twoActiveStepsBothActive` (a temp store with two `in_progress` files).
  - `checklistToolsAreChecklistKind` (all four names).
  - `liveSessionEmitsChecklistAfterTaskTools` (`claude-p5-checklist.ndjson` replayed with a temp tasks root holding a store; a `.checklist` event follows the first `TaskCreate` result, none is repeated for an unchanged read).
  - `getUsageMapsLimits` (`claude-p5-get-usage.ndjson`: plan "Max", three windows in order with titles above, session fraction 0.755, severity warning, complete).
  - `rateLimitIsPartial` (fraction 0.05 for `weekly_all` from `claude-background-bash-stdin-open.ndjson`).
  - `getUsageIsSentAfterInitializeAndResult` (the `.sent` lines of a fake run contain `get_usage` after `initialize` and after a `result`; a send right after a `result` is written before the `get_usage` reply arrives).
  - `subscriptionTypeOnly`: an `initialize` reply with `email` and `organization` yields only the plan name (no other account value in any event).

- [ ] **Step 2: Run them to verify they fail.** `cd Packages && swift test --filter "TaskEventTests|ChecklistStoreTests|PlanUsageTests"`.

- [ ] **Step 3: Implement** the decoder fields, mapper rules, `ClaudeUsage`, `ClaudeChecklistStore` and the live session's checklist reads and `get_usage` sends as stated above. Existing task tests must still pass unchanged except where a fixture's foreground command used to make a row (update those expectations and say which in the report).

- [ ] **Step 4: Run all tests.** `cd Packages && swift test` — all pass, 0 warnings.

- [ ] **Step 5: Report.**

---

### Task 3: Claude history: stats, checklist at load, subagent transcripts

**Files:**
- Modify: `Packages/Sources/ClaudeEngine/History/ClaudeHistoryReader.swift`, `ClaudeEngine.swift`
- Test: `Packages/Tests/ClaudeEngineTests/HistoryStatsTests.swift`, `TranscriptTests.swift` (create)
- Notes: update "Reading the CLI's session history"; add "Stats from history", "Subagent transcripts"

**Interfaces:**
- Consumes: Task 1 types; Task 2 `ClaudeChecklistStore.read(sessionID:root:)`.
- Produces: `ClaudeEngine.transcript(_:)` returns entries for `.transcript(url)` (throws for `.log`); `history(of:in:)` ends with a `.checklist` event when the session has one.

Rules:
- **Tokens:** each turn's `turnFinished` carries the sum of `message.usage` (input, output, cache creation, cache read) over the turn's non-sidechain assistant lines, counting each `message.id` once. A turn with an assistant line that has no readable usage gets `tokensKnown: false`. Duration stays as today (timestamps).
- **Checklist at load:** `ClaudeChecklistStore.read` for the session id under the engine's `tasksRoot`; when that is nil, replay the history's main-thread checklist calls: a `TaskCreate` result's `task.id` with subject, description and activeForm from the call's input; a `TaskUpdate` with `success: true` applies `statusChange.to` (`deleted` removes the item) and takes every other name in `updatedFields` from the call's input (`addBlockedBy` appends to `blockedBy`); `success: false` changes nothing; a `TaskList` result replaces the whole list with its `tasks`. `updatedAt` = timestamp of the last line that changed the list. Results are matched to calls by tool_use id, not arrival order. No checklist call at all → no event.
- **Transcript mode:** the same reader, but it accepts `isSidechain: true` lines and has no title, compaction or chip work; the transcript's first user line is the subagent's prompt.

- [ ] **Step 1: Write the failing tests:**
  - `historyStatsMatchLiveResults`: the per-turn token sums from `claude-p5-history-usage.jsonl` equal the `result.usage` sums of `claude-p5-usage-turns.ndjson` (compute the expected numbers from the live fixture in the test, not by hand), and the Lines and Cache hit a `SessionModel` builds from each agree; Active within 1000 ms.
  - `splitMessageCountedOnce`: two assistant lines with one `message.id` count once.
  - `missingUsageMarksTokensUnknown`.
  - `checklistLoadsFromStore` (temp root holding the fixture store; `history(of:)` ends with that checklist).
  - `checklistFallsBackToHistoryReplay` (`claude-p5-history-checklist.jsonl`, empty tasks root: final list has #1, #2 done, #3 gone, #4 with subject "List all files with ls -la", activeTitle "Listing files", blockedBy ["1"]; parallel out-of-order results apply to the right ids; the unknown-id update changes nothing).
  - `transcriptReadsSidechainLines` (`claude-p5-subagent-transcript.jsonl` through `ClaudeEngine.transcript(.transcript(url))`: a user prompt, tool rows and the final text in order).
  - `logOutputHasNoTranscript` (throws).

- [ ] **Step 2: Run them to verify they fail.** `cd Packages && swift test --filter "HistoryStatsTests|TranscriptTests"`.

- [ ] **Step 3: Implement** as stated. Existing history tests must still pass.

- [ ] **Step 4: Run all tests.** `cd Packages && swift test` — all pass, 0 warnings.

- [ ] **Step 5: Report.**

---

### Task 4: Controller: suspend and resume, notices, activity time, forwarding

**Files:**
- Modify: `Packages/Sources/ShuttleCore/Session/SessionController.swift`, `Session/SessionModel.swift`
- Create: `Packages/Sources/ShuttleCore/Session/SessionNotice.swift`
- Test: `Packages/Tests/ShuttleCoreTests/SessionSuspendTests.swift`, `SessionNoticeTests.swift` (create)
- Notes: update "Session controller lifecycle"; add "Idle shutdown" (the controller half), "Session notices"

**Interfaces:**
- Consumes: Task 1.
- Produces:
  - `public enum SessionNotice: Sendable, Equatable { case replyFinished(failed: Bool), taskFinished(title: String, failed: Bool), waiting(isQuestion: Bool) }`.
  - `SessionController`: `var onNotice: ((SessionNotice) -> Void)?`; `var onPlanUsage: ((PlanUsage) -> Void)?`; `var onTasksChanged: (() -> Void)?` (fires when `model.tasks` changed after applying events); `public private(set) var lastActivityAt: Date` (creation, each send, control, approval reply and applied event, from the injected `now`); `var canSuspend: Bool`; `func suspend() async -> Bool`; `public static func readOnly(engine: any AgentEngine, folder: URL, entries: [HistoryEntry]) -> SessionController` (model loaded, closed, `isReadOnly == true`); `public var isReadOnly: Bool`.

Rules:
- **Suspend** acts only when the session is open, not ended, not busy (`isBusy`), with no setting change still queued and no delivery in flight; it returns false otherwise and changes nothing. It closes the live session the way `close()` does, but afterwards the controller is idle again: `request.resumeSessionID` = the model's session id (a session Shuttle started with `newSessionID` switches to resuming; `onRequestChanged` fires), `newSessionID` nil; the model is not live, not ended, `canSend` true, keeps its thread, turns, tasks, checklist and stats, and gains no `lastError`. A send while the suspend's close runs is recorded and queued, and delivered once, after the next open. Nothing fires `onNotice` or `onTurnEnded` during a suspend.
- **Notices** come from applied events: a running turn that finishes `completed` or `failed` → `replyFinished` (none for `interrupted`); a background task row moving from running to `completed` or `failed` → `taskFinished(title: description, failed:)` (none for stopped, ended, or a foreground row); an approval id not seen before → `waiting(isQuestion:)` (true for the question kind). History loading never fires notices.
- `.planUsage` events go to `onPlanUsage`.
- A read-only controller's undo availability is nil.

- [ ] **Step 1: Write the failing tests** with the existing fake engine (extend it to record opens with their requests):
  - `suspendRefusedWhileAnythingRuns`: refused while a turn runs, a task runs, an approval waits, a message is queued or unanswered, a setting change is queued, or the session is opening; nothing changes.
  - `suspendKeepsThreadAndClearsProcess`: after suspend the engine's session got `close()`, the model keeps items, turns, tasks, stats and checklist, `isLive == false`, `hasEnded == false`, `canSend == true`, `lastError == nil`.
  - `sendAfterSuspendResumesSameSession`: the next send opens with `resumeSessionID` = the session id and delivers the message; the thread shows it once.
  - `newSessionSuspendsToResume`: a controller made with `newSessionID: "abc"` reopens with `resumeSessionID: "abc"`, `newSessionID: nil`.
  - `sendDuringSuspendIsDeliveredOnce`: a send issued while the fake's `close()` is still waiting is delivered exactly once to the reopened session.
  - `noticesForReplyTaskAndApproval` and `noNoticeForInterruptStopOrSuspend` (cases in the rules above, a foreground subagent finishing included).
  - `planUsageIsForwarded`, `tasksChangedFires` (on start, progress and finish; not on an unrelated text delta).
  - `readOnlyControllerShowsEntriesAndCannotSend`.

- [ ] **Step 2: Run them to verify they fail.** `cd Packages && swift test --filter "SessionSuspendTests|SessionNoticeTests"`.

- [ ] **Step 3: Implement** in `SessionController` (a suspending phase that returns to idle; the model gets one internal method that undoes the session end's close-out flags), keeping every existing controller test green.

- [ ] **Step 4: Run all tests.** `cd Packages && swift test` — all pass, 0 warnings.

- [ ] **Step 5: Report.**

---

### Task 5: Workspace: plan usage, saved task lists, idle check, running work, notices

**Files:**
- Modify: `Packages/Sources/ShuttleCore/Workspace/Workspace.swift`, `Attachments/AttachmentIntake.swift`
- Create: `Packages/Sources/ShuttleCore/Workspace/ActivityStore.swift`
- Test: `Packages/Tests/ShuttleCoreTests/WorkspaceActivityTests.swift` (create), `AttachmentIntakeTests.swift`
- Notes: update "Workspace" and "Attachment intake"; add "Saved task lists", "Idle shutdown" (the workspace half), "Plan usage" (storage part)

**Interfaces:**
- Consumes: Tasks 1 and 4.
- Produces:
  - `Workspace.planUsage: [EngineID: PlanUsage]` (observable; merged with `PlanUsage.merged(onto:)`; saved to `<storage>/usage.json`, loaded at init; an unreadable file is ignored).
  - `Workspace.runningWorkCount: Int` (sum of `model.runningWorkCount` over every hosted controller).
  - `public struct SessionNoticeEvent: Sendable, Equatable { ref: SessionRef; sessionTitle: String; agentName: String; notice: SessionNotice }` and `Workspace.onNotice: ((SessionNoticeEvent) -> Void)?`.
  - `Workspace.startIdleShutdown(after: Duration, checkEvery: Duration)` and `stopIdleShutdown()`: every `checkEvery`, each hosted controller with `canSuspend` and `lastActivityAt` at least `after` ago is suspended (uses the injected `now` and `sleep`).
  - `Workspace.transcriptController(for output: TaskOutput, of ref: SessionRef) async -> SessionController?` (nil when the engine throws).
  - `AttachmentIntake.removeStoredFiles(olderThan: Date)`.

Rules:
- **Saved task lists:** `<storage>/tasks/<session id>.json`, a JSON array of `TaskItem`, written (atomically, coalesced to at most once a second per session) when `onTasksChanged` fires and when a controller is suspended or closed; read after a history load in `controller(for:)` and passed to `model.restoreTasks`. At most the 200 most recent rows are kept, running rows always. Deleting a session or forgetting an unsaved one removes its file. A session with no saved file shows no tasks.
- `removeStoredFiles(olderThan:)` deletes files directly in the store whose modification date is earlier than the date, and nothing else.

- [ ] **Step 1: Write the failing tests:**
  - `planUsageMergesAndPersists`: a complete then a partial reading from a controller give the merged value; a new `Workspace` on the same storage loads it with its `readAt`.
  - `taskListSavedAndRestored`: tasks from a live fake session are saved; a new workspace's `controller(for:)` of that session shows them after its history, running ones as ended.
  - `deleteRemovesSavedTasks`.
  - `idleShutdownSuspendsOnlyIdleSessions`: with injected clock and sleep, a session idle past the limit is suspended, one with a running task or one active within the limit is not; `stopIdleShutdown` stops the checks.
  - `runningWorkCountSumsSessions`.
  - `noticesCarryRefTitleAndAgent`.
  - `transcriptControllerLoadsEntries` (fake engine returns entries).
  - `removeStoredFilesKeepsNewer` (in `AttachmentIntakeTests`).

- [ ] **Step 2: Run them to verify they fail.** `cd Packages && swift test --filter "WorkspaceActivityTests|AttachmentIntakeTests"`.

- [ ] **Step 3: Implement** `ActivityStore` (usage and task files) and the workspace changes.

- [ ] **Step 4: Run all tests.** `cd Packages && swift test` — all pass, 0 warnings.

- [ ] **Step 5: Report.**

---

### Task 6: The Activity panel view

**Files:**
- Create: `Packages/Sources/ShuttleUI/Activity/ActivityFormat.swift`, `ActivityPanel.swift`, `ChecklistSection.swift`, `TaskSections.swift`, `UsageSection.swift`; `Packages/Sources/ShuttleCore/Activity/TaskLogTail.swift`
- Test: `Packages/Tests/ShuttleUITests/ActivityFormatTests.swift`, `ActivityPanelSmokeTests.swift`; `Packages/Tests/ShuttleCoreTests/TaskLogTailTests.swift` (create)
- Notes: add "Activity panel"

**Interfaces:**
- Consumes: Task 1 types (`SessionModel`, `TaskItem`, `Checklist`, `PlanUsage`).
- Produces:
  - `public enum ActivityFormat` with `static func elapsed(seconds: Double) -> String` ("0:25", "1:48", "1:02:03"), `tokens(_: Int) -> String` (950 → "950", 1_250 → "1.3K", 812_400 → "812K", 4_200_000 → "4.2M", 16_600_000 → "16.6M"), `active(ms: Int) -> String` ("45s", "7m", "1h 12m"), `percent(_ fraction: Double) -> String` ("4%"), `lines(added: Int, removed: Int) -> String` ("+214 −38", U+2212), `resets(_ date: Date, now: Date, calendar: Calendar, locale: Locale) -> String`, `updated(_ date: Date, now: Date) -> String` ("Updated just now" under 1 min, "Updated 12m ago", "Updated 2h ago", "Updated Dec 18" past a day), `isStale(_ readAt: Date, now: Date) -> Bool` (older than 5 minutes).
  - `public struct AgentUsage: Identifiable { id: EngineID; agentName: String; usage: PlanUsage?; pageURL: URL? }`.
  - `public struct ActivityPanel: View` with `init(model: SessionModel, usage: [AgentUsage], focusedTaskID: Binding<String?>, onStop: @escaping (String) -> Void, onOpen: @escaping (TaskItem) -> Void, onClose: @escaping () -> Void)`.
  - `public enum TaskLogTail { static func lines(of url: URL, maxBytes: Int, count: Int) -> [String]? }` (nil when the file can't be read; reads only the last `maxBytes`; drops a partial first line when it cut one).

Layout (mockup `<aside aria-label="Activity">`): 312 pt wide, background #FBFBFC, left hairline; header 52 pt "Activity" + close button; a scroll view of collapsible sections (chevron button; collapsed state in `@AppStorage` keys `activity.checklist.collapsed`, `activity.tasks.collapsed`, `activity.usage.collapsed`).
- **Checklist** (hidden when `model.checklist` is nil or empty): header right side `ActivityFormat.updated`; one row per item: done ✓ (secondary text), active ◉ in the accent with `activeTitle ?? title`, pending ○, other ○ with the raw status as a trailing caption; every active item reads active.
- **Background tasks:** "Running · N" cards (white, 10 pt radius, hairline): spinner, title (monospaced for commands), elapsed `m:ss` updating each second, 24 pt stop button (disabled and "Stopping…" help while in `stoppingTaskIDs`); second line "Subagent · <activity>" for subagents, or for commands with a `.log` output the last two lines of `TaskLogTail` in a gray monospaced box (polled every second while the card shows); link "View transcript →" / "View output →" when `output` is set. "Finished · N" rows: 16 pt status dot (✓ green #2F7D4F completed, ! red #B42318 failed, ■ gray stopped, – gray ended), title, duration `m:ss`; the row opens the output when there is one. Empty: "No background tasks". Running and finished are newest first. `focusedTaskID` scrolls to and briefly highlights that card or row, then resets to nil.
- **Usage:** per `AgentUsage` (agent name shown above its group only when there are two or more): "Plan usage limits · <planName>" with "See all →" opening `pageURL`; per window: title and percent, 4 pt bar (accent; #C2410C at warning, #B42318 at critical), reset line; "Updated 12m ago" under the group when stale; "No usage reading yet" when `usage` is nil. Then "This session": Tokens and Cache hit ("—" when `tokensKnown` is false or there is nothing to divide), Active, Lines (green/red monospaced).

- [ ] **Step 1: Write the failing tests:** one `ActivityFormatTests` case per example above (dates with an `en_US_POSIX` locale, a fixed time zone and a fixed `now`: same day 13:00 → "Resets at 1:00 PM"; Dec 25 10:00 → "Resets Dec 25, 10:00 AM"); `TaskLogTailTests` `lastLinesOfGrowingFile`, `missingFileIsNil`, `cutLineIsDropped`; `ActivityPanelSmokeTests` hosting the panel in an `NSHostingView` with a model holding a checklist, two running tasks, three finished ones and a plan usage reading, and with an empty model (no crash; the empty model shows "No background tasks" and no checklist).

- [ ] **Step 2: Run them to verify they fail.** `cd Packages && swift test --filter "ActivityFormatTests|TaskLogTailTests|ActivityPanelSmokeTests"`.

- [ ] **Step 3: Implement** the formatting, the tail reader and the views.

- [ ] **Step 4: Run all tests.** `cd Packages && swift test` — all pass, 0 warnings.

- [ ] **Step 5: Report.**

---

### Task 7: Thread chips, hidden checklist calls, output and transcript sheet

**Files:**
- Modify: `Packages/Sources/ShuttleUI/Thread/ThreadRows.swift`, `ThreadView.swift`, `WorkSummary.swift`, `ChangedFilesCard.swift` (read-only: no Undo)
- Create: `Packages/Sources/ShuttleUI/Thread/TaskChipsView.swift`, `Packages/Sources/ShuttleUI/Activity/TaskOutputSheet.swift`
- Test: `Packages/Tests/ShuttleUITests/ThreadRowsTests.swift`, `WorkSummaryTests.swift`, `TaskOutputSheetSmokeTests.swift` (create)
- Notes: update "Thread rows"; add "Task chips", "Output and transcript sheet"

**Interfaces:**
- Consumes: Task 1 (`ToolKind.checklist`, `TaskItem`), Task 4 (`SessionController.isReadOnly`, `readOnly(…)`), Task 6 (`TaskLogTail`, `ActivityFormat.elapsed`).
- Produces:
  - `ThreadRow.taskChips(turnID: String, chips: [TaskChip])` with `public struct TaskChip: Identifiable, Equatable, Sendable { id: String; title: String; startedAt: Date?; isCommand: Bool }`.
  - `ThreadView.init(controller:density:onShowTask:)` with `onShowTask: @escaping (String) -> Void = { _ in }`.
  - `public struct TaskOutputSheet: View` with `init(task: TaskItem, isRunning: @escaping () -> Bool, loadTranscript: @escaping (TaskOutput) async -> SessionController?, onClose: @escaping () -> Void)`.

Rules:
- Checklist tool calls never show as rows in any density and are not counted in the work summary; a turn whose only tools are checklist calls gets no work row.
- A turn gets a chips row, right after its last item and before its changed-files card, listing the session's running **background** tasks whose `toolCallID` belongs to one of the turn's tool items (mockup chip: 30 pt capsule, #EEF1FD, spinner, title, elapsed). Clicking a chip calls `onShowTask(task.id)`. Finished tasks leave the chips row.
- The sheet (about 720 × 560): title and status line; `.log` shows the file's text (`TaskLogTail` with 256 KB, all lines) in a monospaced, selectable, scrollable view, refreshed every second while `isRunning()`; a missing file shows "The output is no longer available."; `.transcript` shows a `ThreadView` of the read-only controller (no composer, no Undo), reloaded every 3 s while running; Done closes.

- [ ] **Step 1: Write the failing tests:** `checklistCallsAreHidden` (all densities; `WorkSummaryTests` counts exclude them), `onlyChecklistToolsGiveNoWorkRow`, `runningBackgroundTaskGivesChipsRowInItsTurn` (placed before the changed-files row; a foreground task and a finished task give none), `chipsFollowTurnWhenToolIsFolded` (summary density), `readOnlyChangedFilesHasNoUndo`, `TaskOutputSheetSmokeTests` (log with a temp file, missing log, transcript with a read-only controller).

- [ ] **Step 2: Run them to verify they fail.** `cd Packages && swift test --filter "ThreadRowsTests|WorkSummaryTests|TaskOutputSheetSmokeTests"`.

- [ ] **Step 3: Implement.** Keep `ThreadPerfTests` within its budget.

- [ ] **Step 4: Run all tests.** `cd Packages && swift test` — all pass, 0 warnings.

- [ ] **Step 5: Report.**

---

### Task 8: App wiring: panel, toolbar, notifications, quit, idle start, sweep

**Files:**
- Modify: `Shuttle/ShuttleApp.swift`, `Shuttle/Views/MainWindow.swift`
- Create: `Shuttle/Services/NotificationService.swift`
- Delete: `Shuttle/Views/DevActivityView.swift` (and its entry in `Shuttle.xcodeproj` if the project lists files)
- Notes: update "Main window" and "Quitting the app"; add "Notifications"

**Interfaces:**
- Consumes: Tasks 4–7.

Rules:
- **Panel:** `SessionDetail` shows `ActivityPanel` (from `controller.model`, `workspace.planUsage` with the engine's display name and `usagePageURL`) on the right when `@AppStorage("activityPanelShown")` (default true) is on; `onStop` → `controller.stopTask(id:)`; `onOpen` → present `TaskOutputSheet` (transcripts through `workspace.transcriptController`); `onClose` turns it off. Chips (`onShowTask`) turn the panel on and set `focusedTaskID`.
- **Toolbar:** a primary-action toolbar item "Tasks" (sidebar-right icon as in the mockup) toggling the panel, with a blue count badge of the shown session's running tasks (`model.runningTasks.count`), hidden at 0.
- **Notifications:** `NotificationService` (`@MainActor`, owned by the app delegate) receives `workspace.onNotice`; it posts only while `NSApp.isActive` is false; it asks for authorization (alert, sound) the first time it has something to post; title = session title; bodies: "\(agent) finished." / "\(agent) stopped with an error." / "Finished: \(title)" / "Failed: \(title)" / "\(agent) needs your approval." / "\(agent) has a question."; `userInfo` holds the encoded `SessionRef`; clicking one activates the app, opens the window and selects that session.
- **Quit:** `applicationShouldTerminate` shows the confirmation when `workspace.runningWorkCount > 0` (copy in Global Constraints; "Quit" is the default button) and returns `.terminateCancel` on Cancel; quitting goes through today's `terminateAllNow()`.
- **Idle and sweep:** at launch the delegate calls `intake.removeStoredFiles(olderThan: launchDate)` and `workspace.startIdleShutdown(after: .seconds(idleSeconds), checkEvery: .seconds(60))`, where `idleSeconds` is 1200 unless the user default `ShuttleIdleShutdownSeconds` is set (for the window run).

- [ ] **Step 1: Build.** `scripts/build.sh` — succeeds with 0 warnings; `cd Packages && swift test` — all pass.
- [ ] **Step 2: Launch smoke.** Launch `build/Shuttle.app`, check the panel shows on an existing scratch session and the toolbar button toggles it; quit. No `claude` process of this run remains.
- [ ] **Step 3: Report.**

---

### Task 9: Real window run (controller)

Run by the controller with full-screen control (Shuttle and Finder granted; scratch sessions only, `--model haiku`, scratch projects under `.superpowers/spikes/runs/p5-window*`; screenshots to `.superpowers/verification/p5-*.png`). While full-screen control is held, use only the full-screen tools. `defaults write com.siolon.Shuttle ShuttleIdleShutdownSeconds 90` for the idle check, deleted afterwards.

- [ ] **Step 1: Panel.** Ask for a background command that prints for ~20 s and a background subagent: the toolbar badge counts both; running cards show elapsed, the command's last lines, the subagent's activity; chips in the reply; "View output →" tails live, "View transcript →" shows the subagent's thread; stopping one ends its row from the CLI's events; finished rows show status and duration; the follow-up reply lands in the same thread.
- [ ] **Step 2: Checklist.** Ask Claude to keep a task list for a three-step job: the Checklist section appears first, updates, shows "Updated …"; the thread shows no checklist rows.
- [ ] **Step 3: Usage.** Plan limits with plan name, bars and reset lines; This session numbers; relaunch: the same session from history shows the same Tokens, Cache hit and Lines, Active within a second; plan usage shows at launch with its "Updated" line once stale; the task list is still there.
- [ ] **Step 4: Idle, notifications, quit.** With the 90 s override: after the limit the session's `claude` process is gone (by PID), the thread stays, the next send resumes it. With Shuttle in the background: a reply and a task finishing each post a notification (Chris may need to allow notifications once); clicking one selects the session. Quit with a background task running: the confirmation shows; Cancel keeps it; Quit stops it and no `claude` of this run remains.
- [ ] **Step 5: Plan 4 carries** (real trackpad and wheel input): a slow scroll-up during a streaming reply stays put (W11); sending while scrolled up jumps to the end (W3); expanding a work row near the bottom keeps the row where it is (W10); `/model sonnet` with Esc then Return changes the model chip (W8); paste of a browser "Copy Image" (paste order files → text → image) — record what lands.
- [ ] **Step 6:** Record results in the ledger (`window-run-1.md`), fix waves as needed, re-check, then delete the idle override and quit Shuttle.

---

## Plans after this one

Unchanged from the earlier roadmaps, plus:
- **Plan 6:** Codex fills `PlanUsage` if its app-server reports ChatGPT plan limits (the panel groups by agent when two report); Codex background work maps onto `TaskSnapshot`/`TaskProgress` if the app-server reports it, else Codex sessions show no tasks; `transcript(_:)` for Codex throws unless it has one.
- **Plan 7:** Settings gains the notification switches (reply finished; background task finished or needs approval) and possibly the idle timeout; the context meter.
