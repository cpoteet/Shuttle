# Shuttle Plan 2: Controls and Permissions Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A live Claude session that Chris can steer: approve, deny or allow-for-session a tool, answer Claude's questions, approve or reject a plan, interrupt a turn, stop a background task, switch model, effort and permission mode in place, and send while Claude works, with failed and interrupted turns shown honestly and a visible "session ended" state.

**Architecture:** The spike (`docs/spikes/2026-12-claude-control-channel.md`) settled the mechanism: everything goes over the CLI's stdin/stdout control channel (`control_request` / `control_response`), with `--permission-prompt-tool stdio` at launch. `ShuttleCore` gets an agent-neutral contract for controls, approvals and message delivery; `ClaudeEngine` owns every wire shape (request ids, `updatedInput`, `updatedPermissions`, answers maps). The plain dev window from Plan 1 gets plain controls; Plan 4 replaces them with the designed + menu, model picker, permission modal and question view.

**Tech Stack:** Swift 6.4 toolchain, SwiftUI, macOS 15+, local Swift package (tools 6.2), swift-testing. Apple frameworks only.

**Spec:** `docs/superpowers/specs/2026-12-19-shuttle-design.md`. Plan 1: `docs/superpowers/plans/2026-12-19-shuttle-01-foundation.md`. Spike: `docs/spikes/2026-12-claude-control-channel.md` (fixtures in `Packages/Tests/ClaudeEngineTests/Fixtures/`).

## Global Constraints

- Folder `~/Documents/Claude/Shuttle`, git branch `main`.
- macOS 15.0 minimum; Swift 6 language mode; App Sandbox off; Hardened Runtime on. No third-party dependencies.
- Keep Clarc copyright headers on any file copied from Clarc (today: `Packages/Sources/ClaudeEngine/Wire/JSONValue.swift`).
- All committed text in English.
- **Layer rule:** `ShuttleCore` and the app's views never mention a specific CLI or its wire format. Wire shapes live in `ClaudeEngine`.
- **Comment rule (Chris, 2026-12-19, applies to all Swift in the repo):** no comment by default; add one only when naming and structure can't make the code clear. One line at most. Anything longer goes in `docs/notes/implementation-notes.md` under a heading, and the code may point at it in one line (`// See implementation-notes.md#stdin-ordering`). Never restate what the code does. Never narrate the change or the conversation ("new", "fixed", "as requested"). Section labels (`// MARK: -`) are fine. The Clarc license header is exempt.
- **No commits:** never commit, never change git state (no `git add`, `commit`, `stash`, `checkout`, `reset`). Chris commits at the end of the plan after a Codex review. Each task ends with "Report", not "Commit".
- Display settings never change what the agent sees.
- Never pass the CLI's `permission_suggestions` back unchanged: it once wrote `.claude/settings.local.json` at the git root and switched the session's mode.
- Real-CLI runs (captures, live tests) unset every `CLAUDE*`, `ANTHROPIC*` and `MCP_*` variable and run in a scratch folder under `.superpowers/spikes/`.
- Not findings, by Chris's ruling, unless a real reproduction turns up: a SIGKILL escalation that hits only the CLI and not its group; pipe readers held by a surviving grandchild; a turn left open after a failed stdin write to a live CLI; a partly unreadable background-task list.

## Review Focus

1. **The session ends or is closed while a control request waits for its reply:** the call throws promptly and never hangs. Test in Task 5 (`pendingControlFailsWhenSessionEnds`).
2. **The CLI withdraws a prompt, or the session ends, while its card shows:** the card goes away, and a late answer writes nothing to stdin. Tests in Task 6 (`withdrawnRequestWritesNoReply`) and Task 3 (`endClearsPendingApprovals`).
3. **"Allow for session" with the CLI's suggestions:** only `addRules` suggestions are sent, each with `destination:"session"`; when there is no `addRules` suggestion the option isn't offered. Tests in Task 6 (`allowForSessionSendsOnlySessionRules`, `noAllowForSessionWithoutRuleSuggestion`).
4. **A message sent mid-turn:** during a reply with no tools it gets its own turn credited to the user; during a tool it joins the running turn and both messages read as delivered after one `result`. Tests in Task 6 (`midTurnDuringTextOpensUserTurn`, `midTurnDuringToolStaysOneTurn`).
5. **Interrupt and stop look like what they are:** an interrupted turn shows "Stopped", not an error banner; a `stop_task` success reply alone never changes a task row. Tests in Task 6 (`interruptedResultIsNotAnError`) and Task 5 (`stopTaskReplyChangesNoRow`).

## Execution notes for the controller

- Ledger: `.superpowers/sdd/2026-12-19-shuttle-02-controls/progress.md` (git-ignored). Snapshots and review packages work as in Plan 1: copy `.superpowers/sdd/2026-12-19-shuttle-01-foundation/pkg.sh` into the new folder with `ws` pointed at it; `pkg.sh snap` gives a tree id, `pkg.sh diff LABEL BASETREE` writes the review diff. The real index is never touched.
- Every implementer and reviewer runs on Opus; the final whole-plan review runs on Fable.
- Tests: `cd Packages && swift test`. App: `scripts/build.sh`.

---

## File structure

```
docs/notes/implementation-notes.md                 Task 2: long explanations moved out of code comments
docs/spikes/2026-12-claude-control-channel.md      Task 1: new section "Q10. Plan 2 captures"
CLAUDE.md                                          Task 2: comment rule
Packages/Sources/ShuttleCore/
  Engine/AgentEngine.swift                         Task 3: UserInput.id, EngineCapabilities, SessionControl, LiveSession methods
  Engine/Approvals.swift                           Task 3: ApprovalRequest, AgentQuestion, ApprovalDecision
  Engine/EngineEvent.swift                         Task 3: new events, TurnOutcome
  Session/SessionModel.swift                       Task 3: approvals, delivery, notices, mode/model/effort, hasEnded
  Session/SessionController.swift                  Task 4: controls, respond, ids on send
Packages/Sources/ClaudeEngine/
  ClaudeEngine.swift                               Task 5: capabilities; Task 6: env vars
  ClaudeArguments.swift                            Task 5: mode name mapping; Task 6: --permission-prompt-tool stdio
  ClaudeLiveSession.swift                          Task 5: control requests + replies; Task 6: respond, uuid lines
  Wire/ClaudeControl.swift                         Task 5: control_request encoding, control_response decoding
  Wire/ClaudeApprovals.swift                       Task 6: can_use_tool decoding, reply building
  Wire/ClaudeWireEvent.swift, ClaudeEventMapper.swift   Task 6: new lines and outcomes
Packages/Tests/ClaudeEngineTests/Fixtures/
  fake-claude-control.sh                           Task 5: answers control requests
  claude-*.ndjson (+ .sent)                        Task 1: new captures
Shuttle/Views/
  DevThreadView.swift                              Task 7: queued label, notices, cards, Stop, ended line
  DevControlsBar.swift                             Task 7: mode / model / effort pickers
  DevApprovalCard.swift                            Task 7: tool, question and plan cards
  DevActivityView.swift                            Task 7: Stop on running tasks
```

---

### Task 1: Captures the plan depends on

The spike left six shapes unseen. Capture them with the real CLI before any code depends on them.

**Files:**
- Create: fixtures (names below) in `Packages/Tests/ClaudeEngineTests/Fixtures/`, each stdout-only, with a `.sent.ndjson` where the host wrote anything
- Modify: `docs/spikes/2026-12-claude-control-channel.md` (add "Q10. Plan 2 captures" after Q9, and a row in the Summary table)
- Tools: reuse `.superpowers/spikes/h.py` (`Session`, `clean_env`), `scrub.py`, `scrubcheck.sh` (extend its file list to the new fixtures)

**Interfaces:**
- Produces: the fixtures and one recorded outcome per capture, which Tasks 3, 6 and 7 read (each states its rule for both outcomes).

Every run: `claude -p --input-format stream-json --output-format stream-json --verbose --model haiku --permission-prompt-tool stdio`, plus the flags named, scratch folder `.superpowers/spikes/runs/p2-<name>`, env cleaned. Every user line carries a lowercase `uuid`. Answer prompts only with replies built from `input` (never echo `permission_suggestions`).

- [ ] **Step 1: `claude-plan-mode-approve`** (`--permission-mode plan`). Ask Claude to plan creating `hello.txt` containing `hi` and present it with ExitPlanMode. Reply `{"behavior":"allow","updatedInput":<input>}`. Record: any `system/status` line and its `permissionMode`; whether Claude goes on to write the file in the same turn; the `result`.
- [ ] **Step 2: `claude-interrupt-foreground-command`** (`--permission-mode auto`). Ask for a foreground (not background) Bash `sleep 30 && echo slept`. Wait for the `task_started` with `is_backgrounded:false`, then send `{"subtype":"interrupt"}`. Read 20 s more. Record: whether a `task_updated` or `task_notification` arrives for that task id, its status, and the `result`'s `subtype`/`terminal_reason`/`errors`.
- [ ] **Step 3: `claude-interrupt-during-text`** (`--permission-mode auto`). Ask for a 400-word story with no tools. Interrupt after the first `assistant` line. Record the `result` fields as in Step 2.
- [ ] **Step 4: `claude-set-model-mid-turn`** (`--permission-mode auto`). Ask for a foreground `sleep 6 && echo done`, then reply "ok". While the command runs, send `{"subtype":"set_model","model":"sonnet"}`. Record the response, whether the turn completes normally, and the `message.model` of assistant lines after the reply.
- [ ] **Step 5: `claude-ask-user-question-multiselect`** (default mode). Ask Claude to use AskUserQuestion with one multi-select question "Which colors?" (Red, Blue, Green). Answer `{"behavior":"allow","updatedInput":<input + "answers":{"Which colors?":"Red, Blue"}>}`. Record the tool_result text Claude reads.
- [ ] **Step 6: `claude-permission-prompt-write`** (`--permission-mode default`). Ask Claude to create `note.txt` with the Write tool. Record the `can_use_tool` request's `permission_suggestions` (types present, whether any `addRules` exists for Write), then deny with `"Not now."`.
- [ ] **Step 7: Scrub and check.** Run `scrub.py` on the new files, then `scrubcheck.sh`. Expected: no unparsable lines, no personal strings, no keys beyond those already in the Plan 1 fixtures.
- [ ] **Step 8: Write Q10** in the spike doc: one paragraph per capture with the recorded outcome and a "Consequence" line. Use these rules:
  - Plan approve: if a `system/status` line reports the new mode, Task 6 needs nothing extra. If the mode changes with no status line, write down which mode it became; Task 6 then emits `.permissionModeChanged(<that mode>)` after an approved plan.
  - Foreground interrupt: if a `task_notification` (or `task_updated`) ends the row, Task 3 needs only the replay test. If nothing ends it, Task 3 adds the rule: an `.interrupted` turn ends every running row that no `runningTasks` list has included, as `.stopped`.
  - Interrupt during text: write down `terminal_reason`. Task 6 reads a turn as interrupted when `is_error` is true and either an interrupt was sent during the turn or `terminal_reason` begins with `aborted`.
  - set_model mid-turn: if the turn completes, controls are sent at once. If it breaks the turn, Task 4 holds model and effort changes until `isTurnRunning` is false and sends them then.
  - Multi-select: write down the separator that produced a clean tool_result; Task 6 joins labels with it.
  - Write prompt: write down whether an `addRules` suggestion appears; Task 7's "Allow for session" button follows `canAllowForSession` either way.
- [ ] **Step 9: Report** the six outcomes, the scrub check output, and the new fixture names. Confirm no `.claude/settings*.json` was written anywhere (`git status --short --ignored | grep settings` empty, and `~/.claude/settings.json` mtime unchanged).

---

### Task 2: Apply the comment rule to Plan 1's code

Comment-only. No behavior, signature or test-name changes.

**Files:**
- Modify: every `.swift` file under `Packages/Sources`, `Packages/Tests`, `Shuttle/`
- Create: `docs/notes/implementation-notes.md`
- Modify: `CLAUDE.md` (add the comment rule from Global Constraints under "Rules")

**Interfaces:**
- Produces: `docs/notes/implementation-notes.md` with one `##` heading per moved explanation; later tasks add to it.

- [ ] **Step 1: Count tests before.** Run `cd Packages && swift test 2>&1 | tail -3`. Record the test count.
- [ ] **Step 2: Move long explanations.** For each comment longer than one line, decide: delete it (it restates code or narrates history), shorten it to one line, or move its content to `implementation-notes.md` under a heading named for the concept (for example "Stdin ordering", "Process group on quit", "Runs-tasks list ends only listed rows", "User close is not an error"), with a one-line pointer left in code when a reader of that line needs it. Rulings that explain a non-obvious why (ordering, lifecycle, CLI quirks) must move, not vanish. Keep `JSONValue.swift`'s Clarc header as is.
- [ ] **Step 3: Add the rule to `CLAUDE.md`.**
- [ ] **Step 4: Prove comment-only.** Run a check that strips comment lines and compares:
  ```bash
  for f in $(git diff --name-only -- '*.swift'); do
    diff <(git show HEAD:"$f" | sed -E 's://.*$::' | grep -v '^\s*$') <(sed -E 's://.*$::' "$f" | grep -v '^\s*$') >/dev/null || echo "CODE CHANGED: $f"
  done
  ```
  Expected: no output. (A `//` inside a string literal would trip this; if one does, check that file's diff by hand and say so.)
- [ ] **Step 5: Tests and build.** `swift test` passes with the same count as Step 1, 0 warnings; `scripts/build.sh` succeeds.
- [ ] **Step 6: Report** the comment-line count before and after (`grep -c '//'` summed), the notes headings, and any file checked by hand.

---

### Task 3: The agent-neutral contract and session state

**Files:**
- Modify: `Packages/Sources/ShuttleCore/Engine/AgentEngine.swift`, `Engine/EngineEvent.swift`, `Session/SessionModel.swift`
- Create: `Packages/Sources/ShuttleCore/Engine/Approvals.swift`
- Modify: `Packages/Tests/ShuttleCoreTests/SessionModelTests.swift`; fakes in `SessionControllerTests.swift` gain no-op conformances; `ClaudeEngine` gets compile-only stubs (`perform` and `respond` throw `ClaudeEngineError.sessionNotRunning`; `capabilities` all false/empty) so the package builds
- Modify: `ClaudeEventMapper.swift` only as far as the new `TurnUsage` needs: a `result` with `is_error` becomes `outcome: .failed(message: <today's failureMessage>)` and the separate `.failure` event before it is dropped (the model now sets `lastError` from the outcome); Task 6 refines this

**Interfaces:**
- Produces (all `public`, `Sendable`, `Equatable`):
  ```swift
  // AgentEngine.swift
  struct UserInput { var id: UUID; var text: String; init(id: UUID = UUID(), text: String) }
  struct PermissionModeOption { let id: String; let name: String; let summary: String }
  struct EngineCapabilities {
      let acceptsInputMidTurn: Bool; let canInterrupt: Bool; let canStopTasks: Bool
      let changesModelInPlace: Bool; let changesEffortInPlace: Bool
      let permissionModes: [PermissionModeOption]
  }
  // EngineDescriptor gains `let capabilities: EngineCapabilities` (init parameter, no default)
  enum SessionControl { case interrupt, setModel(String), setEffort(String), setPermissionMode(String), stopTask(id: String) }
  protocol LiveSession {  // added
      func perform(_ control: SessionControl) async throws
      func respond(to requestID: String, with decision: ApprovalDecision) async throws
  }
  // Approvals.swift
  struct AgentQuestion { struct Option { let label: String; let detail: String? }
      let question: String; let header: String?; let options: [Option]; let allowsMultiple: Bool }
  struct ApprovalRequest: Identifiable {
      enum Kind { case tool(name: String, summary: String, detail: String?, canAllowForSession: Bool)
                  case questions([AgentQuestion])
                  case plan(text: String) }
      let id: String; let toolCallID: String?; let kind: Kind
  }
  enum ApprovalDecision { case allow, allowForSession, deny(message: String), answer([String: [String]]) }
  struct ApprovalNotPending: Error, Equatable {}   // an engine's respond throws this when the request was withdrawn or already answered (added in Task 4)
  // EngineEvent.swift
  enum TurnOutcome { case completed, failed(message: String), interrupted }
  enum MessageDelivery { case queued, started, completed }
  enum NoticeKind { case permissionDenied, interrupted }
  // TurnUsage: `isError: Bool` is replaced by `outcome: TurnOutcome`
  // EngineEvent adds:
  case approvalRequested(ApprovalRequest)
  case approvalWithdrawn(id: String)
  case permissionDenied(toolCallID: String?, toolName: String, message: String)
  case permissionModeChanged(String)
  case modelChanged(String)
  case effortChanged(String)
  case userMessage(id: UUID, delivery: MessageDelivery)
  // SessionModel adds (public internal(set) unless noted)
  var permissionMode: String?; var effort: String?
  var pendingApprovals: [ApprovalRequest]
  var queuedMessageIDs: Set<UUID>
  var stoppingTaskIDs: Set<String>
  var hasEnded: Bool
  // ThreadItem adds: case notice(id: String, kind: NoticeKind, text: String)
  func recordUserMessage(_ text: String, id: UUID, clearsError: Bool = true)   // replaces the id-less form
  func removeApproval(id: String)            // internal; controller calls it when answering
  func noteStopRequested(taskID: String)     // internal
  func seed(model: String?, effort: String?, permissionMode: String?)  // internal; controller calls it before opening
  ```
  `.plan` answers use `.allow` / `.deny(message:)`; `.questions` answers use `.answer` (question text → chosen labels) or `.deny`.

Reducer rules (each pinned by a test in Step 1):
- `.approvalRequested` appends (an existing id is replaced in place); `.approvalWithdrawn` and `removeApproval` remove; `.ended` and `applyStreamEndWithoutExit` clear all.
- `.userMessage(.queued)` inserts into `queuedMessageIDs`; `.started` and `.completed` remove.
- `.turnFinished(outcome: .failed(m))` sets `lastError = m`; `.interrupted` appends `.notice(kind: .interrupted, text: "Stopped")` and sets no error; `.completed` changes neither.
- `.permissionDenied` appends `.notice(id: "denied-" + (toolCallID ?? uuid), kind: .permissionDenied, text: "\(toolName) was blocked: \(message)")`.
- `.permissionModeChanged` / `.modelChanged` / `.effortChanged` set the property.
- `stoppingTaskIDs` loses an id when that row leaves `.running`.
- `hasEnded` becomes true wherever `closeOutSession()` runs; never false again.
- Task 1 Step 2's rule: only if that capture showed no event ending the row, `.turnFinished(.interrupted)` sets every running row whose id is not in `listedTaskIDs` to `.stopped` with `endedAt = now()`.

- [ ] **Step 1: Write the failing tests** in `SessionModelTests.swift`:
  - `approvalRequestedThenWithdrawn`: request `a1` then `.approvalWithdrawn(id: "a1")` → `pendingApprovals.isEmpty`.
  - `endClearsPendingApprovals`: request, then `.ended(exitCode: 0)` → empty; `hasEnded == true`, `isLive == false`.
  - `streamEndWithoutExitAlsoEnds`: `applyStreamEndWithoutExit(closedByUser: true)` → `hasEnded == true`, `pendingApprovals.isEmpty`.
  - `queuedMessageClearsWhenStarted`: `.userMessage(id: x, delivery: .queued)` → contains x; `.started` → not.
  - `failedTurnSetsErrorText`: `.turnFinished(usage(outcome: .failed(message: "Reached maximum number of turns (1)")))` → `lastError == "Reached maximum number of turns (1)"`.
  - `interruptedTurnIsStoppedNotError`: `.interrupted` → `lastError == nil`, last item is `.notice(kind: .interrupted, text: "Stopped")`, `isTurnRunning == false`.
  - `permissionDeniedBecomesNotice`: `.permissionDenied(toolCallID: "t1", toolName: "Bash", message: "needs approval")` → last item `.notice(id: "denied-t1", kind: .permissionDenied, text: "Bash was blocked: needs approval")`.
  - `modeModelEffortFollowEvents`: after `seed(model: "opus", effort: "high", permissionMode: "auto")`, `.permissionModeChanged("plan")`, `.modelChanged("claude-sonnet-5-5")`, `.effortChanged("low")` → the three properties equal those values.
  - `stoppingClearsWhenRowEnds`: running row `b1`, `noteStopRequested(taskID: "b1")`, `.taskFinished(id: "b1", status: .stopped, …)` → `stoppingTaskIDs.isEmpty`.
  - Existing tests that built `TurnUsage(isError:)` switch to `outcome:`.
- [ ] **Step 2: Run** `cd Packages && swift test --filter SessionModelTests`. Expected: compile failure on the missing types.
- [ ] **Step 3: Implement** the types and reducer rules above. `recordUserMessage` uses the given id for `ThreadItem.user`.
- [ ] **Step 4: Run** `swift test`. Expected: all pass, 0 warnings.
- [ ] **Step 5: Report.**

---

### Task 4: SessionController commands

**Files:**
- Modify: `Packages/Sources/ShuttleCore/Session/SessionController.swift`
- Test: `Packages/Tests/ShuttleCoreTests/SessionControllerTests.swift` (extend `FakeLiveSession` to record `performed: [SessionControl]`, `responses: [(String, ApprovalDecision)]` and `sentInputs: [UserInput]`, and to throw on demand)

**Interfaces:**
- Consumes: Task 3's contract.
- Produces (all `public`, `@MainActor`):
  ```swift
  func interrupt() async
  func setModel(_ model: String) async
  func setEffort(_ effort: String) async
  func setPermissionMode(_ mode: String) async
  func stopTask(id: String) async
  func respond(to requestID: String, with decision: ApprovalDecision) async
  ```
  `start()` calls `model.seed(model: request.model, effort: request.effort, permissionMode: request.permissionMode)` before opening. `send(_ text:)` makes one `UserInput` and records it with the same id, so the thread row and the engine message share an id.

Behavior:
- Every command acts only when the phase is `.open` and the session has not ended; otherwise it does nothing and sets no error (the window disables the controls then).
- A thrown error becomes `model.apply(.failure(message:))`, except after the user closed the session.
- `respond` calls `model.removeApproval(id:)` before awaiting the engine. If the engine throws because the request is no longer pending, no error shows.
- `stopTask` calls `model.noteStopRequested(taskID:)` before awaiting; the row itself changes only from task events.
- Task 1 Step 4's rule: only if that capture showed `set_model` mid-turn breaks the turn, `setModel` and `setEffort` called while `model.isTurnRunning` store the latest value and send it when the turn finishes.

- [ ] **Step 1: Write the failing tests:**
  - `sendUsesOneIDForThreadAndEngine`: after `send("hi")`, the fake's `sentInputs[0].id` equals the id of the `.user` item.
  - `controlsReachTheSession`: `interrupt()`, `setModel("sonnet")`, `setEffort("low")`, `setPermissionMode("plan")`, `stopTask(id: "b1")` → `performed == [.interrupt, .setModel("sonnet"), .setEffort("low"), .setPermissionMode("plan"), .stopTask(id: "b1")]`.
  - `controlsAreNoOpsWhenNotOpen`: before `start()` and after the stream ended, `interrupt()` → `performed.isEmpty`, `lastError == nil`.
  - `rejectedControlShowsItsMessage`: the fake throws `SendFailure("Cannot set permission mode")` on `.setPermissionMode` → `lastError == "Cannot set permission mode"`.
  - `respondRemovesTheCardFirst`: event `.approvalRequested(a1)`, then `respond(to: "a1", with: .allow)` → `pendingApprovals.isEmpty` and fake `responses == [("a1", .allow)]`.
  - `stopTaskMarksStoppingOnly`: running row `b1`; `stopTask(id: "b1")` → `stoppingTaskIDs == ["b1"]`, row status still `.running`.
  - `queuedFlushHappensInTheOpeningStep` (pins the deferred same-step flush): gate the open; `send("one")` while opening; release the open and, in the same main-actor turn that `start()` resumes, call `send("two")` → `sentInputs.map(\.text) == ["one", "two"]`.
  - `seedComesFromTheRequest`: request with model `opus`, effort `high`, mode `auto` → after `start()`, `model.model == "opus"`, `effort == "high"`, `permissionMode == "auto"`.
- [ ] **Step 2: Run** `swift test --filter SessionControllerTests`. Expected: the new tests fail.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** `swift test`. Expected: all pass, 0 warnings.
- [ ] **Step 5: Report.**

---

### Task 5: Claude control channel

**Files:**
- Create: `Packages/Sources/ClaudeEngine/Wire/ClaudeControl.swift`
- Modify: `ClaudeLiveSession.swift`, `ClaudeEngine.swift`, `ClaudeArguments.swift`, `Wire/ClaudeWireEvent.swift` (decode `control_response`)
- Create: `Packages/Tests/ClaudeEngineTests/Fixtures/fake-claude-control.sh`
- Test: `Packages/Tests/ClaudeEngineTests/ClaudeControlTests.swift`, `ClaudeArgumentsTests.swift`

**Interfaces:**
- Consumes: Task 3's `SessionControl`, `EngineCapabilities`.
- Produces:
  ```swift
  enum ClaudeControl {   // internal
      static func requestLine(id: String, _ control: SessionControl) throws -> Data
      // permission mode "default" is sent as "default"; model and effort as given
  }
  enum ClaudeControlReply { case success(JSONValue?), error(String) }  // internal, decoded from control_response
  // ClaudeEngineError adds: case controlRejected(String), controlTimedOut
  // ClaudeLiveSession: perform(_:) implemented; init gains `controlTimeout: Duration = .seconds(30)`
  // ClaudeEngine.descriptor.capabilities:
  //   acceptsInputMidTurn, canInterrupt, canStopTasks, changesModelInPlace, changesEffortInPlace: true
  //   permissionModes (in this order):
  //     default     "Ask permissions"  "Asks before edits and commands."
  //     acceptEdits "Accept edits"     "Edits files without asking. Asks before other commands."
  //     plan        "Plan mode"        "Reads and plans. Changes nothing until you approve the plan."
  //     auto        "Auto"             "Runs most actions without asking. A safety check still stops risky ones."
  ```
  Wire shapes (from the spike):
  - interrupt `{"subtype":"interrupt"}`; set_model `{"subtype":"set_model","model":m}`; effort `{"subtype":"apply_flag_settings","settings":{"effortLevel":e}}`; mode `{"subtype":"set_permission_mode","mode":m}`; stop `{"subtype":"stop_task","task_id":id}`; all inside `{"type":"control_request","request_id":id,"request":{…}}`.
  - Request ids are `shuttle-<n>`, counting from 1 per session.
  - `ClaudeArguments`: Shuttle's `default` goes to `--permission-mode manual` (the flag's name for it); other ids pass through.

Behavior in `ClaudeLiveSession.perform`:
- Writes through the same `StdinWriter` queue as user messages, so order is kept.
- Waits for the `control_response` with its id. `success` returns; `error` throws `.controlRejected(<error text>)`. No reply within `controlTimeout` throws `.controlTimedOut`.
- Every waiter is failed with `.sessionNotRunning` when the session ends, and `perform` after the end or during `close()` throws `.sessionNotRunning` at once.
- On success: `setModel` yields `.modelChanged(<response "model" when it is a string, else the requested id>)`; `setEffort` yields `.effortChanged(e)`; `setPermissionMode` yields `.permissionModeChanged(<response "mode" when a string, else the requested id>)`. `interrupt` and `stopTask` yield nothing.
- `interrupt` calls `mapper.noteInterruptSent()` before writing (Task 6 reads that flag; in this task it is a stored no-op).

`fake-claude-control.sh` (POSIX sh, no other tools beyond `sed`): appends every stdin line to `$FAKE_STDIN_LOG`; for each line containing `"control_request"`, extracts `request_id` and `subtype` with `sed`, then per `$FAKE_CONTROL` writes one line to stdout: `ok` → `{"type":"control_response","response":{"subtype":"success","request_id":"<id>","response":<payload>}}` where payload is `{"model":"claude-sonnet-5-5"}` for `set_model`, `{"mode":"default"}` for `set_permission_mode`, else `{}`; `error` → `{"type":"control_response","response":{"subtype":"error","request_id":"<id>","error":"Unsupported control request subtype: <subtype>"}}`; `silent` → nothing; `exit` → exits 0. Prints `$FAKE_FIXTURE` (if set) after the first stdin line.

- [ ] **Step 1: Write the failing tests** in `ClaudeControlTests.swift`:
  - `requestLinesMatchTheSpike`: decode each `requestLine` as JSON and compare to the shapes above (`set_permission_mode` with `"plan"`, `apply_flag_settings` with `"low"`, `stop_task` with `"bur4x3daf"`).
  - `setModelYieldsResolvedModel`: fake `ok`; `perform(.setModel("sonnet"))` returns; events contain `.modelChanged("claude-sonnet-5-5")`.
  - `rejectedControlThrowsItsText`: fake `error`; `perform(.setEffort("low"))` throws `.controlRejected("Unsupported control request subtype: apply_flag_settings")`.
  - `pendingControlFailsWhenSessionEnds`: fake `exit`; `perform(.interrupt)` throws `.sessionNotRunning` within 5 s (`.timeLimit(.minutes(1))`).
  - `pendingControlFailsOnClose`: fake `silent`; start `perform(.interrupt)`, then `close()` → it throws `.sessionNotRunning`.
  - `unansweredControlTimesOut`: fake `silent`, `controlTimeout: .milliseconds(300)` → `.controlTimedOut`.
  - `stopTaskReplyChangesNoRow`: fake `ok`; `perform(.stopTask(id: "b1"))` → no `.taskUpdated`/`.taskFinished`/`.runningTasks` event emitted.
  - `controlsKeepOrderWithMessages`: `send` then `perform(.interrupt)` then `send` → stdin log lines in that order.
  - `ClaudeArgumentsTests.defaultModeUsesTheFlagName`: `permissionMode: "default"` → contains `["--permission-mode", "manual"]`; `"plan"` → `"plan"`.
- [ ] **Step 2: Run** `swift test --filter ClaudeControlTests`. Expected: fail.
- [ ] **Step 3: Implement.** Route `control_response` lines to the waiters in the pump, before the mapper. A `control_response` whose id has no waiter is ignored.
- [ ] **Step 4: Run** `swift test`. Expected: all pass, 0 warnings.
- [ ] **Step 5: Report.**

---

### Task 6: Approvals, message delivery and turn outcomes from the Claude stream

**Files:**
- Create: `Packages/Sources/ClaudeEngine/Wire/ClaudeApprovals.swift`
- Modify: `Wire/ClaudeWireEvent.swift`, `Wire/ClaudeEventMapper.swift`, `ClaudeLiveSession.swift`, `ClaudeArguments.swift`, `ClaudeEngine.swift`
- Test: `Packages/Tests/ClaudeEngineTests/ClaudeApprovalTests.swift`, `ClaudeTurnTests.swift`, `ClaudeArgumentsTests.swift`, `FixtureReplayTests.swift`

**Interfaces:**
- Consumes: Task 3 (events, `ApprovalRequest`, `ApprovalDecision`), Task 5 (`StdinWriter` ordering, `noteInterruptSent`).
- Produces:
  ```swift
  // ClaudeEventMapper (internal)
  mutating func userMessageSent(id: String) -> [EngineEvent]          // id is the lowercase uuid string written
  mutating func noteInterruptSent()
  mutating func reply(to requestID: String, with decision: ApprovalDecision) -> Data?   // nil when not pending; removes it
  // ClaudeLiveSession
  func respond(to requestID: String, with decision: ApprovalDecision) async throws   // throws ShuttleCore's ApprovalNotPending when reply(...) is nil; writes nothing then
  static func userMessageLine(_ input: UserInput) throws -> Data   // adds "uuid": input.id.uuidString.lowercased()
  ```

Decoding (new `ClaudeWireEvent` cases; field names from the fixtures):
- `control_request` with `request.subtype == "can_use_tool"` → `.approvalRequested`:
  - `tool_name == "AskUserQuestion"` → `.questions` from `input.questions[]` (`question`, `header`, `options[].label/.description`, `multiSelect`).
  - `tool_name == "ExitPlanMode"` → `.plan(text: input.plan)`.
  - otherwise `.tool(name: display_name ?? tool_name, summary: <the mapper's existing summary(name:input:)>, detail: request.description, canAllowForSession: <any permission_suggestions element with type "addRules">)`.
  - `toolCallID` = `tool_use_id`. The mapper keeps `input` and the `addRules` suggestions by request id for `reply`.
- `control_cancel_request` → `.approvalWithdrawn(id:)` and the pending entry is dropped.
- `command_lifecycle` for an id the mapper sent → `.userMessage(id: UUID(uuidString:)!, delivery:)` (`queued`/`started`/`completed`); ids it didn't send are ignored.
- `system/status` with a string `permissionMode` → `.permissionModeChanged`. The first `init`'s `permissionMode` → `.permissionModeChanged` right after `.sessionStarted`.
- `system/permission_denied` → `.permissionDenied(toolCallID: tool_use_id, toolName: tool_name, message: message)`.
- `result` gains `errors: [String]?` and `terminal_reason: String?`.

Replies built by `reply(to:with:)`, each `{"type":"control_response","response":{"subtype":"success","request_id":<id>,"response":<r>}}`:
- `.allow` → `{"behavior":"allow","updatedInput":<input>}`
- `.allowForSession` → as allow, plus `"updatedPermissions":[<each addRules suggestion with "destination":"session">]`; any other suggestion type is never sent
- `.deny(m)` → `{"behavior":"deny","message":m}`
- `.answer(map)` → allow with `updatedInput` = input plus `"answers":{question: labels joined with Task 1 Step 5's separator}`

Turn rules in the mapper:
- `userMessageSent(id:)` records the id; it opens a turn (`.turnStarted(.user)`) only when none is open.
- `command_lifecycle started` for a sent id while no turn is open → `.turnStarted(.user)` before the `.userMessage` event.
- `result` → `.turnFinished(TurnUsage(…, outcome:))`, and no separate `.failure` event any more:
  - `is_error` false → `.completed`.
  - `is_error` true and (an interrupt was sent since the turn opened, or `terminal_reason` begins with `aborted`) → `.interrupted`.
  - otherwise `.failed(message:)`: the `result` string when non-empty; else `errors` minus entries beginning `[ede_diagnostic]`, joined with a newline; else the existing subtype sentence.
- `noteInterruptSent()` sets the flag only while a turn is open; `result` clears it.
- If Task 1 Step 1 showed the mode changes after an approved plan with no status line: after writing an `.allow` reply for a `.plan` request, `respond` yields `.permissionModeChanged(<the mode recorded>)`.

Launch: `ClaudeArguments.build` appends `--permission-prompt-tool stdio` after the permission mode (before `extra`). `ClaudeEngine.open` adds `CLAUDE_CODE_ENABLE_SDK_FILE_CHECKPOINTING=1` and `CLAUDE_CODE_ENABLE_TODO_TOOLS=1` to the environment (before `extraEnvironment`, which still wins).

- [ ] **Step 1: Write the failing tests:**
  - `ClaudeApprovalTests` (feed fixture lines to a mapper):
    - `toolPromptFromFixture`: first `can_use_tool` in `claude-permission-prompts-stdio.ndjson` → `.tool(name: "Bash", summary: "touch one.txt", detail: "Create empty file one.txt in current directory", canAllowForSession: true)`, `toolCallID` starts with `toolu_019t`.
    - `allowAndDenyMatchTheSpike`: `reply(to:"f2f1602f-…", .allow)` and `reply(to:"2b978876-…", .deny(message: "No to this one."))` decode equal (as JSON) to lines 3 and 5 of the `.sent` fixture.
    - `allowForSessionSendsOnlySessionRules`: `reply(to:"a59e620e-…", .allowForSession)` → `updatedPermissions == [{"type":"addRules","rules":[{"toolName":"Bash","ruleContent":"touch three.txt"}],"behavior":"allow","destination":"session"}]`; the bytes contain neither `localSettings` nor `setMode` nor `addDirectories`.
    - `noAllowForSessionWithoutRuleSuggestion`: a `can_use_tool` line with only a `setMode` suggestion → `canAllowForSession == false`; `.allowForSession` on it sends no `updatedPermissions` key.
    - `questionFromFixture`: `claude-ask-user-question.ndjson` → one `AgentQuestion(question: "Which color?", header: "Color", options: [Red/"Choose red", Blue/"Choose blue"], allowsMultiple: false)`; `.answer(["Which color?": ["Red"]])` → `updatedInput.answers == {"Which color?":"Red"}` and `updatedInput.questions` unchanged.
    - `multiSelectAnswerJoins`: from Task 1's multi-select fixture, `["Which colors?": ["Red","Blue"]]` → the joined string recorded in Q10.
    - `planFromFixture`: `claude-plan-mode-exit.ndjson` → `.plan(text:)` starting `"1. Create `hello.txt`"`.
    - `withdrawnRequestWritesNoReply`: replay `claude-interrupt-pending-prompt.ndjson` → `.approvalWithdrawn(id: "60ba36db-…")`, and `reply(to: "60ba36db-…", .allow) == nil`.
    - `replyIsSentOnce`: a second `reply` for the same id → nil.
  - `ClaudeTurnTests`:
    - `midTurnDuringTextOpensUserTurn`: replay `claude-midturn-message-during-text.ndjson` with `userMessageSent(id:)` for both `.sent` uuids at their positions → two `.turnStarted(.user)`, no `.turnStarted(.agent)`, two `.turnFinished`.
    - `midTurnDuringToolStaysOneTurn`: `claude-midturn-message-during-tool.ndjson` → one `.turnStarted(.user)`, one `.turnFinished`, and both ids reach `.userMessage(…, .completed)`.
    - `interruptedResultIsNotAnError`: the interrupt `result` of `claude-control-mode-model-effort-interrupt.ndjson` → `outcome == .interrupted` and no `.failure` event.
    - `interruptedDuringTextToo`: Task 1's `claude-interrupt-during-text` with `noteInterruptSent()` before its interrupt → `.interrupted`.
    - `failedTurnsCarryTheCLIText`: max-turns → `.failed(message: "Reached maximum number of turns (1)")`; max-budget → `"Reached maximum budget ($0.000001)"`; bad model → the `result` string beginning "There's an issue with the selected model".
    - `statusAndInitReportMode`: `claude-interrupt-pending-prompt.ndjson` yields `.permissionModeChanged("plan")` then `.permissionModeChanged("default")`.
    - `permissionDeniedFromFixture`: `claude-permission-prompts-no-tool.ndjson` → four `.permissionDenied(toolName: "Bash", …)`.
    - `userLineCarriesLowercaseUUID`: `userMessageLine(UserInput(id: X, text: "hi"))` decodes with `uuid == X.uuidString.lowercased()`.
    - `foregroundInterruptFixture`: replay Task 1's `claude-interrupt-foreground-command` through mapper and a `SessionModel` → no task row is `.running` at the end.
  - `ClaudeArgumentsTests`: every case now expects `--permission-prompt-tool stdio` after the mode options.
  - `FixtureReplayTests`: the new fixtures are included in `everyStdoutFixtureIsReplayed`.
- [ ] **Step 2: Run** `swift test --filter "ClaudeApprovalTests|ClaudeTurnTests|ClaudeArgumentsTests"`. Expected: fail.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** `swift test`. Expected: all pass, 0 warnings, including `LiveClaudeTests` when enabled (`SHUTTLE_LIVE_TESTS=1` as in Plan 1).
- [ ] **Step 5: Report.**

---

### Task 7: Plain controls in the dev window

Plain on purpose: Plan 4 builds the designed + menu, model picker, permission modal (ported from Clarc) and question view (ported from Clarc's AskUserQuestion view).

**Files:**
- Create: `Shuttle/Views/DevControlsBar.swift`, `Shuttle/Views/DevApprovalCard.swift`
- Modify: `Shuttle/Views/DevThreadView.swift`, `Shuttle/Views/DevActivityView.swift`, `Shuttle/Views/RootView.swift`

**Interfaces:**
- Consumes: Task 4's controller methods; Task 3's model properties; `ClaudeEngine().descriptor.capabilities.permissionModes`.

- [ ] **Step 1: `DevControlsBar`** above the message field: a mode `Picker` over `permissionModes` (name shown, summary as help text) bound to `model.permissionMode` and calling `setPermissionMode`; a model `Picker` over `opus`, `fable`, `sonnet`, `haiku` calling `setModel`, with `model.model` shown beside it; an effort `Picker` over `low`, `medium`, `high`, `xhigh`, `max` calling `setEffort`; a Stop button (`interrupt()`) enabled only while `isTurnRunning`. All disabled when `!model.isLive || model.hasEnded`.
- [ ] **Step 2: `DevApprovalCard`** for `model.pendingApprovals.first`, shown above the message field:
  - `.tool`: name, summary (monospaced), detail; buttons Allow, Allow for session (only when `canAllowForSession`), Deny (sends `.deny(message: "The user denied this.")`).
  - `.questions`: each question with its options as toggles (single choice unless `allowsMultiple`) plus an "Other" free-text field; typed text counts as that question's answer (alone for single choice, added to the picked labels for multi-select); Send answers (`.answer`) is enabled once every question has a choice or text; Skip (`.deny(message: "The user skipped the question.")`).
  - `.plan`: the plan text in a scroll view; Approve (`.allow`); a feedback text field and Keep planning (`.deny(message: <the feedback, or "Keep planning; do not start yet." when empty>)`).
- [ ] **Step 3: `DevThreadView`:** a user row whose id is in `queuedMessageIDs` shows "Queued" in secondary text; `.notice` rows show their text in secondary (interrupted) or orange (permission denied); when `hasEnded`, a line "Session ended." below the error, and the message field and controls disabled.
- [ ] **Step 4: `DevActivityView`:** a running task row whose kind is not `.other` gets a Stop button calling `stopTask(id:)`; while its id is in `stoppingTaskIDs` the button reads "Stopping…" and is disabled.
- [ ] **Step 5:** `RootView.devPermissionMode` stays `auto`.
- [ ] **Step 6: Build** `scripts/build.sh`. Expected: BUILD SUCCEEDED, 0 warnings in Shuttle sources.
- [ ] **Step 7: Report** with the build output tail. (The live window run is Task 8.)

---

### Task 8: End to end with the real CLI and the real window

**Files:**
- Modify: `Packages/Tests/ClaudeEngineTests/LiveClaudeTests.swift`

**Interfaces:**
- Consumes: everything above.

- [ ] **Step 1: Write live tests** (enabled by `SHUTTLE_LIVE_TESTS=1`, `.timeLimit(.minutes(3))`, scratch folder under `.superpowers/spikes/runs/p2-live-*`, env cleaned, `--model haiku`, mode `default`):
  - `approveDenyAndAllowForSession`: ask for `touch one.txt` → approval arrives → `.allow` → file exists; ask for `touch two.txt` → `.deny(message: "No")` → file absent and a turn finishes; ask for `touch three.txt` → `.allowForSession` → file exists; ask for `touch three.txt` again → no approval event that turn; then `git -C <repo root> status --short | grep settings` is empty.
  - `questionAcceptsFreeText`: ask Claude to use AskUserQuestion with one single-choice question (two options); answer `.answer([q: ["Purple"]])` (not an option) → the turn completes and the reply mentions Purple.
  - `interruptStopsAForegroundCommand`: ask for foreground `sleep 30 && echo slept`; once `.taskStarted` (or the tool call) arrives, `perform(.interrupt)` → `.turnFinished(outcome: .interrupted)` within 15 s; next message completes.
  - `modeModelAndEffortChangeInPlace`: `perform(.setPermissionMode("plan"))` → `.permissionModeChanged("plan")`; `.setModel("sonnet")` → `.modelChanged` containing `sonnet`; `.setEffort("low")` returns; the next turn completes.
  - `sendWhileWorkingQueues`: send a no-tools story request, then a second message 1 s later → `.userMessage(second, .queued)` then `.started` then `.completed`, and every `.turnStarted` is `.user`.
  - `stopTaskEndsABackgroundCommand`: background `sleep 300` → `.taskStarted`; `perform(.stopTask(id:))` → `.taskFinished(status: .stopped)` within 15 s.
- [ ] **Step 2: Run** `cd Packages && SHUTTLE_LIVE_TESTS=1 swift test --filter LiveClaudeTests`. Expected: all pass.
- [ ] **Step 3: Real window run (controller, with Chris's computer-use approval).** `scripts/build.sh && open build/Shuttle.app`, scratch folder `.superpowers/spikes/p2-window`. Switch mode to Ask permissions; send "Use Bash to run: touch a.txt" → the card shows → Allow → done; repeat with `touch b.txt` → Deny → notice/refusal shows; send a long story request, send a second message while it streams → "Queued" then answered; press Stop during a `sleep 30` → "Stopped", no red error; start a background `sleep 300` → Stop on its row → stopped; switch model to sonnet → the label follows. Screenshot the card and the queued row into `.superpowers/verification/` (not git).
- [ ] **Step 4: Quit check.** With a background `sleep 300` running, quit with Cmd-Q; `pgrep -fl 'sleep 300'` is empty and `pgrep -x claude` lists no Shuttle child.
- [ ] **Step 5: Report** test output, screenshots' paths and the quit check.

---

## Plans after this one

Unchanged from Plan 1's roadmap, with these carried in:
- **Plan 3** must re-capture the Bash rewind case with hooks off before designing Undo (spike Q2). `--include-partial-messages` lands there (Ruling D).
- **Plan 4** builds the designed permission, question and plan-approval views on Task 3's `ApprovalRequest` (Chris, 2026-12-19): they look like Shuttle's mockup and work like the Claude Code desktop app, including a free-text "Other" answer and plan approval. Clarc's permission modal and AskUserQuestion view are a starting point only (Clarc has neither free text nor plan approval). Plan 4 first records how the desktop app's question and plan-approval prompts behave (choices offered, keys, what each choice sends) and matches that. It also fills the model picker from the CLI's `initialize` models, decides whether `dontAsk` joins the mode list, and checks which slash commands work under `-p`.
- **Plan 4** also: screenshots and other images attach through the + menu (⌘U), paste (⌘V) and drag-and-drop, as in Clarc, and a sent image shows as a thumbnail in the user's message in the thread (click to open full size) (Chris, 2026-12-19). Before building, capture with the real CLI whether stream-json user lines accept image content blocks or Shuttle must pass a file path for Claude to read.
- **Plan 4** also, from Plan 2's final review and window run: (1) `ApprovalRequest.Kind.tool` carries the rule text that "Allow for session" would grant instead of a Bool, so the card can say "don't ask again for X", and non-Bash calls show their input (an MCP prompt's session rule covers the whole tool; real capture `claude-computer-use-mcp-config.ndjson`). Consider sending only `behavior == "allow"` rules rebuilt from known keys. (2) The mode, model and effort controls are disabled until the first message, because the session reads as live only at the CLI's first `init`; decide whether they work before the first message (for example from the `initialize` reply). (3) A session launched in plan mode ran on Sonnet despite `--model haiku` (spike Q10): the model label should follow what the CLI reports.
- **Plan 5:** Claude's task checklist in the Activity panel (tools need `CLAUDE_CODE_ENABLE_TODO_TOOLS=1`, on from Task 6), with "last updated", live work kept separate.
- **Plan 6:** Codex approvals map onto the same `ApprovalRequest` / `ApprovalDecision`.
- **Plan 7:** when Shuttle finds `claude`, it reads `claude --version` and warns if it is older than 2.1.345, the minimum for auto mode after February 16, 2027 (changelog "Auto mode changes on February 16, 2027"). Shuttle opens sessions in auto mode, and an older CLI would lose it, in some cases with no clear error (Chris, 2026-12-19).
- Computer use stays a v1 gap under `-p`.
