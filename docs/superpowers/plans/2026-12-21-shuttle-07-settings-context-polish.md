# Shuttle Plan 7: Settings, Context Meter and Polish Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Finish Shuttle v1: a working context meter with its breakdown, a one-page Settings window with per-agent defaults and notification switches, a slash menu in sections, removable extra folders, one session listing per agent, and light/dark polish.

**Architecture:** What differs per agent goes into the engine contract first (context breakdown, listing many folders at once, an advisory line, who is asking for an approval). The workspace gains per-agent defaults and keeps its sidebar rows per project and agent. Both engines fill the contract, the UI tasks deliver views that take values and closures, and one last task wires them into the app.

**Tech Stack:** Swift 6.4 toolchain, SwiftUI with AppKit where needed, macOS 15+, local Swift package (tools 6.2), swift-testing. Apple frameworks only.

**Spec:** `docs/superpowers/specs/2026-12-19-shuttle-design.md`. Mockup: `.superpowers/mockup/Main.dc.html`, `PlusMenu.dc.html`, `ModelMenu.dc.html`, `FolderMenu.dc.html`. Captures: `docs/spikes/2026-12-claude-control-channel.md` **Q15** (and Q6, Q12, Q14) and `docs/spikes/2026-12-codex-app-server.md` **C20**; fixtures `claude-p7-*` and `codex-p7-*`. Why the code is the way it is: `docs/notes/implementation-notes.md`. Ledger and rulings: `.superpowers/sdd/2026-12-21-shuttle-07-settings-context-polish/progress.md`.

**Out of scope (decided, not gaps):** side chat (`/btw`); auto-preview of pasted URLs, paths and long text with its Settings toggles (spec goals 6 and 7: not in the scope Chris set for this plan, reported to him); the idle timeout in Settings (stays the hidden `ShuttleIdleShutdownSeconds` default); showing `/status` and `/memory` (they don't work the way Shuttle runs the CLI).

## Global Constraints

- Folder `~/Documents/Claude/Shuttle`, git branch `main`. macOS 15.0 minimum; Swift 6 language mode; App Sandbox off; Hardened Runtime on. No third-party dependencies.
- **Layer rule:** `ShuttleCore`, `ShuttleUI` and the app never mention a specific CLI, its tool names, commands, modes, flags, file layout or wire format. Views show names and text an engine supplied and never branch on them or on an engine id. The only place an engine module is named is the registration line in `Shuttle/ShuttleApp.swift`.
- **Nothing hard-coded that an agent reports, and nothing an agent reports is saved as the user's choice.** Settings defaults sit on top of the agent's own config. An unset default sends nothing.
- **Comment rule (Chris):** no comment by default; add one only when naming and structure can't make the code clear. One line at most. Anything longer goes in `docs/notes/implementation-notes.md` under a heading, and the code may point at it in one line (`// See docs/notes/implementation-notes.md#context-usage`). Never restate what the code does. Never narrate the change or the conversation ("new", "fixed", "as requested"). `// MARK: -` labels are fine. The Clarc origin header is exempt.
- **Clarc files:** a file copied or adapted from Clarc starts with `// Copied from Clarc (https://github.com/ttnear/Clarc), <Clarc path>, Apache License 2.0. Changed: <what, in a few words>.`
- **No commits:** never commit, never change git state. Each task ends with "Report".
- **Real agent data is off limits to tests:** no test reads, writes or deletes anything under the real `~/.claude`, `~/.codex` or `~/Library/Application Support/Shuttle`. Every path takes an injectable root. Fixtures only, except the live tests (`SHUTTLE_LIVE_CLAUDE`, `SHUTTLE_LIVE_CODEX`), which run in scratch folders under `.superpowers/spikes/runs/` and archive the threads they create.
- Real-CLI runs unset every `CLAUDE*`, `ANTHROPIC*`, `MCP_*`, `CODEX_*` and `OPENAI_*` variable, use `--model haiku` (Claude) or `gpt-6-luna` with effort `low` (Codex), and every Codex thread picks "Read only" or "Workspace" before its first message (this Mac's config defaults to full access). Stop only processes you started, by PID; never `pkill`.
- Never offer or send `acceptWithExecpolicyAmendment`, never call `thread/delete`, never call `thread/resume` on the utility connection, never call `account/read`. Never read, keep or log account emails, ids, tokens, billing or credit fields.
- Display settings never change what the agent sees.
- All text in English, plain words. Copy fixed by this plan:
  - Settings groups "Messages" and "Notifications"; unset default "Agent’s default"; rows "Model", "Effort", "Fast mode", "Permission mode", "Show tool activity"; switches "When a reply finishes" and "When a background task finishes or needs approval"; fast choices "Agent’s default", "On", "Off".
  - Slash sections "Commands", "Plugins", "Skills", in that order.
  - Context chip "42%", or "Context" with no reading. Popover title "Context"; no reading: "Shown once this session is running."
- Parked as plausible but unverified, not findings unless reproduced: the lists in the Plan 3–6 rulings files.

## Review Focus

1. **A session the user expects to be restricted opens in full access.** Three ways in: a session last used in Workspace is reopened and the agent falls back to its config; Settings has "Read only" for one agent and the user reaches it by switching agent in an empty session; a saved mode can't be applied. Each must open restricted or not at all, and the mode shown before opening must be the one it opens in. Tests: Task 4 `stricterSandboxIsRestored`, `unknownModeRefusesToOpen`, `customModeIsSentAtOpen`; Task 2 `changeEngineAppliesTargetDefaults`.
2. **A default the agent no longer offers.** A saved default model that left the catalog, or an effort the picked model doesn't list, is not sent and the session still opens; Settings shows it as "Not available". Tests: Task 2 `unlistedDefaultModelIsNotSent`, `effortNotListedByPickedModelIsNotSent`; Task 5b `unavailableDefaultIsNamed`.
3. **One agent's listing fails or is slow.** The other agent's rows, the restored selection and the failing agent's earlier rows stay; a delete during a failed listing deletes nothing and says so. Tests: Task 2 `failedListingKeepsRows`, `restoredSelectionWaitsForItsOwnEngine`, `deleteDuringFailedListingThrows`.
4. **A subagent's approval never reaches the parent's turn.** Its events add no row, turn or usage to the thread; denying it with stop must not stop the parent. Tests: Task 4 `childApprovalShowsCardOnly`, `childDenyLeavesParentTurn`.
5. **The context number after something resets it.** After compacting or a model change with another window, the chip shows the new reading, not the old one, and a reading that arrives late never overwrites a newer one. Tests: Task 3 `contextReadAgainAfterCompactAndModelChange`, `lateContextReplyIsDropped`.

## Execution notes for the controller

- Ledger folder: `.superpowers/sdd/2026-12-21-shuttle-07-settings-context-polish/` (git-ignored): `progress.md`, `pkg.sh snap|diff LABEL BASETREE`, `wt.sh make|diff|files|back NAME` (`WTBASE` picks the base copy).
- Every implementer and reviewer runs on Opus; the final whole-plan review runs on Fable.
- Order: 1 → (2 ∥ 3 ∥ 4 ∥ 5a ∥ 5b ∥ 6) → 7 → 8. The parallel tasks run in private copies and touch disjoint source files; `docs/notes/implementation-notes.md` merges by heading.
- File owners: `Workspace*.swift`, `CatalogStore.swift` Task 2; `SessionController.swift`, `SessionModel.swift`, `SessionNotice.swift` Task 1; `Shuttle/**` Task 7 (Task 1 and 2 only keep it compiling); `ActivityPanel.swift`'s palette, `ShuttleTheme.swift` Task 6.
- Task reviews by risk: Tasks 1 (contract), 2 (defaults, listing, delete) and 4 (approvals, permission modes). Tasks 3, 5a, 5b, 6 and 7 are covered by the window run and the final review.
- Tests: `cd Packages && swift test`. App: `scripts/build.sh`.

---

## File structure

```
Packages/Sources/ShuttleCore/
  Engine/AgentEngine.swift        T1: sessions(in: [URL]) throws, advisory(), resumeMode(of:in:)
  Engine/EngineEvent.swift        T1: ContextUsage.breakdown, autoCompactTokens
  Engine/Approvals.swift          T1: ApprovalRequest.requester
  Engine/Catalog.swift            T1: effortLevels(forModel:)
  Session/SessionNotice.swift     T1: followsTask, NoticeChoices
  Session/SessionController.swift T1: removeExtraFolder, notice origin
  Workspace/SessionDefaults.swift T2 (create)
  Workspace/Workspace.swift, WorkspaceStore.swift   T2
Packages/Sources/ClaudeEngine/
  Wire/ClaudeContext.swift        T3 (create): get_context_usage
  ClaudeVersion.swift             T3 (create): --version advisory
  ClaudeEngine.swift, ClaudeLiveSession.swift, Wire/ClaudeEventMapper.swift   T3
Packages/Sources/CodexEngine/     T4: CodexRollout (create), CodexUtility, CodexEngine, CodexLiveSession, CodexEventMapper, CodexModes
Packages/Sources/ShuttleUI/
  Composer/ContextMeter.swift, Composer/ContextPopover.swift   T5a (create)
  Composer/SlashSections.swift (create), SlashCommandList.swift, SlashCompletion.swift, MessageBox.swift   T5a
  Menus/FolderMenu.swift, Menus/ComposerMenuPanel.swift, Composer/ComposerBar.swift   T5a
  Approvals/ApprovalView.swift, PermissionCard.swift   T5a (requester line)
  Settings/SettingsView.swift, Settings/AgentDefaultsForm.swift, Settings/AgentDefaultsItems.swift   T5b (create)
  Sidebar/SidebarFooter.swift (create), SidebarView.swift   T5b
  Activity/TaskOutputSheet.swift, Activity/ActivityPanel.swift (palette), Theme/ShuttleTheme.swift, Theme/Palette.swift   T6
Shuttle/ShuttleApp.swift, Views/MainWindow.swift, Services/NotificationService.swift   T7
```

---

### Task 1: Contract and session core

**Files:**
- Modify: `Packages/Sources/ShuttleCore/Engine/AgentEngine.swift`, `Engine/EngineEvent.swift`, `Engine/Approvals.swift`, `Engine/Catalog.swift`, `Session/SessionNotice.swift`, `Session/SessionController.swift`, `Session/SessionModel.swift`, `Workspace/CatalogStore.swift`
- Modify (keep compiling, no behavior beyond the signature): `Packages/Sources/ClaudeEngine/ClaudeEngine.swift`, `Packages/Sources/CodexEngine/CodexEngine.swift`, `Workspace/Workspace.swift`, `Shuttle/Services/NotificationService.swift`, test fakes
- Test: `Packages/Tests/ShuttleCoreTests/EngineContractTests.swift`, `SessionNoticeTests.swift`, `SessionControllerTests.swift`, `CatalogTests.swift`
- Notes: update "Engine capabilities", "Context usage", "Session notices", "Controls before the first message"

**Interfaces (all `public`, `Sendable`, `Equatable`):**
- `ContextUsage(usedTokens:windowTokens:autoCompactTokens: Int? = nil, breakdown: ContextBreakdown? = nil)`; `var fraction: Double` = used ÷ window, clamped to 0…1, 0 for a window of 0. Stays `Codable`.
- `struct ContextBreakdown: Codable { categories: [Category]; lists: [ItemList] }`; `Category { id, name: String; tokens: Int; kind: Kind }` with `enum Kind: String { case used, deferred, buffer, free }`; `ItemList { id, title: String; items: [Item] }`; `Item { name: String; detail: String?; tokens: Int }`.
- `AgentEngine.sessions(in folders: [URL]) async throws -> [SessionSummary]` replaces the one-folder call: every summary's `folder` is one of the folders asked for (as passed). Protocol extension `func sessions(in folder: URL) async throws -> [SessionSummary]` calls it with one.
- `AgentEngine.advisory() async -> String?`: one sentence the user should know about the installed CLI; protocol extension default nil.
- `AgentEngine.resumeMode(of sessionID: String, in folder: URL) async -> String?`: the permission mode a session with saved history opens in when the request names none; protocol extension default nil (the engine can't say).
- `SessionController.loadHistory` asks it after the history is loaded, when the request has no mode and the controller is still idle, and shows the answer through the model only; the request never takes it.
- `PermissionModeOption` gains `isReportedOnly: Bool` (init default false): a mode read back from the agent's config, shown when current but not offered as a default. `CatalogStore` round-trips it (missing key: false).
- `ApprovalRequest` gains `requester: String?` (init default nil): the subagent that asks, when it isn't the session's own agent.
- `EngineCatalog.effortLevels(forModel id: String?) -> [String]`: the matching model's `effortLevels`; with nil, the levels every `current` model lists, in the first model's order; an id the catalog doesn't know gives `[]`.
- `struct RequiresReopen: Error` ("the engine can apply this only in a new process"), thrown by `LiveSession.perform`.
- `SessionController.removeExtraFolder(_ folder: URL) async`: sends `.setExtraFolders` without it, on the delivery chain like other settings; idle or opening it changes the request as `addExtraFolder` does. When the engine throws `RequiresReopen`: if the session can suspend, the request takes the shorter list, the model shows it, and the session suspends, so the next send reopens it without the folder; else nothing changes and the error reads "Wait for running work to finish, then remove the folder."
- `SessionNotice.replyFinished(failed: Bool, followsTask: Bool)`: `followsTask` is true for a turn of `.agent` origin that finishes while a task notice has been reported since the last user turn started.
- `struct NoticeChoices { var replies = true; var tasks = true; func wants(_ notice: SessionNotice) -> Bool }`: `.taskFinished` and `.waiting` need `tasks`; `.replyFinished(failed: true, …)` needs `replies` or (`tasks` and `followsTask`); `.replyFinished(failed: false, followsTask: true)` needs `replies` and not `tasks`; any other reply needs `replies`.

- [ ] **Step 1: Write the failing tests:**
  - `EngineContractTests`: `contextFractionIsClamped` (38_215 of 1_000_000 → 0.038215; 300 of 200 → 1; window 0 → 0); `contextUsageRoundTrips` with a breakdown.
  - `CatalogTests`: `effortLevelsOfAModel`, `effortLevelsSharedByEveryCurrentModel` (one model without levels → `[]`), `effortLevelsOfAnUnknownModelAreEmpty`.
  - `SessionNoticeTests`: `followUpReplyIsMarked` (task started in a user turn, user turn finishes, `.taskFinished`, `.turnStarted(.agent)`, `.turnFinished` → notices `[.replyFinished(failed: false, followsTask: false), .taskFinished(…), .replyFinished(failed: false, followsTask: true)]`); `twoTasksTwoFollowUps` (both follow-ups marked); `nextUserTurnClearsTheMark`; `stoppedTaskFollowUpIsNotMarked`; `choicesDecide` (a table over both switches and every notice, as the rule above).
  - `SessionControllerTests`: `removeExtraFolderSendsTheShorterList`; `removeWhileIdleChangesTheRequest`; `removeReopensWhenTheEngineRequiresIt` (fake throws `RequiresReopen`: the live session is closed, the next send opens with `extraFolders` without it); `removeWhileBusyKeepsTheFolder` (turn running: list unchanged, the error text above); `resumeModeIsShownNotRequested` (history load: model shows it, request stays nil, a send opens with no mode); `requestedModeBeatsResumeMode`.
  - `CatalogStoreTests`: `reportedOnlyModeRoundTrips`.
- [ ] **Step 2: Run them to verify they fail.** `cd Packages && swift test --filter "EngineContractTests|CatalogTests|SessionNoticeTests|SessionControllerTests|CatalogStoreTests"` — does not compile.
- [ ] **Step 3: Implement.** Claude's listing loops over the folders; Codex's too until Task 4. Add `try` at the test call sites. `NotificationService` keeps posting everything except that it compiles against the new case.
- [ ] **Step 4: Run all tests and the build.** `cd Packages && swift test`; `scripts/build.sh`. All pass, 0 warnings.
- [ ] **Step 5: Report.**

### Task 2: Workspace defaults and listings per agent

**Files:**
- Create: `Packages/Sources/ShuttleCore/Workspace/SessionDefaults.swift`
- Modify: `Workspace/Workspace.swift`, `Workspace/WorkspaceStore.swift`
- Modify (compile only): `Packages/Sources/ShuttleUI/Sidebar/SidebarView.swift`, `Shuttle/Views/MainWindow.swift`
- Test: `Packages/Tests/ShuttleCoreTests/WorkspaceDefaultsTests.swift` (create), `WorkspaceListingTests.swift` (create), `WorkspaceTests.swift`, `WorkspaceAgentsTests.swift`
- Notes: add "Session defaults"; update "Workspace" (Listing, Delete), "Refreshing the sidebar", "One agent per session"

**Interfaces:**
- Consumes: Task 1's `sessions(in:)`, `advisory()`, `effortLevels(forModel:)`.
- Produces:
  - `struct SessionDefaults: Codable, Equatable, Sendable { var model, effort, permissionMode: String?; var fastMode: Bool? }` (public init, all nil). `Workspace.defaults(for: EngineID) -> SessionDefaults`, `setDefaults(_:for:)`; observable; saved in `workspace.json` under `defaults` by engine raw id (a missing or wrong-typed key reads as none; entries of unregistered engines are kept).
  - One private function turns defaults into a new session's `SessionSettings` for an engine and folder, given an optional picked model: model = picked, else the default if the engine's catalog has no models yet or lists it, else nil; effort = the default if `effortLevels(forModel: model)` contains it, else nil (nil too with no catalog); fast = the default, but not `true` for a model known not to support it; permission mode = the default, always. Used by `newSession(in:engine:)` and `changeEngine`. `newSession(like:)` and `changeFolder` keep copying the old session's settings; sessions opened from history never get defaults.
  - `enum SessionSwitch: Equatable { case switched(SessionRef), refused(String) }`, returned by `changeFolder` and `changeEngine`. Texts: changeEngine on a session with messages "This session already has messages. Start a new session to use another agent."; while busy "Wait for the session to finish, then switch."; an engine not registered "That agent is not available."; changeFolder to the session's own folder "This session is already in <folder name>." The same engine is `.switched(ref)`.
  - Rows are kept by project and engine. `refresh(projects:)` asks each engine once for all the given projects' folders, engines at the same time, and publishes each engine's rows when it answers; a thrown listing keeps that engine's earlier rows. Summaries go to projects by `FolderPath.key` of their folder, so a symlinked or trailing-slash project path still gets its rows.
  - "Is it listed" always asks about the ref's own engine; "has this project been listed" too (`dropRestoredSelectionIfGone`, `selectNotifiedOnceListed`, `hasSavedHistory`, `controller(for:)`). A refresh generation is per project and engine.
  - A history change refreshes only the engine whose directory it is in: `historyDirectories` are kept per project and engine, one pending wait per engine collects the projects, and one refresh runs for all of them.
  - `delete` rethrows a failed listing and removes nothing.
  - `Workspace.advisories: [EngineID: String]`, filled by `refreshCatalogs()` alongside the catalogs.

- [ ] **Step 1: Write the failing tests:**
  - `WorkspaceDefaultsTests`: `newSessionTakesDefaults`; `unsetDefaultsSendNothing`; `changeEngineAppliesTargetDefaults` (defaults for B = read-only mode, effort x; switch an empty A session to B with model m: request has m, the mode, effort only if m lists it, and the extra folders); `unlistedDefaultModelIsNotSent`; `effortNotListedByPickedModelIsNotSent`; `defaultModeIsAlwaysSent`; `historySessionIgnoresDefaults`; `clearKeepsTheSessionsOwnSettings`; `defaultsSurviveRelaunch`; `defaultsOfAnUnknownEngineAreKept`.
  - `WorkspaceListingTests`: `eachEngineIsAskedOnceForAllProjects`; `failedListingKeepsRows`; `slowEngineDoesNotHoldTheOther`; `restoredSelectionWaitsForItsOwnEngine`; `selectionGoneInItsOwnEngineIsCleared`; `deleteDuringFailedListingThrows` (nothing deleted, title and settings kept); `rowsMatchATrailingSlashFolder`; `rowsMatchASymlinkedFolder` (project added through a symlink, the engine answers with the folder it was given); `historyChangeAsksOnlyThatEngine` (two projects sharing one directory of engine B: one call to B with both folders, none to A).
  - `WorkspaceAgentsTests`: the refusal texts; `advisoriesAreCollected`.
- [ ] **Step 2: Run them to verify they fail.** `swift test --filter "WorkspaceDefaultsTests|WorkspaceListingTests|WorkspaceAgentsTests"`.
- [ ] **Step 3: Implement.** `MainWindow` and `SidebarView` unwrap `.switched` and ignore `.refused` for now (Task 7 shows it).
- [ ] **Step 4: Run all tests and the build.** All pass, 0 warnings.
- [ ] **Step 5: Report.**

### Task 3: Claude context, version and folders

**Files:**
- Create: `Packages/Sources/ClaudeEngine/Wire/ClaudeContext.swift`, `Packages/Sources/ClaudeEngine/ClaudeVersion.swift`
- Modify: `ClaudeEngine.swift`, `ClaudeLiveSession.swift`, `Wire/ClaudeEventMapper.swift`, `Wire/ClaudeInitialize.swift`, `Wire/ClaudeWireEvent.swift` (narrow reply decoding, as `NarrowSettingsReply`)
- Test: `Packages/Tests/ClaudeEngineTests/ClaudeContextTests.swift` (create), `ClaudeVersionTests.swift` (create), `ClaudeInitializeTests.swift`, `ClaudeLiveSessionTests.swift`, `LiveClaudeTests.swift`
- Notes: add "Context from the CLI", "CLI version warning"; update "Extra folders", "Catalog from initialize"

**Interfaces:**
- Consumes: Task 1's `ContextUsage`, `ContextBreakdown`, `RequiresReopen`, `advisory()`.
- Produces:
  - `ClaudeContext.requestLine(id:)` (`{"subtype":"get_context_usage"}`, ids `shuttle-context-<n>`) and `ClaudeContext.usage(from: JSONValue) -> ContextUsage?`: `usedTokens` = `totalTokens`, `windowTokens` = `maxTokens` (nil when either is missing or the window is 0), `autoCompactTokens` = `autoCompactThreshold` when `isAutoCompactEnabled`, categories with their `kind` (unknown kind: skipped), and the lists in this order, empty ones left out, items by tokens descending: "MCP tools" (`mcpTools` with `isLoaded: true`; detail = `serverName`), "Memory files" (`memoryFiles`; name = `path`; detail = `type`), "Custom agents" (`agents`; name = `agentType`; detail = `source`), "Skills" (`skills.skillFrontmatter`; detail = `source`). Everything optional (Q15 §2). Only these keys are decoded.
  - When it asks (Q15 §1): after the `initialize` reply, after each `result`, after a successful `set_model`, and after a tool result when the last request is at least 10 s old. One request in flight: a trigger meanwhile asks once more after the answer, and the answer to a request overtaken this way is not emitted. No answer in 30 s frees the slot. Never on the send-order chain, never for a catalog-only launch.
  - `setExtraFolders`: when the new list drops a folder this process was launched with (`--add-dir`), `perform` throws `RequiresReopen` before writing anything; otherwise as today.
  - `ClaudeVersion.advisory(for output: String) -> String?`: reads the leading `X.Y.Z`, compares numerically part by part with 2.1.345; older gives "Claude Code <version> is older than 2.1.345. Auto mode stops working in older versions on February 16, 2027. Run “claude update”."; equal, newer or unreadable gives nil. `ClaudeEngine.advisory()` runs `claude --version` (5 s limit, killed after it).
  - Synced skills: `ClaudeInitialize.commands(named:over:)` keeps the entry's own group when the init line only qualifies its name and the entry had `source: "synced"` (Q15 §5); so a skill doesn't move from "Skills" to "Plugins" after the first message.

- [ ] **Step 1: Write the failing tests:**
  - `ClaudeContextTests`: `readsTotalsAndCategories` (`claude-p7-context-usage`: used, window, auto-compact point, kinds); `listsAreSortedAndNamed`; `deferredToolsAreLeftOut`; `noAutoCompactPointWhenOff` (`claude-p7-context-usage-200k-and-auto-compact-off`); `missingTotalsGiveNothing`; `contextAskedAfterInitializeAndEachResult`; `contextReadAgainAfterCompactAndModelChange`; `lateContextReplyIsDropped`; `midTurnRequestsAreSpaced` (injected clock).
  - `ClaudeVersionTests`: "2.1.344 (Claude Code)" warns; "2.1.345", "2.10.0", "2.1.353 (Claude Code)\n", "3.0.0" don't; "unknown" doesn't.
  - `ClaudeLiveSessionTests`: `droppingALaunchedFolderNeedsReopen`; `droppingAFolderAddedLiveIsSent`.
  - `ClaudeInitializeTests`: `syncedSkillKeepsItsGroup` (`claude-p7-command-kinds`).
  - `LiveClaudeTests`: `liveContextUsage` (a reading before the first message and a larger one after it); `liveRemoveFolder` (launch with a folder, remove, next message: a Read there asks for approval).
- [ ] **Step 2: Run them to verify they fail.** `swift test --filter "ClaudeContextTests|ClaudeVersionTests|ClaudeInitializeTests|ClaudeLiveSessionTests"`.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run all tests, the two live tests with `SHUTTLE_LIVE_CLAUDE=1`, and the build.** All pass, 0 warnings.
- [ ] **Step 5: Report.**

### Task 4: Codex listing, resume mode, subagent approvals and folders

**Files:**
- Create: `Packages/Sources/CodexEngine/CodexRollout.swift`
- Modify: `CodexEngine.swift`, `CodexUtility.swift`, `CodexLiveSession.swift`, `Wire/CodexEventMapper.swift`, `Wire/CodexModes.swift`, `Wire/CodexTransport.swift`
- Test: `Packages/Tests/CodexEngineTests/CodexResumeModeTests.swift` (create), `CodexSubagentApprovalTests.swift` (create), `CodexEngineTests.swift`, `CodexLiveSessionTests.swift`, `CodexModesTests.swift`, `CodexEventMapperTests.swift`, `CodexConnectionTests.swift`, `LiveCodexTests.swift`
- Notes: add "Codex resume mode"; update "Codex sessions", "Codex modes", "Codex events", "Codex approvals and questions", "Codex history"; add "(corrected by C20)" where C2 and C9 of the spike doc say a resume keeps the thread's mode, and "(corrected by Q15 §3)" at Q12 §5 of the Claude one

**Interfaces:**
- Consumes: Task 1's `sessions(in:)`, `resumeMode(of:in:)`, `ApprovalRequest.requester`, `PermissionModeOption.isReportedOnly`.
- Produces:
  - **One listing** (C20 §1): `CodexUtility.threads(in folders: [URL])` sends one paged `thread/list {cwd: [paths], sortKey: "updated_at"}`; no folders, no call. `sessions(in:)` gives each asked folder the threads whose `cwd` equals it, compared as standardized paths and, failing that, with symlinks resolved on both sides; a thread matching two asked folders gives one summary for each. A failed call throws.
  - **Resume mode** (C20 §2; the safety rule of this task): `CodexRollout.lastSettings(at path: URL) -> CodexSettings?` reads the last `turn_context` line of a plain `.jsonl` rollout, searching backwards from the end, leniently; a compressed, missing or unreadable file gives nil. The path comes from `thread/read` (no turns). `CodexModes.sandboxToRestore(last: CodexSettings?, config: CodexSettings?) -> String?` gives the last sandbox type when it is stricter than the config's (`readOnly` < `workspaceWrite` < `dangerFullAccess`), else nil. On `thread/resume` with no requested mode the engine sends that as `sandbox`; approval policy and reviewer stay the thread's own, as Codex keeps them. `resumeMode(of:in:)` returns the id for what results: the stricter of the two sandboxes with the last policy and reviewer; with no readable rollout, the config's own mode; nil when the config can't be read either. The config side comes from `config/read {cwd}`, decoding only `sandbox_mode`, `approval_policy`, `approvals_reviewer`. The reading happens on the utility connection, before the live one opens; never `thread/resume` there.
  - **Requested modes at open:** a mode id that is no mode (`overrides` nil and not `custom:`) makes `open` throw `CodexError.rejected` with "this session has no such permission mode"; a `custom:<sandbox>:<policy>` id sends its sandbox, and its policy unless it is `granular`. `CodexModes.option(forCustom:)` sets `isReportedOnly`. `on-failure` leaves `policyNames`.
  - **Subagent approvals** (C20 §3): a `requestApproval` server request whose `threadId` is a known child becomes an `ApprovalRequest` with `requester` = the child's nickname, else the last part of its `agentPath`; the file paths come from the child's own `item/started`, which is kept for this and produces no event. No `toolCallID` (the thread has no such row). A child request is answered with `accept`, `acceptForSession`, or `decline` for any deny (never `cancel`, never `turn/interrupt`, no note delivered anywhere). `serverRequest/resolved` withdraws it. Requests of an unknown thread keep today's error reply. Nothing else of a child's stream becomes a parent event: `childThreadEventsOnlyUpdateTheSubagentTask` stays green.
  - **Stop** also interrupts every running child: the mapper keeps each child's open turn id from its `turn/started`/`turn/completed`; `.interrupt` sends `turn/interrupt` for the parent, then for each child with an open turn, and a child's "no active turn" is not an error. Their open approval cards are withdrawn.
  - **Extra folders** (C20 §5): while idle, `.setExtraFolders` goes out at once in `thread/settings/update` as `environments: [{environmentId: "local", cwd, runtimeWorkspaceRoots}]` (the ids from the thread's reported settings when it names them), and, when the current policy is `workspaceWrite`, a `sandboxPolicy` whose `writableRoots` has the removed folders taken out and the added ones put in. The same policy rule applies when folders go with `turn/start`.
  - **Small items:** the subagent's last activity line is emitted when its turn completes even inside the one-second throttle; the stderr tail starts at a character boundary.

- [ ] **Step 1: Write the failing tests:**
  - `CodexEngineTests`: `oneListingForManyFolders` (`codex-p7-*` many-cwds fixture: one `thread/list` line, summaries split by folder); `symlinkedFolderGetsItsThreads`; `failedListingThrows`; `noFoldersNoCall`.
  - `CodexResumeModeTests`: `readsTheLastTurnContext` (a temporary rollout with two); `compressedRolloutIsUnknown`; `stricterSandboxIsRestored` (last workspaceWrite, config dangerFullAccess → `workspace-write` sent on `thread/resume`, mode shown `workspace`); `looserSandboxIsNot` (last dangerFullAccess, config workspaceWrite → nothing sent, shown sandbox workspaceWrite); `readOnlyIsRestored`; `unknownLastModeShowsTheConfigs`; `requestedModeWins`.
  - `CodexModesTests`: `customModeIsSentAtOpen`; `customModeIsReportedOnly`. `CodexLiveSessionTests`: `unknownModeRefusesToOpen`; `removedFolderLeavesThePolicy`; `idleFolderChangeIsSentAtOnce`; `stopInterruptsRunningChildren`.
  - `CodexSubagentApprovalTests` (the accept, declined and cancelled fixtures): `childApprovalShowsCardOnly` (one `.approvalRequested` with the requester; no row, turn, usage or settings event); `childFileChangeNamesItsPaths`; `childAnswersMapToWire` (allow, allow for session, deny, deny with stop → accept, acceptForSession, decline, decline); `childDenyLeavesParentTurn` (no `turn/interrupt`, no steer, no note); `resolvedChildRequestIsWithdrawn`; `unknownThreadStillGetsAnError`.
  - `CodexEventMapperTests`: `lastChildActivityIsKept`.
  - `LiveCodexTests`: `liveResumeKeepsTheStricterMode` (Workspace thread with one turn, close, `resumeMode` says `workspace`, reopen with no mode: the reported mode is `workspace`; no second turn); `liveSubagentApproval` (allow once, in Workspace mode); `liveRemoveFolder` (a write there is refused or asks after the removal).
- [ ] **Step 2: Run them to verify they fail.** `swift test --filter CodexEngineTests`.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run all tests, the three live tests with `SHUTTLE_LIVE_CODEX=1`, and the build.** All pass, 0 warnings.
- [ ] **Step 5: Report**, with every live thread id created and archived.

### Task 5a: Context meter, slash sections, folder menu, requester line

**Files:**
- Create: `Packages/Sources/ShuttleUI/Composer/ContextMeter.swift`, `Composer/ContextPopover.swift`, `Composer/SlashSections.swift`
- Modify: `Composer/ComposerBar.swift` (drop `ContextMeterPlaceholder`), `Composer/SlashCommandList.swift`, `Composer/SlashCompletion.swift`, `Composer/MessageBox.swift`, `Menus/ComposerMenuPanel.swift` (`ComposerMenu.context`), `Menus/FolderMenu.swift`, `Approvals/ApprovalView.swift`, `Approvals/PermissionCard.swift`, `Shuttle/Views/MainWindow.swift` (compile only: pass `controller.model.contextUsage`)
- Test: `Packages/Tests/ShuttleUITests/ContextMeterTests.swift` (create), `SlashCompletionTests.swift`, `ComposerMenuTests.swift`, `ApprovalViewSmokeTests.swift`, `FolderActionsTests.swift`
- Notes: update "Composer", "Composer menus", "Approval cards"; add "Context meter"

**Interfaces:**
- Consumes: Task 1's `ContextUsage`, `ContextBreakdown`, `ApprovalRequest.requester`.
- Produces:
  - `ContextMeter(menu: Binding<ComposerMenu?>, usage: ContextUsage?)`: the chip from the mockup (14 pt ring, track, accent arc for `fraction` starting at the top, then the whole-number percent). Arc: `ShuttleTheme.accent` below 0.70, `warning` from 0.70, `error` from 0.90. No usage: the empty ring and "Context". It opens a menu panel (edge trailing, `ComposerMenu.context`) like the other chips.
  - `ContextPopover(usage: ContextUsage?)`, width 320, from Clarc's `ContextPopoverView` (keep the origin header): title "Context" with "38K of 1M · 4%" (`ActivityFormat.tokens`), the bar, "Compacts automatically at 967K" when known; the `used` categories as rows with a swatch, name, tokens and share, largest first, then "Free space" and the buffer in a muted style; then each list as a collapsed disclosure ("MCP tools · 12") whose rows show name, detail and tokens (a path keeps its last three parts, full path as the tooltip), scrolling beyond 320 pt; then "Loaded on demand" with the sum of the deferred categories. Without a breakdown (an agent that gives only totals): title line and bar alone. No usage: "Shown once this session is running." Swatch colors come from category order, not from names.
  - `SlashSections.sections(of commands: [SlashCommand]) -> [SlashSection]` with `SlashSection { title: String; commands: [SlashCommand] }`: "Commands" (`.command` and nil), "Plugins", "Skills", in that order, empty ones left out, order inside a section kept.
  - `SlashCompletion.matches(_:in:) -> [SlashCommand]`: all matches, in the order the list shows them (by section; inside a section prefix matches before the others). `SlashCompletion.firstChoice(_ matches:, for text:) -> Int`: the first prefix match, else 0. The old limit of 8 goes.
  - `SlashCompletionList(commands:selection:onPick:)` shows section headers (none when only one section matches), at most 320 pt high, scrolling to keep the selected row in view; ↑/↓ follow the shown order across sections. `SlashCommandList` (the + menu) shows the same sections.
  - `FolderMenu` gains `onRemoveFolder: (URL) -> Void`; `FolderMenuItems.extraFolders: [ExtraFolder]` (`url`, `path`) replaces `extraPaths`; each extra folder row has an ✕ button ("Remove <path>" as tooltip and accessibility label), visible on hover or keyboard focus.
  - `ApprovalView` shows "Asked by <requester>" above the card's detail when `requester` is set, and such a card offers no note with its "No" (the note would reach the wrong agent).

- [ ] **Step 1: Write the failing tests:** `ContextMeterTests`: `chipText` (0.038 → "4%", nil → "Context"), `levels` (0.699, 0.70, 0.899, 0.90), `usedRowsLargestFirst`, `deferredIsSummedApart`, `totalsOnlyHasNoTable`, `popoverRenders` (hosted at both appearances, non-zero size). `SlashCompletionTests`: `sectionsInOrder`, `nilGroupIsACommand`, `prefixMatchesLeadTheirSection`, `firstChoiceIsThePrefixMatch` ("/co" with command "recount" and skill "commit" picks "commit"), `noLimit`. `ComposerMenuTests`: `contextMenuIsAMenu`. `FolderActionsTests`: `extraFoldersCarryTheirURL`. `ApprovalViewSmokeTests`: `requesterLineShows`, `requesterCardTakesNoNote`.
- [ ] **Step 2: Run them to verify they fail**, then implement (Step 3), run all tests and the build (Step 4), report (Step 5) with PNG renders of the chip, both popover forms, the grouped list and a card with a requester, light and dark, in the ledger folder under `renders-5a/`.

### Task 5b: Settings page and sidebar foot

**Files:**
- Create: `Packages/Sources/ShuttleUI/Settings/SettingsView.swift`, `Settings/AgentDefaultsForm.swift`, `Settings/AgentDefaultsItems.swift`, `Sidebar/SidebarFooter.swift`
- Modify: `Sidebar/SidebarView.swift` (footer in place of the "Add project…" row, which moves into it)
- Test: `Packages/Tests/ShuttleUITests/SettingsTests.swift` (create)
- Notes: add "Settings"; update "Main window" (sidebar foot)

**Interfaces:**
- Consumes: Task 1's `effortLevels(forModel:)`; its own value types only, so it builds without Task 2.
- Produces:
  - `struct AgentDefaults: Equatable { var model, effort, permissionMode: String?; var fastMode: Bool? }` and `struct AgentDefaultsItems { init(name: String, catalog: EngineCatalog, modes: [PermissionModeOption], supportsFast: Bool, defaults: AgentDefaults) }`: the choices each picker shows. Models: "Agent’s default", then `current`, then `more` under a divider; effort: "Agent’s default", then `effortLevels(forModel: defaults.model)` by `ModelMenuItems.levelName`; modes: "Agent’s default", then the modes given (the caller leaves out those marked `isReportedOnly`); fast: "Agent’s default", "On", "Off", shown only when `supportsFast` and the chosen model (if any) supports it. A saved value not in its list adds one row "<id> (not available)", selected. Choosing a model that doesn't list the saved effort clears the effort.
  - `SettingsView(agents: [AgentSettings], notificationsBlocked: Bool, onOpenSystemSettings: () -> Void)` with `AgentSettings { id: EngineID; items: AgentDefaultsItems; advisory: String?; set: (AgentDefaults) -> Void }`. One page, 520 pt wide, grouped `Form`: section "Messages" with one titled block per agent (its display name) holding Model, Effort, Fast mode, Permission mode, a caption "New sessions start with these. “Agent’s default” uses the agent’s own settings.", then "Show tool activity" (`ThreadDensity.storageKey`); section "Notifications" with the two switches (`@AppStorage` keys `NoticeStorage.replies` = "notifyReplies" and `NoticeStorage.tasks` = "notifyTasks", default on) and, when blocked, "Notifications are turned off for Shuttle in System Settings." with an "Open System Settings" button. The selected mode's one-line summary shows under its picker.
  - `SidebarFooter(advisories: [String], onAddProject: () -> Void, onSettings: () -> Void)`: advisory rows (warning triangle, at most two lines, the full text as tooltip), "Add project…", "Settings" with a gear, as in the mockup. `SidebarView` gains `onSettings: () -> Void = {}` and `advisories: [String] = []`.

- [ ] **Step 1: Write the failing tests** in `SettingsTests`: `unsetComesFirst`; `effortsFollowTheModel`; `effortsWithoutAModelAreShared`; `unavailableDefaultIsNamed`; `changingModelClearsAnUnlistedEffort`; `fastRowHiddenWhenUnsupported`; `settingsRender` (hosted, light and dark, with two agents and an advisory).
- [ ] **Step 2: Run them to verify they fail**, then implement (Step 3), run all tests and the build (Step 4), report (Step 5) with PNG renders of the page and the foot, light and dark, under `renders-5b/`.

### Task 6: Output sheet and light/dark palette

**Files:**
- Create: `Packages/Sources/ShuttleUI/Theme/Palette.swift` (move `ActivityPalette` here under its own name), `Packages/Tests/ShuttleUITests/PaletteTests.swift`
- Modify: `Theme/ShuttleTheme.swift`, `Activity/ActivityPanel.swift` (only: the palette leaves), `Activity/TaskOutputSheet.swift`
- Test: `TaskOutputSheetSmokeTests.swift`
- Notes: update "Output and transcript sheet"; add "Colors"

**Interfaces:**
- Produces:
  - The log sheet follows new output while the reader is at the end, stays put once they scroll up, and follows again when they scroll back to the end. Reuse `ScrollFollow` if it fits a plain `Text`; else the simplest rule that passes the tests.
  - A transcript sheet reads again when the row's output changes while it is open, and once when the task ends, unless the reader has scrolled up (then the footer keeps "Refresh").
  - Every color pair the interface uses for text, measured with the WCAG contrast formula in both appearances on the surface it sits on: body, secondary, link and status text at least 4.5:1; muted text, icons and the accent arc at least 3:1; hairlines between 1.15:1 and 2:1. Light values stay the mockup's unless one fails; dark values are chosen to pass and to keep the light theme's order (card lighter than panel, hover lighter than card). `ShuttleTheme.tertiaryText` is used for text in several places and the system color fails 3:1 in both modes: give it a value that passes.
- [ ] **Step 1: Write the failing tests:** `PaletteTests.contrast` (a table of pairs with their minimum, run for `.aqua` and `.darkAqua`), `darkSurfacesKeepTheirOrder`; `TaskOutputSheetSmokeTests`: `logFollowsAtTheEnd`, `logStaysWhenScrolledUp`, `transcriptReloadsWhenItsOutputChanges`, `transcriptReloadsOnceWhenTheTaskEnds`.
- [ ] **Step 2: Run them to verify they fail**, then implement (Step 3), run all tests and the build (Step 4), report (Step 5) with PNG renders of the Activity panel, a thread with a code block, a diff, a tool row and a permission card, light and dark, under `renders-6/`, and the table of changed values.

### Task 7: Wiring

**Files:**
- Modify: `Shuttle/ShuttleApp.swift`, `Shuttle/Views/MainWindow.swift`, `Shuttle/Services/NotificationService.swift`
- Create: `Shuttle/Views/SettingsRoot.swift`
- Notes: update "Main window", "Notifications"

**Interfaces:** consumes everything above. Produces:
- A `Settings` scene (⌘,) with `SettingsRoot`: builds `AgentSettings` from `workspace.engineDescriptors`, `workspace.catalog(for:folder: nil)`, the catalog's modes (without those marked `isReportedOnly`), `workspace.defaults(for:)`, `setDefaults`, and `advisories`. The sidebar's Settings row opens it with `openSettings`.
- `NotificationService.post` drops what `NoticeChoices.wants` refuses (read from the two stored switches at each post), and delivers posts one after another in the order they came; an unanswered permission prompt still drops later ones. It reports whether notifications are blocked, read again when Settings appears.
- `MainWindow`: the context meter, `onRemoveFolder` → `removeExtraFolder`, `.refused(text)` shown through `ComposerDraft.show`, and the narrow-window overlay placed over the thread only, so the composer and its model chip stay reachable at every width.
- [ ] **Step 1:** implement; **Step 2:** all tests, the build, and the layer check: `grep -rniE "claude|codex|anthropic|openai" Packages/Sources/ShuttleCore Packages/Sources/ShuttleUI Shuttle --include=*.swift` finds only the imports and registration line in `ShuttleApp.swift` and comments citing the Clarc origin. **Step 3:** report.

### Task 8: Window run and finish

Done by the controller. Before it: copy `~/Library/Application Support/Shuttle` and `defaults export com.siolon.Shuttle` into the ledger folder, note the Mac's appearance; afterwards restore all three and compare. The real app from `scripts/build.sh`, process start time checked against the build; screenshots in `.superpowers/verification/`; scratch projects `.superpowers/spikes/runs/p7-window*`; Claude on Haiku, Codex on `gpt-6-luna` low, "Read only" or "Workspace" before the first message.

- [ ] **Step 1: Settings.** ⌘, and the sidebar row open one page; defaults for both agents reach a new session's chips; ⌘N as one agent, then a model of the other, takes the other's default mode; unset sends nothing.
- [ ] **Step 2: Context.** The chip fills after opening and grows after a turn, in both agents; the popover's table and lists; after `/compact`; after a model change.
- [ ] **Step 3: Slash menu.** `/` shows the sections; arrows cross them and scroll; a skill prefix beats a command that only contains the text.
- [ ] **Step 4: Folders.** Add and remove one in both agents; after removal the agent asks before reading there.
- [ ] **Step 5: Codex.** The mode shown before opening a session equals the mode after; a subagent's approval card; one listing per write (log or process count).
- [ ] **Step 6: Looks.** Light and dark: window, menus, popover, Settings, cards, sheets; at 900 pt width with the panel open the model chip is reachable; the log sheet follows.
- [ ] **Step 7: Plan 6 regressions, since Chris has not tested it:** a turn with an edit and Undo in both agents, Stop leaving a task, plan card, relaunch.
- [ ] **Step 8: Hygiene.** Quit; no process of this run left (by PID); scratch Codex threads archived; support folder, defaults and appearance restored.

## Plans after this one

None. Left for Chris: his end-to-end test, including answering the notification prompt and clicking a banner. Known gaps, not planned: auto-preview of pasted URLs, paths and long text (spec goals 6 and 7), side chat, edit-and-resend and fork (spec non-goals for v1).
