# Shuttle Plan 6: Codex Engine Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A `CodexEngine` module that runs Codex sessions over `codex app-server` (one connection per open session) on the existing engine contract, registered with one line, plus the contract and core changes this exposes: sessions start from the user's own agent config (Claude too), agent facts come from the agents at runtime, ids the agent assigns, one agent per session chosen by the first message, and two "does not report" capability flags.

**Architecture:** `ShuttleCore` gains the capabilities Codex needs (agent-assigned ids, runtime permission modes, command groups, a conversation transcript, context numbers, an engine-level catalog call, engine-supplied delete wording) and the `Workspace` learns id aliases, switching an empty session's agent, the last-used agent and a catalog refresh at launch. `ClaudeEngine` stops sending defaults it made up and reads the CLI's own. `CodexEngine` is a new module: a JSON-RPC connection, one event mapper for live and history, a live session, an engine-owned utility connection for listing and catalogs, and Shuttle-side undo by reversing the turn's patches. `ShuttleUI` and the app read engines from the workspace instead of a single descriptor.

**Tech Stack:** Swift 6.4 toolchain, SwiftUI with AppKit where needed, macOS 15+, local Swift package (tools 6.2), swift-testing. Apple frameworks only.

**Spec:** `docs/superpowers/specs/2026-12-19-shuttle-design.md` ("The engine contract", "CodexEngine", "Session core" One agent per session / Switching models / Sending while it's working, goal 8 and the anti-goal about a third agent). Mockup: https://claude.ai/artifact/KrqmjNF3zfkhRbWo3c8GBV, local copy `.superpowers/mockup/Main.dc.html` (the model picker's "OpenAI" group). Captures: `docs/spikes/2026-12-codex-app-server.md` (C1–C19, Codex) and `docs/spikes/2026-12-claude-control-channel.md` **Q14** (Claude defaults); full reports `capture-A-report.md`, `capture-B-report.md`, `capture-C-report.md` in the ledger folder. Codex fixtures: `Packages/Tests/CodexEngineTests/Fixtures/` (one `{"dir":"client"|"server","t":ms,"msg":<JSON-RPC>}` per line); Claude: `claude-p6-*.ndjson`. Experimental app-server schema: `.superpowers/spikes/out/p6a-schema-exp/`. Why the code is the way it is: `docs/notes/implementation-notes.md`. Ledger and rulings: `.superpowers/sdd/2026-12-20-shuttle-06-codex-engine/progress.md`.

## Global Constraints

- Folder `~/Documents/Claude/Shuttle`, git branch `main`. macOS 15.0 minimum; Swift 6 language mode; App Sandbox off; Hardened Runtime on. No third-party dependencies.
- **Layer rule:** `ShuttleCore`, `ShuttleUI` and the app never mention a specific CLI, its tool names, commands, modes, flags, file layout or wire format. Views display names and text an engine supplied and never branch on them or on an engine id. The only place an engine module is named is the app's registration (`Shuttle/ShuttleApp.swift`). Where the interface or core needs to differ per agent, that is a capability missing from the contract: add it to the contract. Goal 8's test: Codex is a new module plus one registration line.
- **No hard-coded agent facts (Chris, 2026-12-20: "if you're hard coding something you're likely doing it wrong"):** models, default model/effort/fast/permission mode, permission modes and their names, commands, skills, plugins and usage window titles come from the agent at runtime. A value built into Shuttle is only a fallback until the agent answers, and the saved last-reported value beats it. What stays built in, and why (the agent does not report it): Claude's permission-mode list with names and one-line summaries, and Claude effort level names; Codex permission-mode summaries for its three built-in profiles (the server returns `description: null`); the current-vs-more model split for Codex (rule: newest version per family, from the ids); command names that map to Shuttle's own actions or to app-server methods; usage window wording ("5-hour", "Weekly") derived from `windowDurationMins`.
- **Defaults from the user's own config (Chris, 2026-12-20):** a new session sends no model, effort, fast or permission mode unless the user picked one; it shows what the agent reports (Claude: `initialize.current_permission_mode` and `get_settings.applied`; Codex: the `thread/start` response). Until then the chip and mode menu show no value. Codex threads never get config Shuttle made up (no `tools.update_plan`, no reasoning `summary`).
- **Comment rule (Chris):** no comment by default; add one only when naming and structure can't make the code clear. One line at most. Anything longer goes in `docs/notes/implementation-notes.md` under a heading, and the code may point at it in one line (`// See docs/notes/implementation-notes.md#codex-undo`). Never restate what the code does. Never narrate the change or the conversation ("new", "fixed", "as requested", "ported"). `// MARK: -` labels are fine. The Clarc origin header is exempt.
- **Clarc files:** a file copied or adapted from Clarc starts with `// Copied from Clarc (https://github.com/ttnear/Clarc), <Clarc path>, Apache License 2.0. Changed: <what, in a few words>.`
- **No commits:** never commit, never change git state. Each task ends with "Report".
- **Real agent data is off limits to tests:** no test reads, writes or deletes anything under the real `~/.claude` or `~/.codex`. Every path into agent storage takes an injectable root. Fixtures only, except the live tests in Task 7, which run the real `codex` in scratch folders under `.superpowers/spikes/runs/` and archive the threads they create.
- Real-CLI runs unset every `CLAUDE*`, `ANTHROPIC*`, `MCP_*`, `CODEX_*` and `OPENAI_*` variable, run in scratch folders under `.superpowers/spikes/runs/`, on `--model haiku` (Claude) or the cheapest current Codex model (`gpt-6-luna`, effort `low`). Codex scratch threads always pass an explicit restricted mode (this machine's config defaults to full access with approvals off). Stop only processes you started, by PID; never `pkill claude` or `pkill codex`.
- Never read, keep or log account emails, account/user/org ids, tokens, billing or credit fields. From Claude's `get_settings` decode only `applied.model`, `applied.effort` and `effective.fastMode` (the reply holds the user's whole merged settings); never log it. From Codex's `config/read` decode only the keys a task names. From `account/rateLimits/*` only windows, percentages, durations, reset times, `planType` and `rateLimitReachedType`.
- Never offer Codex's `acceptWithExecpolicyAmendment` (it writes a permanent global rule to `~/.codex/rules/`), never call `thread/delete` (Chris: delete archives), never call `thread/resume` on the utility connection (it loads the thread and starts every MCP server).
- **Chris's decisions (2026-12-20):** defaults from the user's config, Claude and Codex alike; nothing hard-coded the agent reports; each session loads its commands, skills and plugins from its own agent for its own folder and refreshes when the agent reports a change; deleting a Codex session archives it; Codex Stop ends the reply and a command still running moves to the Activity panel as a background task with its own Stop; a new session (⌘N) starts as the agent last used; a new Claude session follows the user's `fastMode` setting.
- Copy: model group header = the engine's display name ("Claude", "OpenAI"); Codex delete confirmation note "It is archived in Codex, where it can be restored." (Claude keeps "Its history moves to the Trash."); panel line for an engine without background tasks "This agent doesn't report background tasks."; Codex mode names "Read only", "Workspace", "Auto-review", "Full access", "Plan"; Codex mode summaries (from the Codex TUI, the only wording that exists) "Reads files; asks before edits and internet access", "Edits files in the workspace; asks before internet access or edits outside it", "Edits in the workspace; an automatic review approves other actions", "Edits anywhere and uses the internet without asking", "Explores and proposes a plan before editing"; a read-back mode matching none of them is shown as "Custom (from config)" with summary built from the values (for example "Workspace write · never asks"); Codex plan card choices "Yes, implement this plan" and "Keep planning".
- Parked as plausible but unverified, not findings unless reproduced: SIGKILL escalation hitting only the CLI; pipe readers held by a grandchild; a turn left open after a failed stdin write; a partly unreadable background-task list; a control that times out but is written later; a control overtaking a queued message; the interrupt flag not cleared on a rejected interrupt; a task hidden after its row was shown; a foreground command later backgrounded; the Plan 3–5 parked items in their rulings files.

## Review Focus

1. **Another thread's events never reach this thread.** A subagent's stream arrives on the parent's connection under its own `threadId`; none of it may become a thread row, a turn, a usage reading or a settings change of the parent. Test: Task 5 `childThreadEventsOnlyUpdateTheSubagentTask` (`codex-subagent.jsonl`).
2. **A late `item/completed` never opens or reopens a turn.** After `turn/completed` (interrupted, or a command left running), the command's completion only finishes its task row. Tests: Task 5 `lateCommandCompletionFinishesTaskOnly` (`codex-interrupt-command-completes-late.jsonl`, `codex-background-process.jsonl`).
3. **One session, one sidebar row, through an id the agent assigns.** A new Codex session gets the server's thread id after `thread/start`, a never-delivered one gets another id on reopen, and after relaunch the agent lists it under its own id: the sidebar shows one row, with the title override, settings, saved tasks, undo marks and selection kept. Tests: Task 2 `assignedIDKeepsOneRow`, `reopenBeforeFirstMessageReplacesAlias`, `aliasSurvivesRelaunch`.
4. **Undo never overwrites a user's later edit.** A Codex undo dry-runs every reversed hunk first and applies nothing if any fails; an added file is removed only if its content is unchanged, a deleted file is recreated only if the path is absent. Tests: Task 6 `undoRefusesWhenAHunkNoLongerApplies`, `undoKeepsEditedAddedFile`, `undoDoesNotOverwriteRecreatedFile`.
5. **Shuttle never overrides what the user's config decides.** A new session sends no model, effort, fast or mode; a mode change keeps the config's network access and the session's extra folders. Tests: Task 3 `launchWithoutChoicesSendsNoDefaults`; Task 5 `modeChangeKeepsNetworkAndExtraRoots`; Task 6 `threadStartOmitsUnchosenSettings`.

## Execution notes for the controller

- Ledger: `.superpowers/sdd/2026-12-20-shuttle-06-codex-engine/progress.md` (git-ignored); `pkg.sh snap` / `pkg.sh diff LABEL BASETREE` there.
- Every implementer and reviewer runs on Opus; the final whole-plan review runs on Fable.
- Task reviews by risk: review Tasks 1 (contract every later task builds on), 2 (workspace ids and persistence), 3 (changes shipped Claude behavior), 4 (concurrency and wire), 5 (wire formats, thread routing), 6 (undo writes user files; approvals). Skip 7 (engine wiring and live tests are themselves verification) and 8 (UI and wiring; the window run in Task 9 and the final review cover them).
- Order and parallelism: 1 → (2 ∥ 3 ∥ 4) → 5 → 6 → 7 → 8 → 9. The parallel three touch disjoint files except `docs/notes/implementation-notes.md` (each adds its own headings).
- Tests: `cd Packages && swift test`. App: `scripts/build.sh`.
- Task 9's window run is done by the controller with Chris's computer-use approval (full-screen tools only while holding full-screen control; see the Plan 6 pickup prompt).

---

## File structure

```
Packages/Package.swift                                T4: CodexEngine target + CodexEngineTests (resources: Fixtures)
Packages/Sources/ShuttleCore/
  Engine/AgentEngine.swift        T1: capabilities flags, descriptor.deletedHistoryNote, catalog(in:), EngineID statics out
  Engine/Catalog.swift            T1: EngineCatalog.permissionModes, SlashCommand.group, ModelOption.defaultEffort
  Engine/EngineEvent.swift        T1: TaskOutput.conversation, ContextUsage, .contextUsage
  Wire/JSONValue.swift, Wire/NDJSONLineBuffer.swift   T1 (moved from ClaudeEngine, `package` access)
  Session/SessionModel.swift      T1: contextUsage
  Workspace/Workspace.swift       T2: aliases, changeEngine, newSessionEngine, refreshCatalogs, nil defaults
  Workspace/WorkspaceStore.swift  T2: aliases, lastUsedEngine
  Workspace/CatalogStore.swift    T2: keep unregistered engines' catalogs
Packages/Sources/ClaudeEngine/
  ClaudeEngine.swift, ClaudeLiveSession.swift, ClaudeArguments.swift, Wire/ClaudeInitialize.swift,
  Wire/ClaudeSettings.swift (create), ClaudeBundledCatalog.swift   T3
Packages/Sources/CodexEngine/
  Wire/CodexConnection.swift      T4: process, JSON-RPC framing, requests, server requests, notifications
  Wire/CodexTransport.swift       T4: Transport protocol, process transport
  Wire/CodexMessages.swift        T4: request/notification decoding helpers (lenient)
  Wire/CodexModes.swift           T5: mode list, apply and read back
  Wire/CodexCatalog.swift         T5: model/list, skills/list → EngineCatalog
  Wire/CodexEventMapper.swift     T5: notifications and items → EngineEvent (live and history)
  Wire/CodexItems.swift           T5: item → ToolCall/ToolResult/FileChange
  Wire/CodexUsage.swift           T5: rate limits → PlanUsage, token usage → TurnUsage/ContextUsage
  CodexLiveSession.swift          T6
  CodexUndo.swift                 T6: reverse-patch undo
  CodexUtility.swift              T7: engine-owned connection for list/read/archive/catalog
  CodexEngine.swift               T7
Packages/Sources/ShuttleUI/
  Menus/ModelMenuItems.swift, Menus/ModelPicker.swift, Sidebar/SidebarView.swift,
  Activity/ActivityPanel.swift, Activity/TaskSections.swift, Activity/UsageSection.swift   T8
Shuttle/ShuttleApp.swift, Shuttle/Views/MainWindow.swift   T8
```

---

### Task 1: Contract for a second agent

**Files:**
- Modify: `Packages/Sources/ShuttleCore/Engine/AgentEngine.swift`, `Engine/Catalog.swift`, `Engine/EngineEvent.swift`, `Session/SessionModel.swift`
- Move (to `ShuttleCore/Wire/`, access `package`): `Packages/Sources/ClaudeEngine/Wire/JSONValue.swift`, `Wire/NDJSONLineBuffer.swift` (keep the Clarc header)
- Modify (compile only): `ClaudeEngine/**` call sites, test fakes, `Shuttle/**`
- Test: `Packages/Tests/ShuttleCoreTests/EngineContractTests.swift` (create), `SessionModelTests.swift`
- Notes: add "Engine capabilities", "Context usage"; update "Catalog"

**Interfaces (all `public`, `Sendable`, `Equatable`):**
- Produces:
  - `EngineCapabilities` gains `reportsBackgroundTasks: Bool`, `reportsPlanUsage: Bool`, `assignsSessionIDs: Bool` (init parameters, defaults `true`, `true`, `false`). `permissionModes` stays: the engine's fallback list.
  - `EngineDescriptor` gains `deletedHistoryNote: String` (init parameter, default `"Its history moves to the Trash."`).
  - `EngineCatalog` gains `permissionModes: [PermissionModeOption]` (init parameter, default `[]`; empty means "use the descriptor's list") and `public func modes(fallback: [PermissionModeOption]) -> [PermissionModeOption]`.
  - `enum CommandGroup: String, Codable { case command, skill, plugin }`; `SlashCommand` gains `group: CommandGroup?` (init parameter, default nil). `StoredCommand` in `CatalogStore` round-trips it.
  - `ModelOption` gains `defaultEffort: String?` (init parameter, default nil).
  - `TaskOutput` gains `case conversation(String)` (an agent-side transcript id only the engine can read); Codable round-trips.
  - `struct ContextUsage: Codable { usedTokens: Int; windowTokens: Int }`; event `case contextUsage(ContextUsage)`; `SessionModel.contextUsage: ContextUsage?` (`public internal(set)`), set by the event, kept through `loadHistory`.
  - `AgentEngine` gains `func catalog(in folder: URL) async throws -> EngineCatalog` (the engine's models and the folder's commands without a session; Task 2 calls it at launch).
  - `EngineID.claude` and `.codex` leave ShuttleCore; `ClaudeEngine` declares `extension EngineID { public static let claude = EngineID(rawValue: "claude") }`, Task 7 declares `.codex`. Core and UI tests use their own ids (e.g. `EngineID(rawValue: "fake")`).
  - `JSONValue` and `NDJSONLineBuffer` live in ShuttleCore with `package` access (generic JSON, not a wire format; no public API change).

- [ ] **Step 1: Write the failing tests** in `EngineContractTests.swift`:
  - `catalogModesFallBackToDescriptor`: `EngineCatalog(current:[], more:[], commands:[]).modes(fallback: [a])` is `[a]`; with `permissionModes: [b]` it is `[b]`.
  - `taskOutputConversationRoundTrips`: `.conversation("01a2…")` encodes and decodes equal; `.log` and `.transcript` still do.
  - `slashCommandGroupRoundTripsThroughStore`: a `StoredCommand` from a command with `group: .plugin` decodes with `.plugin`; one saved before this change (no key) decodes with nil.
  - `capabilityDefaultsKeepTodaysBehavior`: an `EngineCapabilities` built without the three new arguments has `reportsBackgroundTasks == true`, `reportsPlanUsage == true`, `assignsSessionIDs == false`.
  - In `SessionModelTests`: `contextUsageEventIsKept` (`.contextUsage(ContextUsage(usedTokens: 21545, windowTokens: 258400))` sets it; `loadHistory` with one keeps it).
- [ ] **Step 2: Run them to verify they fail.** `cd Packages && swift test --filter "EngineContractTests|SessionModelTests"` — fails to compile.
- [ ] **Step 3: Implement the types, move the two wire helpers, and fix every call site** (`ClaudeEngine` gets `catalog(in:)` throwing `ClaudeEngineError.cliMissing` until Task 3; test fakes return `.empty`). Write the notes headings.
- [ ] **Step 4: Run all tests and the build.** `cd Packages && swift test` — all pass; `scripts/build.sh` — succeeds, 0 warnings. `grep -rn "EngineID.claude\|EngineID.codex\|\.claude\b" Packages/Sources/ShuttleCore Packages/Sources/ShuttleUI` — no hits.
- [ ] **Step 5: Report.**

### Task 2: Workspace for two agents

**Files:**
- Modify: `Packages/Sources/ShuttleCore/Workspace/Workspace.swift`, `WorkspaceStore.swift`, `CatalogStore.swift`
- Test: `Packages/Tests/ShuttleCoreTests/WorkspaceAgentsTests.swift` (create), `CatalogStoreTests.swift`
- Notes: add "Agent-assigned session ids", "One agent per session"; update "Workspace", "Catalog", "Controls before the first message" (no made-up defaults)

**Interfaces:**
- Consumes: Task 1's `assignsSessionIDs`, `catalog(in:)`, `EngineCatalog.permissionModes`.
- Produces:
  - Ruling R1 (aliases): `SessionRef.sessionID` is Shuttle's id for life. `workspace.json` gains `aliases: [String: String]` (Shuttle id → agent id). When a hosted controller's model reports `.sessionStarted(id:)` with an id different from its ref's, the workspace records the alias (replacing an older one: a session that never delivered a message gets a new agent id on reopen) and saves. `resolve` uses the alias for `resumeSessionID`, `history(of:)`, `deleteSession` and `transcript`; listing maps each listed agent id that is an alias target back to its Shuttle id, so titles, settings, undo marks, tasks (`ActivityStore`) and selection stay keyed as before. Deleting a session forgets its alias. Engines with `assignsSessionIDs == false` never get an alias unless their reported id differs (none today).
  - `public var newSessionEngine: EngineID` — the engine of the session Chris most recently sent a message in (`onFirstSend` and every later send record it; saved as `lastUsedEngine` in `workspace.json`), else the first registered engine.
  - `public func changeEngine(of ref: SessionRef, to engine: EngineID, model: String) -> SessionRef` — the one operation for "pick the other agent's model in an empty session": refuses (returns `ref`) unless the session has no user message and is not busy; otherwise starts a new session in the same project with `engine`, the old settings minus model, effort, permission mode and fast (agent-specific), plus `model`, forgets the old one as `changeFolder` does, selects and returns the new ref. Records `newSessionEngine = engine`.
  - `public var engineDescriptors: [EngineDescriptor]` — registered engines in registration order (Task 8 builds the picker and panel from it).
  - `public func refreshCatalogs() async` — Ruling R3: once per launch (and callable again), for each engine, `catalog(in:)` for the selected session's folder (else the first project's, else the home folder); a non-empty result goes through `noteCatalog`; a throw leaves the saved catalog. `startWatchingHistory()`'s caller in the app also starts this.
  - New sessions no longer get a permission mode from the app: `newSession(in:engine:)` drops its `permissionMode` parameter (Plan 3 ruling T10c superseded); `SessionSettings()` sends nothing.
  - `CatalogStore`: entries for engines not registered this launch are loaded aside and written back unchanged on save (as `otherEnginesUsage` does for usage).

- [ ] **Step 1: Write the failing tests** in `WorkspaceAgentsTests.swift`, with a fake engine whose live session emits `.sessionStarted(id:)` with an id of its choosing and whose `sessions(in:)` returns what the test sets:
  - `assignedIDKeepsOneRow`: a new session on an `assignsSessionIDs` fake reports `"agent-1"`; after a send and a listing that returns `"agent-1"`, the project shows one row whose ref has the Shuttle id, with the rename applied before the listing kept.
  - `reopenBeforeFirstMessageReplacesAlias`: the fake reports `"agent-1"`, the controller suspends before any delivery, the reopen reports `"agent-2"`; the alias is `"agent-2"` and a later listing of `"agent-2"` shows one row.
  - `aliasSurvivesRelaunch`: a second `Workspace` on the same storage resolves the Shuttle id to `"agent-1"` for `history(of:)` (the fake records the id it was asked for), keeps the saved task list and undo marks under the Shuttle id, and restores the selection.
  - `deleteUsesAgentIDAndForgetsAlias`.
  - `changeEngineSwitchesEmptySessionOnly`: an empty new session on engine A switches to B with the model (new ref, B, request.model set, mode/effort/fast nil, extra folders kept, old ref gone); a session with a user message returns the same ref.
  - `newSessionEngineFollowsLastSend`: with engines [A, B], it is A at first, B after a send in a B session, still B after relaunch.
  - `newSessionSendsNoDefaults`: `newSession(in:engine:)`'s controller request has nil model, effort, permission mode and fast.
  - `refreshCatalogsAsksEveryEngine`: both fakes' `catalog(in:)` are called with the selected session's folder; a thrown error keeps the saved catalog.
  - In `CatalogStoreTests`: `unregisteredEngineCatalogSurvivesSave`.
- [ ] **Step 2: Run them to verify they fail.** `swift test --filter "WorkspaceAgentsTests|CatalogStoreTests"`.
- [ ] **Step 3: Implement** (aliases in `WorkspaceStore`, decoded leniently: a missing key is empty). Fix the callers of `newSession(in:engine:permissionMode:)` (Task 8 finishes the app side; until then the sidebar compiles without the mode).
- [ ] **Step 4: Run all tests and the build.** All pass; 0 warnings.
- [ ] **Step 5: Report.**

### Task 3: Claude starts from the user's settings

**Files:**
- Modify: `Packages/Sources/ClaudeEngine/ClaudeLiveSession.swift`, `ClaudeEngine.swift`, `ClaudeArguments.swift`, `Wire/ClaudeInitialize.swift`, `ClaudeBundledCatalog.swift`
- Create: `Packages/Sources/ClaudeEngine/Wire/ClaudeSettings.swift`
- Test: `Packages/Tests/ClaudeEngineTests/ClaudeDefaultsTests.swift` (create), `ClaudeInitializeTests.swift`, `ClaudeArgumentsTests.swift`
- Notes: add "Starting from the user's settings"; update "Catalog from initialize", "Fast mode", "Opening a session"

**Interfaces:**
- Consumes: Task 1's `CommandGroup`, `catalog(in:)`.
- Produces (behavior, no new public API beyond Task 1's):
  - Launch flags only for what the request holds (already so); `ClaudeArguments` gains no default. New sessions now come without a mode (Task 2).
  - At open, after the `initialize` reply: emit `.permissionModeChanged(current_permission_mode)` (wire `default` stays `default`), then send `get_settings` (control subtype `get_settings`, unwaited like `get_usage`, never on the send-order chain) and emit `.modelChanged(applied.model)` and `.effortChanged(applied.effort)` from its reply. Resend `get_settings` after every successful `set_model` reply and emit `.effortChanged` from it (effort follows the model silently, Q14 §3).
  - Fast (Chris): when the request's `fastMode` is nil and `get_settings.effective.fastMode == true`, send the fast opt-in the way `fastModeAtOpen` does today (after the reply, not at spawn).
  - Catalog: `current` = entries without `overflow: true` (the CLI's own split), `more` = with it; `defaultEffort` nil (the CLI reports none per model). Commands get `group`: `builtin == true` → `.command`, a name containing `:` → `.plugin`, else `.skill`. `ClaudeBundledCatalog` keeps only `action(for:)` and the five `available: false` terminal commands; its model list goes (the saved catalog is the fallback).
  - `ClaudeEngine.catalog(in folder:)`: spawn the CLI in `folder` as `open` does with no resume and a fresh session id, send `initialize`, return its catalog, close; nothing is sent, so nothing is saved.
  - `ClaudeEngine.descriptor`: capabilities as today plus the Task 1 flags at their defaults; `bundledCatalog` = commands only.
  - Before implementing, one capture (scratch, Haiku): does `/reload-skills` or `/reload-plugins` produce any line or control reply listing commands? If one does, emit `.catalog` from it; if not, record that a Claude session's commands refresh at its next launch and skip it.

- [ ] **Step 1: Write the failing tests** in `ClaudeDefaultsTests.swift`, replaying the `claude-p6-*` fixtures through the live session's line handling:
  - `launchWithoutChoicesSendsNoDefaults`: `ClaudeArguments.build` for a request with nil model/effort/mode/fast has no `--model`, `--effort` or `--permission-mode`; `--allow-dangerously-skip-permissions` stays.
  - `startingModeModelAndEffortFromTheCLI` (`claude-p6-no-flags-user-settings`): events include `.permissionModeChanged("auto")`, `.modelChanged("claude-opus-5-5")`, `.effortChanged("high")`; the written lines include one `get_settings` after `initialize`.
  - `projectSettingsAreRead` (`claude-p6-no-flags-project-settings`): `plan`, `claude-haiku-5-5`, `low`.
  - `effortRereadAfterSetModel` (`claude-p6-set-model-moves-effort`): after a `set_model` reply a `get_settings` is written and `.effortChanged("medium")` follows for Haiku.
  - `fastFollowsSettingsWhenUnchosen` (`claude-p6-no-flags-project-fast-mode`): with request fast nil, the fast opt-in is written after the `get_settings` reply; with request fast `false`, it is not.
  - `getSettingsIsNeverLogged`: no stored or emitted value contains a key from `effective` other than `fastMode` (feed a reply with `"hooks"` and `"env"` and assert no event text contains them).
  - In `ClaudeInitializeTests`: `overflowSplitsCurrentAndMore` (Plan 4 fixture: five current, eight more), `commandGroupsFromBuiltinAndPluginNames`.
- [ ] **Step 2: Run them to verify they fail.** `swift test --filter "ClaudeDefaultsTests|ClaudeInitializeTests|ClaudeArgumentsTests"`.
- [ ] **Step 3: Implement** (`ClaudeSettings.swift` decodes the three keys and builds the control line). Do the `/reload-*` capture first and record its outcome in the notes.
- [ ] **Step 4: Run all tests and the build.** All pass; 0 warnings. `LiveClaudeTests` still pass when run.
- [ ] **Step 5: Report.**

### Task 4: Codex JSON-RPC connection

**Files:**
- Modify: `Packages/Package.swift` (target `CodexEngine` depending on `ShuttleCore`; test target `CodexEngineTests` with `resources: [.copy("Fixtures")]`)
- Create: `Packages/Sources/CodexEngine/Wire/CodexTransport.swift`, `Wire/CodexConnection.swift`, `Wire/CodexMessages.swift`
- Test: `Packages/Tests/CodexEngineTests/CodexConnectionTests.swift`, `Support/FixtureReplay.swift` (create)
- Notes: add "Codex connection"
- Starting point: Clarc's `CodexConnection` in `~/Documents/Claude/Clarc/Clarc/Services/CodexService.swift` (Clarc header on the files that adapt it)

**Interfaces:**
- Consumes: Task 1's `JSONValue`, `NDJSONLineBuffer`; `CLILocator` (`locate("codex")`, `environment()`).
- Produces (internal to the module unless marked):
  - `protocol CodexTransport: Sendable { func write(_ line: Data) async throws; var lines: AsyncStream<Data> { get }; func close() async; func terminateNow() }`; `ProcessTransport(executable:environment:folder:)` spawns `codex app-server` (no other arguments) in its own process group, ignores SIGPIPE as `ClaudeLiveSession` does, keeps a stderr tail, and on `close()` closes stdin, waits up to 1 s, then signals the group.
  - `actor CodexConnection` with `init(transport:)`, `func initialize(clientName: String, version: String) async throws` (sends `{"clientInfo":{"name":"shuttle","title":"Shuttle","version":…},"capabilities":{"experimentalApi":true}}` then the `initialized` notification), `func request(_ method: String, _ params: JSONValue) async throws -> JSONValue` (integer ids from 1, a JSON-RPC error throws `CodexError.rejected(code:message:)`, the connection ending throws `CodexError.closed`, a 60 s timeout throws `.timedOut`), `func notify(_ method: String, _ params: JSONValue) async throws`, `func respond(to id: JSONValue, result: JSONValue) async throws`, `func respondError(to id: JSONValue, code: Int, message: String) async throws`, and `var incoming: AsyncStream<CodexIncoming>`.
  - `enum CodexIncoming { case notification(method: String, params: JSONValue); case serverRequest(id: JSONValue, method: String, params: JSONValue); case ended(exitCode: Int32, stderrTail: String) }` — server request ids are kept as `JSONValue` (integers from 0 per connection on the wire).
  - Notifications listed under "dropped" in the spike doc (`mcpServer/startupStatus/updated`, `turn/moderationMetadata`, `remoteControl/status/changed`) are dropped here; unknown methods pass through (the mapper ignores what it doesn't know).
  - `enum CodexError: Error, LocalizedError { cliMissing, rejected(code: Int, message: String), closed, timedOut }` with plain-English descriptions naming "Codex".
  - Test support: `FixtureReplay` reads a fixture into `[(dir, t, msg)]`, and `ReplayTransport` answers each client request with the fixture's response of the same method in order and then delivers the server lines that follow it.

- [ ] **Step 1: Write the failing tests** in `CodexConnectionTests.swift`:
  - `initializeSendsExperimentalCapability` (`codex-initialize.jsonl`): the first written line is `initialize` with `capabilities.experimentalApi == true` and `clientInfo.name == "shuttle"`; then `initialized`.
  - `responsesMatchByID`: two concurrent requests answered out of order each get their own result.
  - `jsonRPCErrorThrowsRejected` (`codex-interrupt-command-and-text-errors.jsonl`, "no active turn to interrupt") → `.rejected(code: -32600, …)`.
  - `serverRequestIsDelivered` (`codex-approval-command-accept.jsonl`): an `item/commandExecution/requestApproval` arrives as `.serverRequest(id: 0, …)`; `respond` writes `{"id":0,"result":{"decision":"accept"}}`.
  - `noisyNotificationsAreDropped` (`codex-initialize.jsonl`): no `mcpServer/startupStatus/updated` reaches `incoming`.
  - `pendingRequestsFailWhenTheConnectionEnds`.
  - `processTransportStopsItsGroup`: a `sh` script that starts `sleep 30` in the background as the "server"; after `close()` neither process is alive.
- [ ] **Step 2: Run them to verify they fail.** `swift test --filter CodexConnectionTests`.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run all tests and the build.** All pass; 0 warnings.
- [ ] **Step 5: Report.**

### Task 5: Codex events, catalog, modes and usage

**Files:**
- Create: `Packages/Sources/CodexEngine/Wire/CodexEventMapper.swift`, `Wire/CodexItems.swift`, `Wire/CodexUsage.swift`, `Wire/CodexCatalog.swift`, `Wire/CodexModes.swift`
- Test: `Packages/Tests/CodexEngineTests/CodexEventMapperTests.swift`, `CodexCatalogTests.swift`, `CodexModesTests.swift`, `CodexUsageTests.swift`
- Notes: add "Codex events", "Codex modes", "Codex catalog", "Codex plan usage"

**Interfaces:**
- Consumes: Task 4's `CodexIncoming`, `FixtureReplay`; Task 1's types.
- Produces:
  - `struct CodexEventMapper` (value type, `mutating func map(_ incoming: CodexIncoming) -> [EngineEvent]`, `init(threadID: String)`) and `static func historyEntries(turns: [JSONValue]) -> [HistoryEntry]` sharing the same item mapping (live and history agree; spike C12: `thread/turns/list` full items equal the live ones).
  - Routing: a notification whose `threadId` differs from the session's thread never produces a thread, turn, usage, settings or approval event; a child thread named in a `subAgentActivity` item only updates that subagent's task (`.taskProgress` with an activity line from its latest item, at most one per second).
  - Turns: `turn/started` → `.turnStarted(.user)` (Shuttle starts every turn; it never uses `thread/queue/*`); `turn/completed` → close every open agent message, then `.turnFinished(TurnUsage)` with outcome from `status` (`completed`, `interrupted`, `failed` with `error.message`), tokens = the `tokenUsage.total` delta since `turn/started` (input = `inputTokens − cachedInputTokens`, `cacheReadTokens` = cached, `cacheCreationTokens` = `cacheWriteInputTokens`), `durationMs` from the turn.
  - Items (`CodexItems`): `userMessage` → `.userMessage(id:delivery: .started)` with the id from `clientId` when it is a UUID, else from the item id (a UUIDv7); history gives `.userMessage(UserMessage)` with the same id rule and `localImage`/`skill` parts as attachments/text. `agentMessage` deltas → `.assistantText(messageID: item.id, text:)` (accumulated); an empty `reasoning` item → nothing, a non-empty one → `.thinking`. `commandExecution` → `.toolCall` (kind from `commandActions[0].type`: `read` → read, `listFiles`/`search` → search, else command) and `.toolResult` with `aggregatedOutput`, `exitCode`, failed/declined as error/denied. `fileChange` → `.toolCall` kind edit and a `.toolResult` with `FileChange`s parsed from `changes[]` (`add` diff is the whole new content, `delete` diff the whole old content, `update` a unified hunk with optional `move_path`). `contextCompaction` → `.compacted`. `enteredReviewMode`/`exitedReviewMode` → `.commandOutput`. `plan` item completed → `.approvalRequested(.plan(text:approvals:))` with `approvals = [ModeSwitch(title: "Yes, implement this plan", modeID: <the mode the session was in before Plan>)]` and id `"plan:" + item.id`. An `agentMessage` with `delivery: "async"` and `questions` → `.approvalRequested(.questions(…))` (id = item id, options as labels, `allowsMultiple: false`).
  - Background work: a `commandExecution` still open at `turn/completed` → `.taskStarted(TaskSnapshot(id: item.id, kind: .command, description: <command without the shell wrapper>, toolCallID: item.id, startedAt: startedAtMs, isBackground: true))`; its later `item/completed` → `.taskFinished(id:status: completed when exitCode == 0 else failed, outputFile: nil, summary: nil)` and never a turn. `subAgentActivity` started/completed → `.taskStarted` kind subagent (description from `agentPath`/nickname) / `.taskFinished`, with `.taskProgress(output: .conversation(agentThreadId))`.
  - Approvals: `item/commandExecution/requestApproval` → `.tool(name: "Command", summary: command, detail: reason, sessionRule: "this exact command", switchMode: nil)`; `item/fileChange/requestApproval` → `.tool(name: "Edit", summary: <paths from the item/started it names>, detail: reason, sessionRule: "edits to these files", switchMode: nil)`; `item/permissions/requestApproval` → `.tool(name: "Permissions", summary: <what it asks>, detail: reason, sessionRule: nil, switchMode: nil)`; id = the JSON-RPC id as a string, `toolCallID` = `itemId`. `serverRequest/resolved` for an id still pending → `.approvalWithdrawn`. Any other server request is answered by the live session with a JSON-RPC error (Task 6).
  - Settings: the `thread/start`/`thread/resume` response and `thread/settings/updated` → `.modelChanged`, `.effortChanged`, `.fastModeChanged(isOn: serviceTier == "priority", unavailableReason: nil)`, `.permissionModeChanged(CodexModes.id(for:))`, `.extraFoldersChanged(runtimeWorkspaceRoots minus cwd)`.
  - Usage (`CodexUsage`): `thread/tokenUsage/updated` → `.contextUsage(ContextUsage(usedTokens: last.totalTokens, windowTokens: modelContextWindow))`; `account/rateLimits/updated` and `account/rateLimits/read` → `.planUsage(PlanUsage)`: one `UsageWindow` per present `primary`/`secondary`, `key` = `"\(limitId).\(windowDurationMins)"`, `title` from minutes (300 → "5-hour limit", 10080 → "Weekly limit", other multiples of 1440 → "N-day limit", else "N-hour limit"), `fraction` = `usedPercent / 100`, `resetsAt` from Unix seconds, severity critical when `rateLimitReachedType` is non-null, warning at ≥ 0.8, else normal; `planName` = `planType` capitalized (nil for "unknown"); `isComplete: true`.
  - `CodexCatalog.catalog(models: JSONValue, skills: JSONValue?) -> EngineCatalog`: visible models only; `ModelOption(id: model, displayName:, summary: description, resolvedID: model, effortLevels: supportedReasoningEfforts ids, supportsFast: !serviceTiers.isEmpty, isRecommended: isDefault, defaultEffort: defaultReasoningEffort)`; current = the newest version in each family (family = id with its version removed, e.g. `gpt-6.3-astra` → `gpt-astra`), in server order; the rest → more. Commands: Shuttle's actions (`model` → chooseModel, `fast` → toggleFast, `permissions` → openPermissionModes, `new` → newSession, `add-dir` → addFolder; group command), the method-backed commands (`compact`, `review`; group command; summaries "Summarize the conversation to free context", "Review the current changes"), and one per enabled skill (`name`, `description`, group `.plugin` when it has a `pluginId` or a `:` in its name, else `.skill`). `permissionModes` from `CodexModes`.
  - `CodexModes`: `static func options(profiles: JSONValue?, collaborationModes: JSONValue?) -> [PermissionModeOption]` with ids `read-only`, `workspace`, `auto-review`, `full-access`, `plan` in that order (the built-in profiles present in `permissionProfile/list`, `plan` only when `collaborationMode/list` has it, user-defined profiles after them with their server description or id), names and summaries from the Global Constraints copy; `static func id(for settings: JSONValue) -> String` (read-back: sandbox type + `approvalPolicy` + `approvalsReviewer` + collaboration mode → one of the ids, else `custom:<sandbox>:<policy>`); `static func option(forCustom id: String) -> PermissionModeOption` ("Custom (from config)", summary from the values); `static func overrides(for id: String, current settings: JSONValue) -> JSONValue` (the `turn/start`/`thread/settings/update` fields: `sandboxPolicy` built from the current policy with only its type changed, so `networkAccess` and `writableRoots` stay; `approvalPolicy`; `approvalsReviewer`; `collaborationMode` `{mode, settings:{model, reasoning_effort, developer_instructions:null}}` from the current model and effort).

- [ ] **Step 1: Write the failing tests** (each from the named fixture through `FixtureReplay` and the mapper):
  - `CodexEventMapperTests`: `commandEditTurn` (`codex-turn-command-edit-plan.jsonl`: one turn, a command call and result with exit 0, a file change +1 −1 on `data.txt`, an add of `hello.txt`, final text, `turnFinished` with the token delta and `durationMs 26677`); `liveAndHistoryAgree` (`codex-thread-read.jsonl` turns through `historyEntries` give the same items as the live run's events, ids included); `childThreadEventsOnlyUpdateTheSubagentTask` (`codex-subagent.jsonl`); `lateCommandCompletionFinishesTaskOnly` (`codex-interrupt-command-completes-late.jsonl` and `codex-background-process.jsonl`: one task started at `turn/completed`, finished later, turn count unchanged); `terminatedCommandFails` (`codex-background-terminal-terminate-one.jsonl`: status failed); `steerEchoMapsToClientID` (`codex-steer-midturn-queue.jsonl`); `approvalsMapToToolRequests` (command, file — with paths from the preceding `item/started` — and permissions fixtures); `resolvedWithdraws` (`codex-interrupt-while-approval-pending.jsonl`); `planItemBecomesPlanCard` and `asyncQuestionsBecomeQuestionCard` (`codex-plan-mode-answer-then-plan-item.jsonl`); `settingsUpdatesReportModelEffortFastMode` (`codex-turns-settings-per-turn.jsonl`, `codex-image-extra-folders-fast-tier.jsonl`); `emptyReasoningIsSkipped`; `failedTurnCarriesMessage` (modelNotFound case).
  - `CodexUsageTests`: `rateLimitsBecomeTwoWindows` (`codex-rate-limits.jsonl`: "5-hour limit" 0.20, "Weekly limit" 0.20, plan "Plus"); `contextFromLastTokens`; `turnUsageSubtractsCachedInput` (input 137643, cached 116955 → inputTokens 20688, cacheRead 116955).
  - `CodexCatalogTests`: `currentIsNewestPerFamily` (`codex-model-list.jsonl`: current = astra, sol, terra, luna in server order; hidden excluded); `fastFromServiceTiers`; `skillsBecomeCommands` (`codex-skills.jsonl`, plugin skill grouped `.plugin`).
  - `CodexModesTests`: `optionsFromProfilesAndModes` (`codex-permission-profiles-and-modes.jsonl`); `readBackMatchesEachMode` and `unknownTripleIsCustom` (never/workspace-write → `custom:…`); `modeChangeKeepsNetworkAndExtraRoots` (overrides from a current policy with `networkAccess: true` and two `writableRoots` keep both).
- [ ] **Step 2: Run them to verify they fail.** `swift test --filter CodexEngineTests`.
- [ ] **Step 3: Implement.** Decode leniently (a field of the wrong type is skipped, not the line; the experimental API changes). Every rule above that is not obvious from its test gets a line in the notes.
- [ ] **Step 4: Run all tests and the build.** All pass; 0 warnings.
- [ ] **Step 5: Report.**

### Task 6: Codex live session and undo

**Files:**
- Create: `Packages/Sources/CodexEngine/CodexLiveSession.swift`, `CodexUndo.swift`
- Test: `Packages/Tests/CodexEngineTests/CodexLiveSessionTests.swift`, `CodexUndoTests.swift`
- Notes: add "Codex sessions", "Codex undo", "Codex approvals and questions"

**Interfaces:**
- Consumes: Tasks 4 and 5.
- Produces: `final class CodexLiveSession: LiveSession` with `static func open(_ request: SessionRequest, connection: CodexConnection) async throws -> CodexLiveSession`:
  - Open: `initialize`; then in parallel `model/list` (paged to the end), `skills/list {cwds:[folder]}`, `permissionProfile/list {cwd}`, `collaborationMode/list` → `.catalog`; then `thread/resume {threadId, excludeTurns: true}` with only the settings the request holds, or `thread/start {cwd}` with only the settings the request holds (Ruling: never send what the user didn't pick; `model`, `serviceTier` "priority" for fast, the mode's overrides; effort and plan mode go with the first `turn/start`). From the response: `.sessionStarted(id: thread.id, model:)` and the settings events. `SessionRequest.newSessionID` is ignored (`assignsSessionIDs: true`).
  - `send`: text `/compact` → `thread/compact/start`; `/review [text]` → `review/start {target: {type: "uncommittedChanges"}}` (with text: `{type:"custom", instructions}`); `/<skill> rest` for a catalog skill → input `[{type:"text", text:"$<skill> rest"}, {type:"skill", name, path}]`; otherwise text plus each image attachment as `{type:"localImage", path: fileURL.path}`. With no turn running → `turn/start {threadId, input, clientUserMessageId: input.id.uuidString}` plus the pending settings overrides; with a turn running → `turn/steer {threadId, expectedTurnId, input, clientUserMessageId}`. A pending question card is answered by a normal message: it is withdrawn (`.approvalWithdrawn`) and the message is sent as a turn.
  - `perform`: `.setModel`, `.setEffort`, `.setFastMode`, `.setPermissionMode`, `.setExtraFolders` → when idle, `thread/settings/update` now; while a turn runs, kept and sent with the next `turn/start`. `.interrupt` → `turn/interrupt`. `.stopTask(id)` → `thread/backgroundTerminals/terminate {threadId, processId}` (processId remembered from the item); `terminated: false` is not an error.
  - `respond`: tool requests: `.allow` → `accept`, `.allowForSession` → `acceptForSession`, `.deny(interrupt: false)` → `decline`, `.deny(interrupt: true)` → `cancel` (a deny message, if any, is sent as the next turn's text after the turn ends); plan: `.allowAndSetMode(id)` → `thread/prepareApprovedPlan {threadId, markdown}`, then `turn/start` with the returned `prompt` and the mode's overrides (collaboration mode default); `.deny(message)` → `turn/start` with the message, still in plan mode; questions: `.answer` → `turn/start {input: [], toolOutput: {name: "request_user_input_async", output: "<title>: <answers joined by ", ">" one per line}}`; `.deny` → withdraw only. An unknown request id throws `ApprovalNotPending`. Unhandled server requests get `respondError(code: -32601, message: "Shuttle does not handle <method>.")`.
  - `undoFiles(before:preview:)` via `CodexUndo` (below); `close()` = connection close (stdin, 1 s, group signal); `terminateNow()`.
  - `CodexUndo` (Ruling: Codex has no file undo, spike C14): keeps every completed `fileChange` item by turn with the user message id that opened the turn (live) and, for a session from history, fetches `thread/turns/list {itemsView:"full"}` once. Undo before message M reverses every fileChange from M's turn onward, newest first: `update` → reverse hunk; `add` → remove the file if its content equals the added content; `delete` → write the old content if the path is absent. It dry-runs all reversals first; if any fails, `preview` lists every file and the real undo restores nothing and returns `FileUndo(canUndo: false, files:, error: "These files changed since: …")`. Command-made edits are not undone (as Claude's Bash edits). Paths are absolute as Codex reports them.

- [ ] **Step 1: Write the failing tests** with `ReplayTransport`:
  - `CodexLiveSessionTests`: `threadStartOmitsUnchosenSettings` (a request with nothing chosen writes `thread/start` with `cwd` only, and the events report `gpt-6.3-astra`, `medium`, `full-access` from `codex-config-read-omitted-defaults.jsonl`); `resumeExcludesTurns`; `sendWhileRunningSteers` (`codex-steer-midturn-queue.jsonl`: second send writes `turn/steer` with the running turn id); `settingsWaitForTheNextTurnWhileRunning`; `idleSettingsUpdateAtOnce`; `slashCompactAndReviewUseMethods`; `skillCommandSendsSkillItem` (`codex-skill-invocation.jsonl` input shape); `approvalDecisionsMapToWire` (four decisions → `accept`, `acceptForSession`, `decline`, `cancel`); `planApprovalPreparesAndStarts` (`prepareApprovedPlan` then `turn/start` with its `prompt` and `collaborationMode.mode == "default"`); `questionAnswerUsesToolOutput` (`codex-plan-question-answered-by-tool-output.jsonl` shape); `messageWithdrawsPendingQuestion`; `unknownServerRequestGetsError`; `stopTaskTerminatesProcess`.
  - `CodexUndoTests` (temporary folder, items from `codex-file-change-workspace-write.jsonl` with paths rewritten to it): `undoRestoresUpdateAddDelete`; `undoRefusesWhenAHunkNoLongerApplies` (edit one file after the turn → nothing restored, error names it); `undoKeepsEditedAddedFile`; `undoDoesNotOverwriteRecreatedFile`; `undoReversesLaterTurnsToo`; `previewListsFiles`.
- [ ] **Step 2: Run them to verify they fail.** `swift test --filter "CodexLiveSessionTests|CodexUndoTests"`.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run all tests and the build.** All pass; 0 warnings.
- [ ] **Step 5: Report.**

### Task 7: CodexEngine and live tests

**Files:**
- Create: `Packages/Sources/CodexEngine/CodexEngine.swift`, `CodexUtility.swift`
- Test: `Packages/Tests/CodexEngineTests/CodexEngineTests.swift`, `LiveCodexTests.swift`
- Notes: add "Codex engine", "Codex history"; update "Live CLI tests"

**Interfaces:**
- Consumes: Tasks 1, 4, 5, 6.
- Produces: `public struct CodexEngine: AgentEngine` with `public init(locator: CLILocator = .shared, executableOverride: URL? = nil, codexHome: URL = <CODEX_HOME from the login environment, else ~/.codex>, transport: (@Sendable (URL) throws -> any CodexTransport)? = nil)` and `extension EngineID { public static let codex = EngineID(rawValue: "codex") }`.
  - `descriptor`: id `.codex`, display name "OpenAI", CLI `codex`; capabilities `acceptsInputMidTurn`, `canInterrupt`, `canStopTasks`, `changesModelInPlace`, `changesEffortInPlace`, `canUndoFiles`, `supportsFastMode`, `addsFoldersInPlace`, `reportsBackgroundTasks`, `reportsPlanUsage`, `assignsSessionIDs` all true; `attachmentKinds: [.image]`; `permissionModes` = `CodexModes.options(profiles: nil, collaborationModes: nil)` (the five built-ins as the fallback); `bundledCatalog` = the command table only; `usagePageURL` nil; `deletedHistoryNote` "It is archived in Codex, where it can be restored."
  - `CodexUtility` (actor, Ruling R2): one lazily started connection (initialize only, no thread), closed after 60 s unused and at engine teardown; serializes `thread/list`, `thread/turns/list`, `thread/archive`, `model/list`, `skills/list`, `permissionProfile/list`, `collaborationMode/list`, `account/rateLimits/read`. Never `thread/resume`.
  - `sessions(in:)`: `thread/list {cwd: folder.path, sortKey: "updated_at"}` paged → `SessionSummary(id, .codex, folder, title: name ?? preview, updatedAt)`. `history(of:in:)`: `thread/turns/list {threadId, itemsView: "full", sortDirection: "asc"}` paged → `CodexEventMapper.historyEntries` (Tokens and Cache hit stay unknown until live; Active from `durationMs`; Lines from the file changes). `deleteSession`: `thread/archive`. `historyDirectories(for:)`: `[codexHome/sessions, codexHome/archived_sessions]`. `transcript(.conversation(id))`: the child's `thread/turns/list`; other outputs throw. `catalog(in:)`: the same four calls as open, on the utility connection. Plan usage arrives only through a live session (the contract has no engine-level usage reading); until one runs, the OpenAI group reads "No usage reading yet".
  - `open(_:)`: locate `codex`, spawn its transport with the login environment minus the variables in the Global Constraints, `CodexLiveSession.open`.

- [ ] **Step 1: Write the failing tests:**
  - `CodexEngineTests` (utility over `ReplayTransport`): `sessionsListByFolderNewestFirst` (`codex-thread-list-by-cwd.jsonl`); `historyUsesFullTurns` (`codex-thread-read.jsonl`); `deleteArchives` (`codex-archive-delete.jsonl`: writes `thread/archive`, never `thread/delete`); `utilityNeverResumes`; `descriptorFlags`.
  - `LiveCodexTests` (skipped unless `SHUTTLE_LIVE_CODEX=1`; real `codex`, scratch folder, model `gpt-6-luna`, effort `low`, mode `read-only` chosen explicitly; each test archives the threads it made): `liveTurnStreamsAndFinishes`; `liveInterruptLeavesTaskThenStop` (a `sleep 20` command, interrupt, a running task appears, Stop ends it failed); `liveUndoRestoresPatch` (workspace mode: the model adds and edits a file; undo restores); `liveClientIDSurvivesHistory` (does `userMessage.clientId` come back from `thread/turns/list`? assert and record the answer in the notes: if not, history uses item ids and undo marks for Codex sessions do not survive relaunch — record it as a known limit); `liveListAndArchive`.
- [ ] **Step 2: Run them to verify they fail**, then implement (Step 3), then run all tests, the live tests once with `SHUTTLE_LIVE_CODEX=1`, and the build (Step 4). Report (Step 5) with the live results and every thread id created and archived.

### Task 8: Interface and registration

**Files:**
- Modify: `Shuttle/ShuttleApp.swift`, `Shuttle/Views/MainWindow.swift`, `Packages/Sources/ShuttleUI/Menus/ModelMenuItems.swift`, `Menus/ModelPicker.swift`, `Sidebar/SidebarView.swift`, `Activity/ActivityPanel.swift`, `Activity/TaskSections.swift`, `Activity/UsageSection.swift`, `Shuttle.xcodeproj` (link `CodexEngine`)
- Test: `Packages/Tests/ShuttleUITests/ModelMenuItemsTests.swift`, `ActivityPanelSmokeTests.swift`
- Notes: update "Composer menus", "Activity panel", "Main window"

**Interfaces:**
- Consumes: Task 1 flags and `deletedHistoryNote`; Task 2 `engineDescriptors`, `newSessionEngine`, `changeEngine`, `refreshCatalogs`; Task 7 `CodexEngine`.
- Produces:
  - Registration: `Workspace(engines: [ClaudeEngine(), CodexEngine()], …)` is the only line naming the engines; `AppDelegate` keeps no single `engine`; launch calls `workspace.refreshCatalogs()` after `startWatchingHistory()`.
  - `MainWindow`/`SessionDetail` take `workspace.engineDescriptors`; permission modes = `catalog.modes(fallback: descriptor.permissionModes)` for the session's engine, plus `CodexModes`-style custom entries come through the catalog (the view only shows what it gets); the sidebar's new session uses `workspace.newSessionEngine` and no mode.
  - Model picker: groups for every engine in registration order, each from `workspace.catalog(for:folder:)` (the session's own engine from `model.catalog`); `lockedTo` the session's engine once it has a user message; picking a model of another engine calls `workspace.changeEngine(of:to:model:)` and moves the draft (`drafts.move(from:to:)`), else `controller.setModel`. `ModelMenuItems` drops the `isRecommended` fallback: with nothing reported the chip shows no model name (a neutral "Model" placeholder) and no row is checked.
  - Effort submenu marks the model's `defaultEffort` when the engine reports one.
  - Activity panel: with `reportsBackgroundTasks == false` the tasks section shows "This agent doesn't report background tasks." instead of "No background tasks"; with `reportsPlanUsage == false` that engine's usage group is left out; `AgentUsage` list built from `engineDescriptors`.
  - Sidebar delete confirmation uses the session engine's `deletedHistoryNote`.
  - Layer check: `grep -rniE "claude|codex|anthropic|openai" Packages/Sources/ShuttleCore Packages/Sources/ShuttleUI Shuttle --include=*.swift` finds only `Shuttle/ShuttleApp.swift`'s imports and registration line and comments that cite the Clarc origin.

- [ ] **Step 1: Write the failing tests:** `ModelMenuItemsTests`: `twoGroupsWhenEmpty`, `lockedAfterFirstMessage`, `noRecommendedFallback`, `otherEngineRowCarriesItsEngine`; `ActivityPanelSmokeTests`: `noBackgroundTasksLineWhenEngineDoesNotReport`, `usageGroupHiddenWhenEngineDoesNotReport`.
- [ ] **Step 2: Run them to verify they fail.**
- [ ] **Step 3: Implement**, including the Xcode project link.
- [ ] **Step 4: Run all tests, the build and the layer grep.** All pass; 0 warnings; grep as above.
- [ ] **Step 5: Report.**

### Task 9: Window run and finish

Done by the controller (Ruling R6 for safety): the real app, `scripts/build.sh` build, process start time checked against the build, screenshots in `.superpowers/verification/` (not git), scratch projects under `.superpowers/spikes/runs/p6-window*`, Claude on Haiku and Codex on `gpt-6-luna` low, every Codex scratch session set to "Read only" or "Workspace" before its first message.

- [ ] **Step 1: Claude defaults.** A new Claude session shows the mode, model and effort the CLI reports (not "Auto"/Opus by assumption); a project `.claude/settings.json` in a scratch folder changes them.
- [ ] **Step 2: One agent per session.** ⌘N starts as the last-used agent; the picker shows Claude and OpenAI groups; picking an OpenAI model switches the empty session (draft kept); after the first message only OpenAI models show.
- [ ] **Step 3: Codex turn.** A reply streams; a command row and a file edit with its changed-files card; Undo restores the file; mid-turn send steers; Stop ends the reply and a still-running `sleep` shows as a background task whose Stop ends it; plan usage shows under "OpenAI" with both windows; a mode change from the menu takes effect on the next turn (an edit outside the workspace asks in Workspace mode); an approval card's four answers behave.
- [ ] **Step 4: History and sidebar.** The session lists in the sidebar once (title kept), merged with Claude's, newest first; relaunch reopens it from history; delete archives it ("archived in Codex" wording) and it leaves the sidebar.
- [ ] **Step 5: Hygiene.** Quit Shuttle; no `codex app-server` or `claude -p` started by this run is left (by PID); scratch Codex threads archived.

## Plans after this one

Unchanged from the earlier roadmaps, plus:
- **Plan 7:** the context meter reads `SessionModel.contextUsage` (Codex fills it from this plan; Claude from `get_context_usage`); the slash menu groups commands, plugins and skills by `SlashCommand.group` (filled by both engines from this plan); Settings' per-agent defaults sit on top of the agent's own config (this plan's rule: an unset Shuttle default sends nothing); the Claude `/reload-skills`/`/reload-plugins` refresh if Task 3's capture found no way to re-read commands mid-session; side chat can use Codex's ephemeral `thread/fork` (spike C17).
- **Later, not planned:** Codex reasoning summaries (none arrive today, spike C4); the blocking `item/tool/requestUserInput` card and the "clear context and implement" handoff (never observed); auto-review denials (never observed); per-turn token numbers for Codex sessions opened from history (the API has none).

