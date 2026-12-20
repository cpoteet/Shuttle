# Shuttle Plan 3: Thread and Sidebar Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A window with a project and session sidebar (search, history from the CLI's own files, rename, delete, a dot on running sessions) and a reading thread that streams markdown text and thinking, shows tool rows, folds each turn's work by the "Show tool activity" setting, and puts a changed-files card with diffs and Undo under each reply that edited files.

**Architecture:** `ShuttleCore` gains agent-neutral tool, file-change, thinking, turn, history and undo types, a 50 ms stream coalescer in `SessionController`, and a `Workspace` that owns projects, session metadata and live controllers. `ClaudeEngine` maps everything Claude-specific onto those types: tool names to kinds, `structuredPatch` to hunks, `stream_event` deltas to rows, the CLI's session files to history, `rewind_files` to undo. A new package target `ShuttleUI` holds the views ported from Clarc and the pure layout logic (density rows, work summary), tested with `swift test`. The app shows `ShuttleUI`'s sidebar and thread; Plan 2's dev controls, approval card and activity view stay until Plans 4 and 5 replace them.

**Tech Stack:** Swift 6.4 toolchain, SwiftUI, macOS 15+, local Swift package (tools 6.2), swift-testing, CryptoKit. Apple frameworks only.

**Spec:** `docs/superpowers/specs/2026-12-19-shuttle-design.md`. Earlier plans: `docs/superpowers/plans/2026-12-19-shuttle-01-foundation.md`, `…-02-controls.md`. Spike: `docs/spikes/2026-12-claude-control-channel.md`, **Q11 is this plan's capture section** (fixtures in `Packages/Tests/ClaudeEngineTests/Fixtures/`). Why the code is the way it is: `docs/notes/implementation-notes.md`. Clarc source: `~/Documents/Claude/Clarc`.

## Global Constraints

- Folder `~/Documents/Claude/Shuttle`, git branch `main`. macOS 15.0 minimum; Swift 6 language mode; App Sandbox off; Hardened Runtime on. No third-party dependencies.
- **Layer rule:** `ShuttleCore`, `ShuttleUI` and the app never mention a specific CLI, its tool names or its wire format. Tool names map to `ToolKind` inside `ClaudeEngine`; views may display `ToolCall.name` but never branch on it.
- **Comment rule (Chris):** no comment by default; add one only when naming and structure can't make the code clear. One line at most. Anything longer goes in `docs/notes/implementation-notes.md` under a heading, and the code may point at it in one line (`// See docs/notes/implementation-notes.md#stream-coalescing`). Never restate what the code does. Never narrate the change or the conversation ("new", "fixed", "as requested", "ported"). `// MARK: -` labels are fine. The Clarc origin header is exempt.
- **Clarc files:** Clarc's files carry no license header. A file copied or adapted from Clarc starts with one line in the form `JSONValue.swift` already uses: `// Copied from Clarc (https://github.com/ttnear/Clarc), <Clarc path>, Apache License 2.0. Changed: <what, in a few words>.` Drop Clarc's terminal, shortcut, theme-picker, theme-store, focus-mode, Codex, image-generation, GitHub, localization (`bundle: .module`) and font-size branches.
- **No commits:** never commit, never change git state (no `git add`, `commit`, `stash`, `checkout`, `reset`). Chris commits at the end after a Codex review. Each task ends with "Report", not "Commit".
- **Real CLI data is off limits to tests:** no test, implementer or reviewer reads, writes or deletes anything under the real `~/.claude/projects` or `~/.claude/file-history`. Every history and delete path takes an injectable root (`ClaudeEngine(projectsRoot:)`, `Workspace(storage:)`), and tests use temp folders with fixture copies. Deletion always moves to the Trash (`FileManager.trashItem`), never `removeItem`, in shipped code. One exception: Task 11's live tests may read, never change, the history file of the scratch session they just created.
- Real-CLI runs (live tests, captures) unset every `CLAUDE*`, `ANTHROPIC*` and `MCP_*` variable, pass `--settings '{"disableAllHooks":true}'` only where a capture needs hooks off, and run in a scratch folder under `.superpowers/spikes/runs/`.
- Display settings never change what the agent sees: "Show tool activity" changes rows only. The launch flags `--include-partial-messages --thinking-display summarized` are unconditional.
- Never pass the CLI's `permission_suggestions` back unchanged (Plan 2).
- Parked as plausible but unverified, not findings unless reproduced: SIGKILL escalation hitting only the CLI; pipe readers held by a grandchild; a turn left open after a failed stdin write; a partly unreadable background-task list; a control that times out but is written later; a control overtaking a queued message; the interrupt flag not cleared on a rejected interrupt.

## Review Focus

1. **A streamed block and its final line make one row**, also when the stream is cut by an interrupt (an `"aborted":true` partial line) or a subagent's `stream_event`s interleave: no doubled text, no missing tail. Tests in Task 3 (`streamedAndFinalShareOneRow`, `partialFixtureEqualsItsFinalLines`, `subagentStreamEventsAreSkipped`).
2. **Undo when something changed since the reply:** a later reply touched files, Chris edited a file, the reply was started by the CLI, or a turn is running. Undo asks and names the files, or is not offered, or is disabled, never silently overwriting. Tests in Task 6 (`changedSinceListsLaterAndEditedFiles`, `unknownStateAlwaysAsks`, `agentTurnOffersNoUndo`, `undoDisabledWhileTurnRuns`).
3. **History files with odd lines:** a last line still being written, unknown line types, meta and command lines, compaction, a 20 MB file. The reader shows the rest and never crashes. Tests in Task 4 (`truncatedLastLineIsSkipped`, `historyFixtureMapsToThread`, `largeHistoryLoadsInBoundedTime`).
4. **Deleting a session:** only that session's `.jsonl` and its `<id>/` folder go to the Trash, nothing else in the project directory; a session with a live or opening process is refused. Tests in Task 4 (`deleteTrashesOnlyThatSession`) and Task 5 (`deleteRefusesLiveSession`).
5. **Folder → history directory mapping:** spaces and dots in the path, a hash-suffixed directory, a folder with no history. The right sessions show, others never do. Tests in Task 4 (`directoryConfirmedByCwd`, `suffixedDirectoryFound`, `noHistoryListsNothing`).

## Execution notes for the controller

- Ledger: `.superpowers/sdd/2026-12-19-shuttle-03-thread/progress.md` (git-ignored). Copy `.superpowers/sdd/2026-12-19-shuttle-02-controls/pkg.sh` there with `ws` pointed at the new folder; `pkg.sh snap` gives a tree id, `pkg.sh diff LABEL BASETREE` writes the review diff. The real index is never touched.
- Every implementer and reviewer runs on Opus; the final whole-plan review runs on Fable.
- Task reviews by risk (Chris's standing rule; record each choice in the ledger): review Task 1 (interfaces everything builds on), Tasks 2+3 together (wire formats, streaming ids, concurrency), Task 4 (history, delete), Task 5 (workspace, delete, live controllers), Task 6 (undo safety). Skip Task 7 (copied rendering code; its tests and the final review cover it); review Tasks 8+9 together (layout logic the views depend on); skip Task 10 (UI wiring, verified by Task 11's window run) and Task 11 (itself verification).
- Tests: `cd Packages && swift test`. App: `scripts/build.sh`. Captures and their scripts: `.superpowers/spikes/p3_*.py`, scrub `p3_scrub.sh`.

---

## File structure

```
docs/notes/implementation-notes.md                    every task adds its headings
Packages/Package.swift                                Task 7: target ShuttleUI, test target ShuttleUITests
Packages/Sources/ShuttleCore/
  Engine/AgentEngine.swift                            Task 1: SessionRequest.newSessionID, capability canUndoFiles,
                                                      history + undo protocol members
  Engine/ThreadTypes.swift                            Task 1: ToolKind, ToolCall, ToolResult, FileChange, DiffHunk, DiffLine
  Engine/History.swift                                Task 1: SessionSummary, HistoryEntry; Task 6: FileUndo
  Engine/EngineEvent.swift                            Task 1: toolCall/toolResult payloads, thinking, compacted notice
  Session/SessionModel.swift                          Task 1: ThreadItem cases, turns, loadHistory; Task 6: undone turns
  Session/TurnRecord.swift                            Task 1: TurnRecord, ChangedFiles
  Session/StreamCoalescer.swift                       Task 2
  Session/SessionController.swift                     Task 2: coalescing, send-starts-idle, loadHistory; Task 6: undo
  Session/UndoCheck.swift                             Task 6: changed-since rules, file hashing
  Workspace/Workspace.swift, WorkspaceStore.swift     Task 5
Packages/Sources/ClaudeEngine/
  ClaudeEngine.swift                                  Task 4: projectsRoot, history members; Task 6: canUndoFiles
  ClaudeArguments.swift                               Task 3: --include-partial-messages --thinking-display summarized
  ClaudeLiveSession.swift                             Task 6: undoFiles
  Wire/ClaudeTools.swift                              Task 2: tool name → ToolCall, toolUseResult → FileChange
  Wire/ClaudeWireEvent.swift, ClaudeEventMapper.swift Tasks 2, 3
  Wire/ClaudeStreamEvents.swift                       Task 3: stream_event decoding and row bookkeeping
  History/ClaudeProjectDirectory.swift                Task 4: folder → directories, confirmed by cwd
  History/ClaudeHistoryReader.swift                   Task 4: list, load, title, delete
Packages/Sources/ShuttleUI/                           Tasks 7–9 (MainActor default isolation)
  Theme/ShuttleTheme.swift                            Task 7: the few colors and shapes ported views need
  Markdown/MarkdownView.swift, SyntaxHighlighter.swift, CodeBlockView.swift   Task 7 (from Clarc)
  Thread/ThreadDensity.swift, ThreadRows.swift, WorkSummary.swift, DurationText.swift   Task 8
  Thread/ThreadView.swift, ToolRowView.swift, ThinkingRowView.swift, WorkSummaryView.swift,
         ChangedFilesCard.swift, FileDiffView.swift, NoticeRowView.swift                 Task 9
  Sidebar/SidebarView.swift, SessionRow.swift, RelativeTime.swift                          Task 10
Packages/Tests/ShuttleCoreTests/                      Tasks 1, 2, 5, 6
Packages/Tests/ClaudeEngineTests/                     Tasks 2, 3, 4, 6, 11 (+ Fixtures/fake-claude-control.sh: rewind_files)
Packages/Tests/ShuttleUITests/                        Tasks 7, 8, 10
Shuttle/ShuttleApp.swift, Shuttle/Views/MainWindow.swift   Task 10 (RootView/DevThreadView retire)
Shuttle.xcodeproj/project.pbxproj                     Task 7: link ShuttleUI
```

---

### Task 1: The agent-neutral thread contract and model

**Files:**
- Create: `Packages/Sources/ShuttleCore/Engine/ThreadTypes.swift`, `Engine/History.swift`, `Session/TurnRecord.swift`
- Modify: `Engine/AgentEngine.swift`, `Engine/EngineEvent.swift`, `Session/SessionModel.swift`; compile fixes only in `ClaudeEngine` (mapper builds the new payloads with today's data: kind `.other` except Bash `.command`, Read `.read`, Edit/Write `.edit`, Agent/Task `.subagent`; no file change, no result text; history members stubbed to `[]`/throw), the dev views and existing tests
- Test: `Packages/Tests/ShuttleCoreTests/SessionModelTests.swift`, new `TurnRecordTests.swift`

**Interfaces:**
- Produces (all `public`, `Sendable`, `Equatable`):
  ```swift
  // ThreadTypes.swift
  enum ToolKind { case read, edit, command, search, fetch, subagent, question, plan, other }
  struct ToolCall { let id: String; let name: String; let kind: ToolKind
                    let summary: String        // one line: command, path, pattern or description
                    let filePath: String?      // absolute, for read and edit
                    let input: String? }       // the expanded row's body: full command, prompt, pretty input; nil when summary says it all
  struct DiffLine { enum Kind { case context, added, removed }; let kind: Kind; let text: String }
  struct DiffHunk { let oldStart, oldLines, newStart, newLines: Int; let lines: [DiffLine] }
  struct FileChange { let path: String; let isNewFile: Bool; let hunks: [DiffHunk]
                      var added: Int { get }; var removed: Int { get } }   // counts of .added / .removed lines
  struct ToolResult { let toolCallID: String; let isError: Bool; let text: String?   // capped at 100_000 characters
                      let deniedByUser: Bool; let fileChange: FileChange? }
  // History.swift
  struct SessionSummary: Identifiable { let id: String; let engine: EngineID; let folder: URL
                                        let title: String; let updatedAt: Date }
  enum HistoryEntry { case userMessage(id: UUID, text: String), event(EngineEvent) }
  // AgentEngine.swift
  // SessionRequest adds `var newSessionID: String?` (init parameter, default nil); an engine uses it for a new session
  // EngineCapabilities adds `let canUndoFiles: Bool` (init parameter, no default)
  // AgentEngine adds (Task 4 implements for Claude):
  func sessions(in folder: URL) async -> [SessionSummary]          // newest first
  func history(of sessionID: String, in folder: URL) async throws -> [HistoryEntry]
  func deleteSession(_ sessionID: String, in folder: URL) async throws   // to the Trash
  // EngineEvent: .toolCall(ToolCall) and .toolResult(ToolResult) replace the old payloads; adds
  case thinking(id: String, text: String, durationMs: Int?)
  case compacted                                                   // context was summarized
  // NoticeKind adds .compacted
  // ThreadItem becomes
  case user(id: UUID, text: String)
  case assistant(id: String, text: String)
  case thinking(id: String, text: String, durationMs: Int?)        // item id "thinking-" + id
  case tool(call: ToolCall, result: ToolResult?)                   // item id "tool-" + call.id
  case notice(id: String, kind: NoticeKind, text: String)
  // TurnRecord.swift
  struct TurnRecord: Identifiable { let id: String          // "turn-<n>", n from 1 per model
      var origin: TurnOrigin; var userMessageID: UUID?; var startedAt: Date
      var durationMs: Int?; var outcome: TurnOutcome?       // nil while running
      var itemIDs: [String]; var isUndone: Bool }
  enum ChangedFiles { static func collect(_ items: [ThreadItem]) -> [FileChange] }   // one per path, first-seen order
  // SessionModel adds
  public internal(set) var turns: [TurnRecord]
  func turn(id: String) -> TurnRecord?; func turn(containingItem itemID: String) -> TurnRecord?
  func items(of turn: TurnRecord) -> [ThreadItem]
  public func loadHistory(_ entries: [HistoryEntry])        // internal(set) state only; called before any live event
  ```

Reducer rules (each pinned by a Step 1 test):
- `.turnStarted(origin)` appends a `TurnRecord(startedAt: now())`; every item appended while it is open joins its `itemIDs` (user items never do). `.turnFinished` sets `durationMs` and `outcome` on the open turn.
- `.userMessage(id, .started)` sets the open turn's `userMessageID` when it is nil; a message joining a turn that has one changes nothing.
- `.thinking` inserts or replaces by id like `.assistantText`.
- `.toolResult` sets the matching tool item's `result`; a result for an unseen call is dropped (as today).
- `.compacted` appends `.notice(kind: .compacted, text: "Earlier messages were summarized.")`.
- `ChangedFiles.collect` merges changes per `path`: hunks concatenated in order, `isNewFile` from the first change.
- `loadHistory` records each `.userMessage` without touching `lastError` and applies each `.event`; afterwards `isTurnRunning == false`, `isLive == false`, `hasEnded == false`, no task left `.running` (set `.ended`), `stats` reset to zero (Plan 5 rebuilds history stats), `sessionID` unchanged (the caller seeds it).

- [ ] **Step 1: Write the failing tests:**
  - `turnCollectsItsItems`: turnStarted(.user), userMessage(u, .started), thinking("m#0"), assistantText("m#1"), toolCall(t1), toolResult(t1), turnFinished(2000 ms) → one turn, `userMessageID == u`, `itemIDs == ["thinking-m#0", "assistant-m#1", "tool-t1"]`, `durationMs == 2000`, `outcome == .completed`.
  - `joiningMessageKeepsFirstID`: a second `.userMessage(v, .started)` inside the same turn → `userMessageID == u`.
  - `agentTurnHasNoMessage`: turnStarted(.agent) … → `userMessageID == nil`.
  - `thinkingReplacesInPlace`: two `.thinking` with one id → one item, latest text and duration.
  - `toolResultCarriesFileChange`: result with a `FileChange` (2 added, 1 removed) → the tool item's result equals it; `added == 2`, `removed == 1`.
  - `changedFilesMergePerPath` (`TurnRecordTests`): two edits of `/p/a.swift` (+3 −1, +1 −0) and one of `/p/b.swift` → `[a: +4 −1 with both hunks, b]`.
  - `compactedBecomesNotice`.
  - `loadHistoryLeavesNothingRunning`: entries user, turnStarted, toolCall, taskStarted(t) with no finish and no turnFinished → `isTurnRunning == false`, task `.ended`, `hasEnded == false`, `isLive == false`, stats zero.
  - Existing tests move to the new payloads unchanged in meaning.
- [ ] **Step 2: Run** `cd Packages && swift test --filter "SessionModelTests|TurnRecordTests"`. Expected: compile failure.
- [ ] **Step 3: Implement** the types and rules. Keep `ClaudeEngine` building with the minimal mapping named under Files.
- [ ] **Step 4: Run** `swift test` and `scripts/build.sh`. Expected: all pass, 0 warnings, build succeeds.
- [ ] **Step 5: Report.**

---

### Task 2: Tool calls, results, file changes and stream coalescing

**Files:**
- Create: `Packages/Sources/ClaudeEngine/Wire/ClaudeTools.swift`, `Packages/Sources/ShuttleCore/Session/StreamCoalescer.swift`
- Modify: `Wire/ClaudeWireEvent.swift` (user lines: `tool_result.content` as string or text blocks, line-level `tool_use_result`, `tool_result_meta`), `Wire/ClaudeEventMapper.swift`, `Session/SessionController.swift`
- Test: `Packages/Tests/ClaudeEngineTests/ClaudeToolsTests.swift`, `Packages/Tests/ShuttleCoreTests/StreamCoalescerTests.swift`, `SessionControllerTests.swift`

**Interfaces:**
- Consumes: Task 1 types.
- Produces:
  ```swift
  enum ClaudeTools {   // internal
      static func call(id: String, name: String, input: JSONValue?) -> ToolCall
      static func fileChange(toolName: String, input: JSONValue?, result: JSONValue?) -> FileChange?
  }
  struct StreamCoalescer {   // ShuttleCore, internal
      mutating func add(_ event: EngineEvent) -> [EngineEvent]   // events to apply now, in order
      mutating func flush() -> [EngineEvent]
      var hasPending: Bool { get }
  }
  // SessionController.init gains `flushInterval: Duration = .milliseconds(50)`
  ```

Tool mapping (`ClaudeTools.call`): `Read` → `.read`, `filePath` = `file_path`; `Edit`, `MultiEdit`, `Write`, `NotebookEdit` → `.edit`, `filePath` = `file_path` (`notebook_path` for NotebookEdit); `Bash` → `.command`, `input` = `command`; `Grep`, `Glob` → `.search`, summary `pattern`; `WebFetch`, `WebSearch` → `.fetch`, summary `url` or `query`; `Agent`, `Task` → `.subagent`, summary `description`, `input` = `prompt`; `AskUserQuestion` → `.question`; `ExitPlanMode`, `EnterPlanMode` → `.plan`; anything else (MCP, `ToolSearch`, `TaskCreate`…) → `.other`, summary = name, `input` = the input as pretty-printed JSON (sorted keys) when it has any key. Summary for Read/Edit is the path; Bash's summary is the command's first line.

File changes (`ClaudeTools.fileChange`), from the result line's `tool_use_result` (spike Q11): Edit, MultiEdit and Write `type:"update"` → hunks from `structuredPatch` (`"-"` removed, `"+"` added, `" "` context; lines starting `\` are dropped), `isNewFile` false; Write `type:"create"` → one hunk of `content`'s lines, all added, `isNewFile` true (empty content: no hunk). Path = `filePath`, else `input.file_path`. A result with `is_error` true, or any other tool, gives nil.

Results: `text` = the tool_result content (a string, or text blocks joined by newlines); `deniedByUser` = the line's `tool_result_meta` entry for that id has `permission_decision.decision == "reject"` and `source == "user_reject"`. `tool_use_result` and `tool_result_meta` apply to the line's single tool_result; a line with several results gives them text only.

Coalescing (see `docs/notes/implementation-notes.md#stream-coalescing`, which this task writes): `.assistantText` and `.thinking` are held; a held event with the same item id is replaced in place, keeping its original position; any other event returns all held events in order followed by itself. The controller's event loop applies what `add` returns, and when something stays held it schedules one `flush()` after `flushInterval`; stream end flushes first.

- [ ] **Step 1: Write the failing tests:**
  - `ClaudeToolsTests`:
    - `editResultFromFixture`: the Edit tool_result in `claude-rewind-files-bash-edit.ndjson` → `FileChange(path: …/notes.txt, isNewFile: false)` with `added == 1`, `removed == 1`, no line starting `\`.
    - `writeCreateFromFixture`: the first Write → `isNewFile`, `added == 1`, `removed == 0`.
    - `writeUpdateCountsPatch`: a Write result `{"type":"update","structuredPatch":[{"oldStart":1,"oldLines":2,"newStart":1,"newLines":2,"lines":[" a","-b","+c"]}],…}` → +1 −1, one context line.
    - `bashHasNoFileChange`, `failedEditHasNoFileChange`.
    - `kindsAndSummaries`: one assertion per mapping row above, including an MCP name → `.other` with pretty JSON input.
    - `denialIsMarked`: the denied result in `claude-permission-prompts-stdio.ndjson` → `deniedByUser == true`, `isError == true`, `text == "No to this one."`.
    - `resultTextFromBlocks`: a tool_result whose `content` is `[{"type":"text","text":"a"},{"type":"text","text":"b"}]` → `"a\nb"`.
  - `StreamCoalescerTests`: `holdsAndReplacesText` (three texts for one id → nothing returned, then `flush()` gives the last only); `otherEventFlushesInOrder` (text A, thinking B, text A again, toolCall → `[A(latest), B, toolCall]`); `endedFlushesFirst`.
  - `SessionControllerTests.coalescedTextReachesModel`: a fake emits 50 `.assistantText` for one id then `.turnFinished` → the model ends with the 50th text and one assistant item; with `flushInterval: .seconds(60)` and only texts emitted, the model has no assistant item until the fake emits `.ended`.
- [ ] **Step 2: Run** `swift test --filter "ClaudeToolsTests|StreamCoalescerTests|SessionControllerTests"`. Expected: fail.
- [ ] **Step 3: Implement.** The mapper calls `ClaudeTools` for every `tool_use` and builds `ToolResult` from user lines. Add the heading "Stream coalescing" to the notes.
- [ ] **Step 4: Run** `swift test`. Expected: all pass, 0 warnings.
- [ ] **Step 5: Report.**

---

### Task 3: Streaming partial messages and thinking

**Files:**
- Create: `Packages/Sources/ClaudeEngine/Wire/ClaudeStreamEvents.swift`
- Modify: `ClaudeArguments.swift`, `Wire/ClaudeWireEvent.swift`, `Wire/ClaudeEventMapper.swift`, `docs/notes/implementation-notes.md` ("Message ids for split assistant lines" gains the streamed case; "Subagent lines are skipped" covers `stream_event`)
- Test: `Packages/Tests/ClaudeEngineTests/ClaudeStreamingTests.swift`, `ClaudeArgumentsTests.swift`, `LiveClaudeTests.swift`

**Interfaces:**
- Consumes: Task 1 `.thinking`, Task 2 mapper.
- Produces: `ClaudeArguments.build` appends `--include-partial-messages`, `--thinking-display`, `summarized` after `--verbose` (before session flags). No new public API.

Rules (shapes in spike Q11):
- `stream_event` lines with a non-null `parent_tool_use_id` produce nothing, like subagent `assistant`/`user` lines.
- `message_start` (main thread) while no turn is open → `.turnStarted(.agent)`, as an assistant line would. It records the message id as the open streamed message.
- `content_block_start` for `text` or `thinking` allocates the block's row index from the same per-message counter assistant lines use (Ruling A) and remembers `API index → row index` for that message; `tool_use` and other block types allocate a row index too (so counts stay aligned) but stream nothing.
- `text_delta` appends to that block's buffer and emits `.assistantText(messageID: "<id>#<row>", text: <buffer>)`; `thinking_delta` likewise emits `.thinking(id: "<id>#<row>", text: <buffer>, durationMs: nil)`. Empty deltas emit nothing.
- A full `assistant` line whose `message.id` has streamed blocks not yet matched takes, for each of its content blocks in order, the oldest unmatched streamed block of the same type instead of allocating a new index; its text replaces the buffer. Thinking takes `durationMs` from the line's `thinking_duration_ms`. A line with no streamed counterpart allocates as today.
- `result` clears all streaming state with the per-message counters.
- `system/thinking_tokens` and `message_delta`/`message_stop`/`signature_delta`/`input_json_delta` produce nothing.

- [ ] **Step 1: Write the failing tests** (`ClaudeStreamingTests`, feeding fixtures through mapper and `SessionModel`):
  - `streamedAndFinalShareOneRow`: `claude-partial-messages.ndjson` → assistant items equal one text row whose final text begins "The command printed `hi`" and contains "```swift"; one Bash tool item; thinking items exist with empty text (the `updates` display) and are dropped from rows by Task 8, not here.
  - `partialFixtureEqualsItsFinalLines`: for both partial fixtures, the model's `items` after replaying all lines equal the items after replaying the same file with every `stream_event` line removed.
  - `thinkingStreamsText`: `claude-partial-messages-thinking.ndjson` → at least one `.thinking` event with non-empty text before the first assistant line; the final thinking items have `durationMs` from `thinking_duration_ms` (1817 and 1097).
  - `deltasAccumulate`: the `.assistantText` events for one row id have strictly growing texts, each a prefix of the next.
  - `messageStartOpensAgentTurn`: a `message_start` with no turn open → `.turnStarted(.agent)` first.
  - `subagentStreamEventsAreSkipped`: a `content_block_delta` line with `"parent_tool_use_id":"toolu_x"` → `[]`.
  - `interruptedStreamKeepsPartialText`: take `claude-interrupt-during-text.ndjson`; insert before its aborted assistant line a `message_start`, `content_block_start` (text, index 0) and two `text_delta`s spelling a prefix of that line's text → one assistant row whose text equals the aborted line's text.
  - `ClaudeArgumentsTests`: every expected list gains `--include-partial-messages --thinking-display summarized` after `--verbose`.
- [ ] **Step 2: Run** `swift test --filter "ClaudeStreamingTests|ClaudeArgumentsTests"`. Expected: fail.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** `swift test`, then `SHUTTLE_LIVE_TESTS=1 swift test --filter LiveClaudeTests` (env cleaned per the notes). Expected: all pass; the live runs now carry the new flags.
- [ ] **Step 5: Report.**

---

### Task 4: Claude session history

**Files:**
- Create: `Packages/Sources/ClaudeEngine/History/ClaudeProjectDirectory.swift`, `History/ClaudeHistoryReader.swift`
- Modify: `ClaudeEngine.swift` (`init` gains `projectsRoot: URL = <home>/.claude/projects`; implements the three history members; `open` uses `request.newSessionID` when set), `docs/notes/implementation-notes.md` ("Reading the CLI's session history", "Deleting a session")
- Test: `Packages/Tests/ClaudeEngineTests/ClaudeHistoryTests.swift` (temp `projectsRoot` with copies of `claude-history-session.jsonl`)
- Reference: Clarc `Packages/Sources/ClarcCore/CLISession/CLISessionStore.swift`, `CLISessionRecord.swift`, `CLILineToBlocksMapper.swift` (logic only; keep the origin header on any file adapted from them)

**Interfaces:**
- Consumes: Task 1 `SessionSummary`, `HistoryEntry`; Task 2 `ClaudeTools`; Task 3 row ids.
- Produces: `ClaudeEngine.sessions(in:)`, `history(of:in:)`, `deleteSession(_:in:)`; internal `ClaudeProjectDirectory.directories(for folder: URL, root: URL) -> [URL]`; internal `ClaudeHistoryReader` that maps lines to `[HistoryEntry]` through a `ClaudeEventMapper`, so live and history share one decoder.

Rules (spike Q11):
- **Directories:** the candidate name replaces every character that is not a letter or digit with `-`. A directory counts for a folder when it is the candidate or the candidate plus `.<suffix>`, and the first line with a `cwd` in its newest `.jsonl` equals the folder path; if none qualifies, every directory under the root is checked by that same `cwd` test (cached per directory by modification date). Several directories may count; their sessions merge.
- **Listing:** top-level `*.jsonl` in those directories. Title: the last `custom-title` line's `customTitle`, else the last `ai-title`'s `aiTitle`, else the first shown user message (80 characters, one line), else "New session". `updatedAt`: the file's modification date. Read at most the first 400 lines plus the last 64 KB for titles, cached by modification date and size. Newest first.
- **Loading:** decode line by line, skipping lines that fail to parse (a last line still being written, unknown types). Lines with `isSidechain` or `isMeta` are skipped. User lines with string content: `isCompactSummary` skipped; text starting `<task-notification>` opens an agent turn (`turnStarted(.agent)`), not a user message; `<command-name>…</command-name>` (with optional `<command-args>`) becomes a user message showing `/name args`; any text starting `<local-command-`, `<system-reminder>` or `<artifact-` is skipped; anything else is `.userMessage(id: UUID(uuidString: line.uuid) ?? UUID(), text:)` preceded by `.event(.turnStarted(.user))` and followed by `.event(.userMessage(id, .started))`. `system/compact_boundary` → `.event(.compacted)`. `system/local_command` → its `<local-command-stdout>` text as an assistant row. Assistant and tool-result lines go through the shared mapper (the history key is `toolUseResult`, the stream's `tool_use_result`; thinking duration `thinkingDurationMs`). A turn ends at the next turn start or the end of the file with `.turnFinished` whose `durationMs` is the last line's `timestamp` minus the turn's first line's `timestamp`, zero tokens, outcome `.completed`.
- **Delete:** the `.jsonl` and, if present, the `<id>/` folder beside it are moved to the Trash with `FileManager.trashItem`. Nothing else is touched. A session id that is not a UUID string, or not found, throws.

- [ ] **Step 1: Write the failing tests:**
  - `historyFixtureMapsToThread`: load the fixture → user messages, in order: the Write request, the Edit request, `/context`, the background request, `/compact`, "Reply with exactly: after compact"; the background follow-up is an agent turn; the Edit and Write tool items carry `FileChange`s (+1 −1 and +2); one `.compacted` notice; no item for the compaction summary, caveats or `<local-command-stdout>`; thinking items have text and `durationMs`; every turn has a `durationMs` ≥ 0; the first user message's id equals the fixture's first `uuid`.
  - `liveAndHistoryGiveTheSameThread`: replay `claude-history-session-live.ndjson` through the live mapper and a model (`recordUserMessage` + `userMessageSent(id:)` for each `.sent` line at its position, Ruling R2 of Plan 2), and load the history fixture into another model → for turns not opened by a `/` command, the user texts, assistant texts, thinking texts, tool call ids and kinds, and tool results' `fileChange`s are equal.
  - `titleOrder`: fixture → "Renamed by host"; with the `custom-title` line removed → the first user message, cut to 80 characters.
  - `directoryConfirmedByCwd`: root with `-tmp-a-b-c` holding the fixture rewritten to `cwd` `/tmp/a b.c` → found for `/tmp/a b.c`; another directory with the same name pattern but a different `cwd` is not.
  - `suffixedDirectoryFound`: `-tmp-x.1a2b` with `cwd` `/tmp/x` → found.
  - `noHistoryListsNothing`: unknown folder → `[]`, no throw.
  - `truncatedLastLineIsSkipped`: fixture plus half a line → loads like the fixture.
  - `largeHistoryLoadsInBoundedTime`: the fixture's lines repeated to ~20 MB → `history(of:in:)` returns within 5 s (`.timeLimit(.minutes(1))`).
  - `deleteTrashesOnlyThatSession`: two sessions in one directory, one with an `<id>/subagents/` folder → after delete, that session's file and folder are gone from the directory and the other session, its folder and an unrelated `notes.txt` remain. (The test's trash call goes through an injectable `trash: (URL) throws -> Void` that moves into a temp folder; the default is `FileManager.trashItem`.)
- [ ] **Step 2: Run** `swift test --filter ClaudeHistoryTests`. Expected: fail.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** `swift test`. Expected: all pass, 0 warnings.
- [ ] **Step 5: Report.**

---

### Task 5: Workspace: projects, sessions, metadata, live controllers

**Files:**
- Create: `Packages/Sources/ShuttleCore/Workspace/Workspace.swift`, `Workspace/WorkspaceStore.swift`
- Modify: `Session/SessionController.swift` (expose `public let request: SessionRequest`; `send` while idle starts the session, replacing the "No live session to send to." rule; `public func loadHistory() async` reads `engine.history` for `request.resumeSessionID` and calls `model.loadHistory`, setting `model.sessionID`), `docs/notes/implementation-notes.md` ("Workspace", "Session controller lifecycle" updated)
- Test: `Packages/Tests/ShuttleCoreTests/WorkspaceTests.swift`, `SessionControllerTests.swift`

**Interfaces:**
- Consumes: Task 1 contract, Task 4 semantics (through `FakeEngine`).
- Produces (all `public`, `@MainActor`):
  ```swift
  struct Project: Identifiable, Codable, Equatable { let id: UUID; let folder: URL; var name: String }
  struct SessionRef: Hashable, Codable { let engine: EngineID; let sessionID: String; let projectID: UUID }   // EngineID gains Codable
  struct SidebarSession: Identifiable, Equatable { var id: String { ref.sessionID }; let ref: SessionRef; let title: String; let updatedAt: Date }
  @Observable final class Workspace {
      init(engines: [any AgentEngine], storage: URL, now: @escaping @Sendable () -> Date = Date.init)
      private(set) var projects: [Project]
      private(set) var sessions: [UUID: [SidebarSession]]      // by project id, newest first
      var selection: SessionRef?                               // persisted
      func addProject(_ folder: URL) -> Project                 // an existing folder returns its project
      func removeProject(_ id: UUID)                            // sidebar only; files untouched
      func refresh() async
      func newSession(in projectID: UUID, engine: EngineID) -> SessionRef   // creates and starts a controller
      func controller(for ref: SessionRef) async -> SessionController       // live one, or one loaded from history, not started
      func isRunning(_ ref: SessionRef) -> Bool                 // live controller with a running turn or task
      func rename(_ ref: SessionRef, to title: String)          // empty clears the override
      func delete(_ ref: SessionRef) async throws               // throws SessionIsRunning when its controller is opening or open
      func filtered(_ query: String) -> [UUID: [SidebarSession]]
      func terminateAllNow()
  }
  struct SessionIsRunning: Error, Equatable {}
  ```

Rules:
- `WorkspaceStore` keeps one JSON file, `storage/workspace.json`: projects, title overrides by session id, and the selection. Writes are atomic. An unreadable file starts empty and is left in place renamed `workspace.json.unreadable`.
- A session's title is the override, else the engine's title. A live controller whose session is not listed yet (a new session before its first message is saved) is listed with title "New session" and `updatedAt` = its creation time.
- `newSession` passes `SessionRequest(folder:newSessionID:)` with a fresh lowercase UUID string, adds the controller to the live set and starts it.
- `controller(for:)` returns the live controller when there is one; otherwise it makes a controller with `resumeSessionID`, calls `loadHistory()` and keeps it while selected. No process starts until a send or an undo (Task 6). Deselecting a controller that never started drops it.
- `filtered`: every whitespace-separated term must appear in the title (`localizedStandardContains`); projects with no match are left out; an empty query returns everything.
- `delete` closes and drops an idle (never started) controller, calls `engine.deleteSession`, removes the override, clears the selection if it was this session, and refreshes.
- `terminateAllNow` replaces `LiveControllers` in the app.

- [ ] **Step 1: Write the failing tests** (`FakeEngine` gains canned `sessions`, `history`, `deleteSession` recording calls; `storage` is a temp folder):
  - `projectsPersist`: add two folders, make a new `Workspace` on the same storage → same projects and ids; adding the same folder twice returns the first.
  - `overrideWinsAndClears`: engine title "Fix bug"; `rename(…, "Release notes")` → listed as "Release notes"; reloaded the same; `rename(…, "")` → "Fix bug".
  - `newSessionListedBeforeSaved`: `newSession` → listed as "New session"; the fake saw `newSessionID` equal to the ref's id.
  - `historyControllerDoesNotStart`: `controller(for:)` on a listed session → the model holds the fake's history items; the fake's `open` was never called; `send("hi")` then opens it with `resumeSessionID` and delivers "hi".
  - `runningDotFollowsWork`: a live controller whose model has a running turn → `isRunning == true`; after `.turnFinished` and no running task → false.
  - `deleteRefusesLiveSession`: live (opened) controller → `delete` throws `SessionIsRunning`, fake `deleteSession` not called.
  - `deleteRemovesEverything`: listed idle session with an override and selection → fake `deleteSession` called once with its id and folder; override gone; selection nil.
  - `searchNeedsEveryTerm`: titles "Fix sidebar bug", "Sidebar search" → query "side bug" matches only the first.
  - `unreadableStoreStartsEmpty`.
- [ ] **Step 2: Run** `swift test --filter "WorkspaceTests|SessionControllerTests"`. Expected: fail.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** `swift test`. Expected: all pass, 0 warnings.
- [ ] **Step 5: Report.**

---

### Task 6: Undo a reply's file changes

**Files:**
- Create: `Packages/Sources/ShuttleCore/Session/UndoCheck.swift`
- Modify: `Engine/AgentEngine.swift` (`LiveSession.undoFiles`), `Engine/History.swift` (`FileUndo`), `Session/SessionModel.swift` (`markUndone`), `Session/SessionController.swift`, `ClaudeEngine/ClaudeLiveSession.swift`, `ClaudeEngine/ClaudeEngine.swift` (`canUndoFiles: true`), `Wire/ClaudeControl.swift`, `Fixtures/fake-claude-control.sh` (answers `rewind_files`), `docs/notes/implementation-notes.md` ("Undo")
- Test: `Packages/Tests/ShuttleCoreTests/UndoTests.swift`, `Packages/Tests/ClaudeEngineTests/ClaudeUndoTests.swift`

**Interfaces:**
- Consumes: Task 1 turns and `ChangedFiles`, Task 5 controller start-on-demand.
- Produces:
  ```swift
  struct FileUndo: Sendable, Equatable { let canUndo: Bool; let files: [String]; let error: String? }   // public
  // LiveSession adds
  func undoFiles(before messageID: UUID, preview: Bool) async throws -> FileUndo
  // SessionModel
  func markUndone(from turnID: String)            // internal: that turn and every later turn with file changes
  // SessionController (public, @MainActor)
  enum UndoAvailability: Equatable { case available, running, startedByAgent, undone, unsupported }
  func undoAvailability(turnID: String) -> UndoAvailability?   // nil when the turn changed no files
  struct UndoPlan: Equatable { let turnID: String; let files: [String]; let changedSince: [String]; let mustAsk: Bool; let error: String? }
  func planUndo(turnID: String) async -> UndoPlan
  func undo(_ plan: UndoPlan) async -> Bool        // true when files were restored
  // UndoCheck (internal)
  static func changedSince(preview: [String], own: [String], recorded: [String: Data]?, current: [String: Data?]) -> (paths: [String], known: Bool)
  static func hashes(of paths: [String]) async -> [String: Data?]   // SHA-256 of each file, nil when missing
  ```

Rules (spike Q11; Chris's decision on scope is recorded in the ledger before this task starts):
- Availability: `.unsupported` when the engine lacks `canUndoFiles`; `.undone` when the turn is undone; `.startedByAgent` when its `userMessageID` is nil; `.running` while `isTurnRunning`; else `.available`.
- When a turn finishes, the controller hashes the turn's changed files (off the main actor) and keeps them by turn id for this run. Sessions opened from history have none.
- `planUndo` starts the session if it is idle (Task 5), then asks the engine for a preview. `changedSince` = preview files not among the turn's own files, plus own files whose current hash differs from the recorded one (a missing file counts as changed). With no recorded hashes the result is not known and `mustAsk` is true. Otherwise `mustAsk` is true exactly when `changedSince` is not empty. A preview with `canUndo` false carries its `error`.
- `undo` sends the real rewind; on success it calls `markUndone(from:)` and returns true; on failure it sets `lastError` to the engine's text and returns false.
- Claude: `rewind_files` with `user_message_id` = the lowercase uuid and `dry_run` when previewing. Preview reply `{canRewind, filesChanged, error}` → `FileUndo`; real reply success → `FileUndo(canUndo: true, files: [], error: nil)`; a control error throws `controlRejected` as for other controls.

- [ ] **Step 1: Write the failing tests:**
  - `UndoTests` (fake session returns canned `FileUndo`s; files in a temp folder):
    - `changedSinceListsLaterAndEditedFiles`: turn changed `a`; recorded hash of `a`; `a` edited on disk; preview lists `a`, `b` → `changedSince == [a, b]`, `mustAsk`.
    - `nothingChangedDoesNotAsk`: same file content, preview `[a]` → `changedSince == []`, `mustAsk == false`.
    - `unknownStateAlwaysAsks`: no recorded hashes → `mustAsk`.
    - `agentTurnOffersNoUndo`: a `.agent` turn with a file change → `.startedByAgent`.
    - `undoDisabledWhileTurnRuns`: → `.running`.
    - `undoMarksLaterTurnsUndone`: three turns with changes; undo the first → all three `isUndone`; a later turn without changes is not marked.
    - `failedUndoShowsError`: engine throws → `lastError` set, nothing marked.
    - `undoStartsAnIdleHistorySession`: controller from history, `planUndo` → the fake was opened with the resume id before `undoFiles`.
  - `ClaudeUndoTests` (`fake-claude-control.sh` answers `rewind_files` dry runs with `{"canRewind":true,"filesChanged":["/tmp/a.txt"],"insertions":1,"deletions":1}` and real runs with `{"canRewind":true,"skippedLinks":0}`):
    - `rewindRequestShape`: the stdin log's control request equals `{"subtype":"rewind_files","user_message_id":"<lowercase>","dry_run":true}`, and without `dry_run` for the real one.
    - `previewDecodes`, `noCheckpointDecodes` (reply `{"canRewind":false,"error":"No file checkpoint found for this message."}` → `canUndo == false`, that error).
    - `rewindRepliesFromFixture`: the four dry-run replies in `claude-rewind-files-bash-edit.ndjson` decode to the files spike Q11 lists.
- [ ] **Step 2: Run** `swift test --filter "UndoTests|ClaudeUndoTests"`. Expected: fail.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** `swift test`. Expected: all pass, 0 warnings.
- [ ] **Step 5: Report.**

---

### Task 7: ShuttleUI target, theme and markdown

**Files:**
- Modify: `Packages/Package.swift` (library `ShuttleUI`, target deps `["ShuttleCore"]`, `swiftSettings: [.defaultIsolation(MainActor.self)]`; test target `ShuttleUITests`), `Shuttle.xcodeproj/project.pbxproj` (app links `ShuttleUI`)
- Create: `Packages/Sources/ShuttleUI/Theme/ShuttleTheme.swift`; `Markdown/MarkdownView.swift`, `Markdown/SyntaxHighlighter.swift`, `Markdown/CodeBlockView.swift` adapted from Clarc `Packages/Sources/ClarcChatKit/MarkdownView.swift` and `Packages/Sources/ClarcCore/Utilities/SyntaxHighlighter.swift`
- Test: `Packages/Tests/ShuttleUITests/MarkdownTests.swift`, `SyntaxHighlighterTests.swift` (adapted from Clarc `MarkdownResponseTests`)

**Interfaces:**
- Produces:
  ```swift
  public enum ShuttleTheme { static let accent: Color; static let secondaryText: Color; static let hairline: Color
      static let codeBackground: Color; static let added: Color; static let removed: Color
      static let cardShape: RoundedRectangle }        // system colors; one blue accent; light and dark
  public struct MarkdownView: View { public init(_ text: String, isStreaming: Bool = false) }
  struct CodeBlockView: View      // language label, copy button, highlighted text
  enum SyntaxHighlighter { static func highlight(_ code: String, language: String?) -> AttributedString }
  ```
- Keep Clarc's block parser (fences, tables, headings, lists, quotes, rules), inline parsing, link detection, render cache and the streaming re-parse throttle (0.15 s). Replace `ClaudeTheme` tokens with `ShuttleTheme`, drop `.clarcThemeDidChange`, font-size scaling and localization.

- [ ] **Step 1: Copy and trim** the three files, each with the one-line origin header.
- [ ] **Step 2: Port the tests:** Clarc's markdown tests as they apply, plus `unclosedFenceWhileStreaming` (an open ```swift fence renders as a code block, not raw text) and `highlightsSwiftKeywords` (`let x = 1` → `let` carries the keyword color).
- [ ] **Step 3: Run** `swift test --filter ShuttleUITests` and `scripts/build.sh`. Expected: pass; the app builds linking `ShuttleUI`; 0 warnings.
- [ ] **Step 4: Report.**

---

### Task 8: Thread layout logic: density, rows, work summary

**Files:**
- Create: `Packages/Sources/ShuttleUI/Thread/ThreadDensity.swift`, `ThreadRows.swift`, `WorkSummary.swift`, `DurationText.swift` (logic adapted from Clarc `CompletedResponseView.responseRows`, `TurnWorkSummary`, `ThreadDensity`)
- Test: `Packages/Tests/ShuttleUITests/ThreadRowsTests.swift`, `WorkSummaryTests.swift`

**Interfaces:**
- Consumes: Task 1 `ThreadItem`, `TurnRecord`, `ChangedFiles`, `ToolKind`.
- Produces:
  ```swift
  public enum ThreadDensity: String, CaseIterable { case full, summary, answersOnly
      public static let storageKey = "showToolActivity"; public static let defaultValue = ThreadDensity.summary
      public var title: String }        // "Full", "Summary", "Answers only"
  public enum ThreadRow: Identifiable, Equatable {
      case user(id: UUID, text: String, isQueued: Bool)
      case item(ThreadItem)                              // shown as itself
      case work(turnID: String, summary: WorkSummary, items: [ThreadItem], isRunning: Bool)   // folded line, expands to items
      case changedFiles(turnID: String, files: [FileChange])
      case notice(id: String, kind: NoticeKind, text: String) }
  public enum ThreadRows { public static func build(model: SessionModel, density: ThreadDensity) -> [ThreadRow] }
  public struct WorkSummary: Equatable { let durationMs: Int?; let edited: [FileChange]; let reads, commands, searches, fetches, subagents, other: Int
      let failures: Int; public var headline: String }
  public enum DurationText { public static func format(milliseconds: Int) -> String }   // "38s", "4m 12s", "1h 2m"
  ```

Rules:
- A turn's rows: its items in order. **Full:** every item as itself, thinking included. **Summary:** when the turn has an assistant text, its work (everything before the last assistant text that is not a failed or denied tool, a question or a plan) folds into one `.work` row; failed and denied tools, the final text and notices show as themselves; a turn with no text folds all its work. While a turn runs, its work so far is one `.work` row with `isRunning`. **Answers only:** the final text, notices, and failed or denied tools; nothing else. In every density a turn with file changes ends with `.changedFiles`, and thinking with empty text never shows.
- Users show where they are, `isQueued` from `queuedMessageIDs`. Items in no turn show as themselves.
- `headline`: "Worked <duration>", "Edited N file(s) +a −r", "Read N file(s)", "N command(s)", "N search(es)", "N fetch(es)", "N subagent(s)", "N other tool(s)", joined with " · ", zeros left out; read counts distinct paths, edits distinct paths. Minus is U+2212.

- [ ] **Step 1: Write the failing tests** with models built from events:
  - `summaryFoldsWorkKeepsAnswer`: thinking, Read, Edit (+3 −1), Bash, text → `[.user, .work(reads 1, edited 1, commands 1), .item(text), .changedFiles]`.
  - `failedAndDeniedStayVisible`: a failed Bash and a denied Write stay `.item`s in Summary and Answers only.
  - `fullShowsEverything`, `answersOnlyHidesWork`.
  - `runningTurnShowsLiveWork`: open turn with a Bash and no text → one `.work` with `isRunning`.
  - `changedFilesInEveryDensity`.
  - `emptyThinkingNeverShows`.
  - `headlineReadsLikeTheSpec`: 252 000 ms, three edited files totalling +214 −38, six commands, two subagents → `"Worked 4m 12s · Edited 3 files +214 −38 · 6 commands · 2 subagents"`.
  - `durations`: 38 000 → "38s"; 252 000 → "4m 12s"; 3 720 000 → "1h 2m"; 400 → "<1s".
- [ ] **Step 2: Run** `swift test --filter "ThreadRowsTests|WorkSummaryTests"`. Expected: fail.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** `swift test`. Expected: all pass, 0 warnings.
- [ ] **Step 5: Report.**

---

### Task 9: Thread views

**Files:**
- Create in `Packages/Sources/ShuttleUI/Thread/`: `ThreadView.swift`, `ToolRowView.swift` (from Clarc `ToolResultView`), `ThinkingRowView.swift` (from `ThinkingBlockView`), `WorkSummaryView.swift` (from `WorkSummaryView`), `ChangedFilesCard.swift`, `FileDiffView.swift` (from `FileDiffView`, rendering `DiffHunk`s with old and new line numbers), `NoticeRowView.swift`
- Test: `Packages/Tests/ShuttleUITests/ThreadViewSmokeTests.swift` (each view builds its body for a model from fixtures without crashing)

**Interfaces:**
- Consumes: Tasks 6–8.
- Produces: `public struct ThreadView: View { public init(controller: SessionController, density: ThreadDensity) }`.

Look and behavior (spec "Interface"; mockup https://claude.ai/artifact/KrqmjNF3zfkhRbWo3c8GBV):
- Column max 680 pt, centered. "You" label over plain user text, no bubble; "Queued" beside the label while queued. Assistant text through `MarkdownView` (streaming while its turn runs). Thinking: "Thought for 2s" disclosure, collapsed. Tool rows: icon by `ToolKind`, name, summary; expand to `input` and result text (scroll capped at 200 pt), error mark when `isError`, "You denied this" when `deniedByUser`.
- `.work`: one line with the headline (or "Working · <current tool summary> · <elapsed>" while running), expands to its items.
- `.changedFiles`: one row per file (name, folder relative to the session's folder in secondary text, `+a −r`); clicking opens `FileDiffView` in a sheet. **Undo** per `undoAvailability`: `.available` → button; `.running` → disabled; `.startedByAgent` → no button, the line "Claude started this reply. Undo the reply before it to restore these files."; `.undone` → "Undone"; `.unsupported` → nothing. Pressing Undo calls `planUndo`; an error shows in the card; `mustAsk` shows a confirmation naming `changedSince` ("These files changed after this reply: … Undo restores them too.", or when not known: "Shuttle can't tell whether these files changed since. Restore them to how they were before this reply?") with Undo and Cancel; otherwise it undoes at once. When the turn ran a command, the card adds "Changes made by commands to other files aren't undone."
- Notices: interrupted "Stopped" in secondary; blocked calls in orange; compacted in secondary. "Working…" while a turn runs, `lastError` in red, "Session ended." when `hasEnded`.
- Scrolls to the bottom on new rows unless the reader scrolled up.

- [ ] **Step 1: Copy and adapt** the Clarc views named above, each with the origin header, against `ThreadRow`, `ToolCall`, `ToolResult` and `DiffHunk`.
- [ ] **Step 2: Write the smoke tests** (render each row kind via `ImageRenderer` or by evaluating `body`, for models built from `claude-history-session.jsonl` and `claude-partial-messages-thinking.ndjson`).
- [ ] **Step 3: Run** `swift test` and `scripts/build.sh`. Expected: pass, 0 warnings.
- [ ] **Step 4: Report.**

---

### Task 10: Sidebar and main window

**Files:**
- Create: `Packages/Sources/ShuttleUI/Sidebar/SidebarView.swift` (from Clarc `Clarc/Views/Sidebar/ProjectSidebarView.swift`), `Sidebar/SessionRow.swift`, `Sidebar/RelativeTime.swift`, `Shuttle/Views/MainWindow.swift`
- Modify: `Shuttle/ShuttleApp.swift` (single `Window("Shuttle", id: "main")`, `Workspace` owned by the app, `AppDelegate` calls `workspace.terminateAllNow()`, View menu "Show Tool Activity" picker bound to `@AppStorage(ThreadDensity.storageKey)`, ⌘N New Session, ⌘F focuses search), `Shuttle/Views/DevActivityView.swift` (takes a controller as today)
- Delete: `Shuttle/Views/RootView.swift`, `Shuttle/Views/DevThreadView.swift` (their dev-window notes in `implementation-notes.md` are rewritten for the main window)
- Test: `Packages/Tests/ShuttleUITests/RelativeTimeTests.swift`

**Interfaces:**
- Consumes: Task 5 `Workspace`, Task 9 `ThreadView`, Plan 2's `DevControlsBar`, `DevApprovalCard`, `DevActivityView`.
- Produces: `public struct SidebarView: View { public init(workspace: Workspace) }`; `enum RelativeTime { static func string(for date: Date, now: Date, calendar: Calendar) -> String }` ("now", "5m", "2h", weekday within 6 days, then month and day, then with year).

Behavior:
- Sidebar 256 pt: search field (⌘F), "New session" (⌘N, in the selected project; with no project, asks for a folder and adds it), projects as disclosure groups (expansion saved in `@AppStorage("sidebarExpandedProjects")`) listing sessions with relative times, a 6 pt accent dot instead of the time while `isRunning`; "Add project…" at the bottom (Settings is Plan 7). Context menus: Rename (sheet with a text field; empty restores the engine title), Delete… (confirmation "Delete “<title>”? Its history moves to the Trash.", destructive button "Delete"; a running session shows "Stop the session before deleting it." instead), Remove project from sidebar.
- Detail: `ThreadView` with, below it, Plan 2's `DevApprovalCard`, `DevControlsBar` and a plain message field (Plan 4 replaces them); right, `DevActivityView` (312 pt). Title: session title, with the project name as subtitle. No selection: "Choose a session or press ⌘N."
- Restoration: `ApplePersistenceIgnoreState` stays app-wide (macOS restores no windows); Shuttle restores its own state: the selected session (shown from history, no process), sidebar expansion, and the window frame (`setFrameAutosaveName("ShuttleMain")`). Update the "Window restoration is off" note to say so.
- Launch the main window if the app opens with none (Dock click).

- [ ] **Step 1: Write `RelativeTimeTests`** (fixed calendar and dates for each bucket). Run; expect fail; implement; pass.
- [ ] **Step 2: Build the views and the app wiring.**
- [ ] **Step 3: Run** `swift test` and `scripts/build.sh`. Expected: pass, 0 warnings.
- [ ] **Step 4: Report.**

---

### Task 11: End to end with the real CLI and the real window

**Files:**
- Modify: `Packages/Tests/ClaudeEngineTests/LiveClaudeTests.swift`

- [ ] **Step 1: Write live tests** (`SHUTTLE_LIVE_TESTS=1`, env cleaned, scratch folders under `.superpowers/spikes/runs/p3-live-*`, `--model haiku`, mode `auto`; the history tests read, never change, the real CLI's file for their own scratch session, through `sessions(in:)` and `history(of:in:)` for the scratch folder only; no live test deletes):
  - `streamsTextInPieces`: a 200-word reply → at least five `.assistantText` events for one row id before `.turnFinished`.
  - `undoRestoresAReplysFiles`: turn 1 writes `a.txt` = `v1`; turn 2 edits it to `v2`; `undoFiles(before: turn2, preview: true)` lists `a.txt`; the real undo → `a.txt` is `v1`.
  - `historyMatchesTheLiveThread`: after a two-turn session (a Write, a Bash, a text reply) closes, `sessions(in:)` lists it and `history(of:in:)` gives the same user texts, assistant texts and tool kinds as the live model.
  - `resumeContinuesHistory`: open with `resumeSessionID` of that session, send "Reply with exactly: resumed" → the reply arrives and the session id is unchanged.
- [ ] **Step 2: Run** `cd Packages && SHUTTLE_LIVE_TESTS=1 swift test --filter LiveClaudeTests`. Expected: all pass.
- [ ] **Step 3: Real window run (controller, with Chris's computer-use approval).** `scripts/build.sh && open build/Shuttle.app`. Add `.superpowers/spikes/runs/p3-window` as a project; ⌘N; ask for a markdown answer with a code block → it streams, renders markdown and highlighting; ask Claude to create and then edit a file with one command run → the work line folds, the changed-files card shows `+/−`, the diff opens; Undo the edit → the file is restored and the card reads "Undone"; switch "Show tool activity" through all three; rename the session, search for it, quit and relaunch → the selection and title come back with no CLI process started (`pgrep -fl 'claude -p'` empty) until a message is sent; delete a scratch session → it leaves the sidebar and its file is in the Trash. Screenshots into `.superpowers/verification/` (not git).
- [ ] **Step 4: Report** test output, screenshot paths, and the relaunch and delete checks.

---

## Plans after this one

Unchanged from the earlier roadmaps, plus:
- **Plan 4** (as carried by Plan 2): the designed message box, + menu, model picker, folder menu, permission/question/plan views like the desktop app, the rule "Allow for session" grants, controls before the first message, screenshots as thumbnails (capture image input first), slash commands under `-p`. Also from this plan: slash-command turns in the thread (`/context` output, `/compact`) display as the commands they are, and history and live agree on them.
- **Plan 5:** the Activity panel's checklist and tasks; running tasks as chips in the reply that started them (spec "Thread"); session stats rebuilt for sessions opened from history (Task 1 resets them); subagent transcripts linked from the panel (`<id>/subagents/`), since the thread doesn't nest subagent lines; idle shutdown of live processes.
- **Plan 7:** the Settings page gains "Show tool activity" (today in the View menu); the CLI version warning.
