# Shuttle Plan 14: fork and edit

**Goal:** Fork a session from a message, a reply or the sidebar, and edit an earlier message in place, for both agents.

**Architecture:** One cut point everywhere: before a user message's id. `SessionRequest.copyEndsBefore` forks there;
`LiveSession.goBack(before:past:)` removes from there. `SessionController.resend` runs an edit's four steps as one piece of
work on the delivery chain. `Workspace.fork` makes the copy and links it like a side chat, with a `SessionFork` that says
where the copied part ends.

**Spec:** `docs/superpowers/specs/2026-12-27-fork-and-edit-design.md`

## Constraints

- No commit until Chris asks. Shuttle Dev only. An existing `workspace.json` must load.
- Core and interface name no CLI. Side chat stays as it is.
- Comments: none by default, one line at most; longer notes in `implementation-notes.md`.

## Review Focus

- A message sent from the message box during an edit arrives after the edited one, never before or instead of it.
- Going back stops halfway (Claude steps): the thread shows what the agent still knows, not what it showed before.
- A reply whose message was queued during an earlier one: the earlier reply's end stays when the later one goes.
- An edit of the very first message, and a fork before it, which leaves nothing to copy.
- After an edit and a relaunch: the thread, Undo and the "Forked from" line are as they were.

### Task 1: Engines

**Files:** `AgentEngine.swift`, `ClaudeArguments.swift`, `ClaudeEngine.swift`, `ClaudeControl.swift`,
`ClaudeLiveSession.swift`, new `History/ClaudeCutPoint.swift`; `CodexEngine.swift`, `CodexLiveSession.swift`,
new `Wire/CodexTurns.swift`.

**Produces:** `SessionRequest.copyEndsBefore: UUID?`; `EngineCapabilities.canGoBack: Bool`;
`LiveSession.goBack(before: UUID, past later: [UUID]) async throws -> WentBack`;
`WentBack { reached: UUID?, problem: String? }` (`later` is newest first).

- [x] Failing tests: arguments with a cut and before the first message; the line before a message, past attachments and
  after a stop; the control line; stepping, `turn_running` retried, half-way result; Codex turn lookup, fork and revert
  requests
- [x] Implement; both engine suites pass

### Task 2: Session core

**Files:** `SessionModel.swift`, `SessionController.swift`, new `Session/SessionEdit.swift`.

**Produces:** `SessionModel.remove(from: UUID)`, `opensTurn(_: UUID) -> Bool`; `SessionController.canEdit(_:)`,
`filesToUndo(from:) -> [String]`, `resend(_:text:attachments:undoing:confirmed:) async -> EditResult`;
`EditResult { sent, mustConfirm(UndoPlan), failed(String) }`.

- [x] Failing tests: what goes and stays, stats, turn ids never reused, the order of the four steps, each failure
- [x] Implement; `swift test --filter ShuttleCoreTests` passes

### Task 3: Workspace

**Files:** `SessionFamily.swift`, `Workspace.swift`, new `Workspace/WorkspaceFork.swift`, `WorkspaceTitles.swift`.

**Produces:** `SessionFork { after: UUID?, title: String }` in `SessionLink.fork`;
`Workspace.fork(_ ref: SessionRef, before: UUID? = nil) -> (ref: SessionRef, message: UserMessage?)`;
`Workspace.origin(ofFork:) -> (ref: SessionRef, title: String, after: UUID?)?`.

- [x] Failing tests: the request, the shown history, nesting without family duties, the name before and after the first
  reply, a running original, an old `workspace.json`, an edit past the point of the fork
- [x] Implement; `swift test --filter ShuttleCoreTests` passes

### Task 4: Interface

**Files:** `ThreadRows.swift`, `ThreadView.swift`, `UserMessageView.swift`, `UserBubble.swift`, new `ReplyFooter.swift`,
`ForkLine.swift`, `MessageEdit.swift`, `MessageEditor.swift`; `ComposerDraft.swift`, `SidebarView.swift`, `MainWindow.swift`.

- [x] Failing tests: where reply rows and the fork line go, which messages offer what, what the edit says, Send twice
  when files changed
- [x] Implement; the whole suite passes

### Task 5: Checks, notes, and a look

- [x] `RealClaudeTests`, `RealCodexTests`, live tests for both, `CodexSchemaTests.sent`, `check-clis.sh`,
  `docs/updating.md`, `implementation-notes.md`
- [x] Shuttle Dev: Claude: edit with files changed by hand since, edit a running reply, fork from a message, relaunch.
  Codex: edit the first message, fork from a reply, from the sidebar and during a reply, relaunch. Not done: a Codex edit
  with the undo box ticked, the sidebar's Fork on a session that is working, and dark mode beyond the tests' pictures
