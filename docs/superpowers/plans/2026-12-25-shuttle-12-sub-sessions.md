# Shuttle Plan 12: Sub-sessions Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Shuttle folds sub-sessions under their parent, shows what sessions say to each other, and lets Claude start, steer and hear back from sub-sessions.

**Architecture:** `ClaudeEngine` turns the CLI's and the desktop app's forms into neutral events and links (`SessionLine`, `FamilyRequest`, `CompanionRecords`), and offers Shuttle's two tools over the control channel. `Workspace` keeps the links, starts and wakes sessions, and delivers reports. `ShuttleUI` draws the fold, the lines and the card.

**Tech Stack:** Swift 6, SwiftUI and AppKit, Swift Testing.

**Spec:** `docs/superpowers/specs/2026-12-25-sub-sessions-design.md`, approved by Chris on 2026-12-25. Read all of it first: this plan says where and how, the spec says what and why.

## Global Constraints

- No third-party dependencies. Swift 6, macOS 15+. Newer system features stay behind `#available`.
- Layer rule: `ShuttleCore` and `ShuttleUI` never mention a specific CLI or the desktop app by name.
- Comments: none by default, one line at most. Longer reasoning goes in `docs/notes/implementation-notes.md` under a heading. Never narrate the change.
- **Never commit.** Saved state from today's app must load.
- Tests never write under `~/.claude`, `~/.codex`, `~/Library/Application Support/Claude` or `~/Library/Application Support/Shuttle`. Nothing opens, quits or drives `/Applications/Shuttle.app`.
- Test first for behavior. Every task leaves its own tests and the existing ones passing.
- Exact copy for lines: "Message from", "Message to", "Started", "Brief from", "finished a turn", "stopped with an error", "is on hold". Card buttons: "Start", "Not now". The divider: "New". The brake's button: "Continue".
- Exact numbers: 5 sub-sessions before "Show more"; 4 working at once; report text 1,000 characters; brake over 10 turns in 10 minutes; 10 minutes without activity before a report goes with work still running.

## Review Focus

1. **A sub-session waiting for approval inside a closed parent.** The parent's row must show it. Test: Task 3 `aClosedParentShowsWhatWaitsInside`.
2. **A cyclic or missing parent in the desktop files.** Every session still shows exactly once. Test: Task 3 `everySessionShowsOnceWhateverTheLinks`.
3. **Chris types in a sub-session while the parent's message runs there.** The report still goes, once. Test: Task 5 `aTurnTheUserJoinedIsReportedOnce`.
4. **Shuttle quits while sub-sessions work.** Next launch starts nothing by itself, and the parent hears of the cut-off with its next message. Test: Task 5 `quittingReportsTheCutOffWithTheNextMessage`.
5. **A report whose text contains the envelope's own tags or quotes.** It shows as written and can't forge a second report. Test: Task 5 `aReportCannotForgeAnother`.

## Groundwork (done)

`SessionFamily.swift` and `SessionReport.swift` in `ShuttleCore/Engine`, the events `sessionLine`, `familyRequested`, `familyRequestWithdrawn`, `ThreadItem.session`, `ThreadRow.session`, `ApprovalRequest.Kind.subSession`, `SessionControl.setName`, `SessionRequest.familyRole` and `.name`, `UserInput.isFromUser`, `EngineCapabilities.hasSubSessions`, `AgentEngine.companionRecords()`, `LiveSession.answer(_:with:)`, `SidebarSession.parent`, `SessionModel.newItemID`, the new `WorkspaceState` fields, and in `SessionController`: `deliver(_:)`, `deliver(brief:from:titled:)`, `ask(_:answer:)`, `withdrawOwnCard`, `answer`, `setName`, `wake`, and the callbacks `onUserMessage`, `onSessionLine`, `onFamilyRequest`, `onFamilyRequestWithdrawn`, `family`. Views `SessionLineView` and `SubSessionCard` are placeholders.

Order rule: a `sessionLine` comes before the `turnStarted(.agent)` it begins, live and from history. A line that arrives during a turn joins that turn.

## Task 1: Lines from Claude's messages (ClaudeEngine)

**Files:** modify `History/ClaudeHistoryReader.swift`, `Wire/ClaudeWireEvent.swift`, `Wire/ClaudeEventMapper.swift`, `Wire/ClaudeWireDrift.swift`; create `Wire/ClaudePeers.swift`, `Wire/ClaudeReminders.swift`; tests and fixtures in `ClaudeEngineTests`.

- `ClaudePeers`: `struct PeerOrigin: Decodable` (kind, from, name, body, msg_id, verifiedPeerPid, members) and `line(from:id:at:resolve:)`. Only a `<cross-session-message` is a line; a subagent's `<agent-message` stays as today. `members` (several messages joined) give one line each.
- Resolving a sender to a session id: `local_…` through the desktop records (Task 3's `ClaudeDesktopSessions.sessionID(forLocal:)`), a pid live through `~/.claude/sessions/<pid>.json` (`sessionId`; the root is injected), else nil.
- Live: an `isReplay` user line with a peer origin gives `.sessionLine(.received)`. Other replays stay dropped. `system/peer_message_hold` with `state: "held"` gives `.held`; other states nothing.
- History: `user` lines with `turnOrigin: "peer"`, and `queued_command` attachments with a peer origin.
- `SendMessage` to another session: when its result arrives, `.sessionLine(.sent)` with the call's `toolCallID`, name from the recipient, text from `message`, `failure` from a `success: false` result. A `SendMessage` to a subagent stays an ordinary tool row.
- `mcp__shuttle__start_session` and the desktop app's `mcp__ccd_session__start_session`, once their result says a session started: `.started` with the brief as text.
- Reminders: leading `<system-reminder>` blocks come off, and what is left is the message; titles follow the same rule. Shuttle's envelopes (`SessionEnvelope.lines`, `.parent`) and the desktop app's "finished a turn" and "stopped"/failed notes in them become lines, once per note. `turnOrigin: "host_synthetic"` text is never Chris's: a brief (`Background (from the session that started this one):`) is `.brief`, anything else nothing.
- Check every form against the real transcripts in `~/.claude/projects/-Users-Chris-Documents-Claude-Shuttle` (read only); fixtures are short, invented copies of the shapes.

## Task 2: Shuttle's tools (ClaudeEngine)

**Files:** create `ClaudeFamilyTools.swift`; modify `ClaudeLiveSession.swift`, `ClaudeArguments.swift`, `Wire/ClaudeInitialize.swift`, `Wire/ClaudeWireEvent.swift` (the control request only), `ClaudeEngine.swift` (`hasSubSessions: true`, the request's role and name), `scripts/check-clis.sh`, `scripts/cli/claude_startup.py`, `docs/updating.md`; tests in `ClaudeEngineTests`.

- `initialize` carries `sdkMcpServers: ["shuttle"]` when the request has a `familyRole`. `mcp_message` requests are answered with `{"mcp_response": …}`: `initialize`, `notifications/initialized`, `tools/list`, `ping`, `tools/call`; an unknown method gets JSON-RPC error -32601.
- Tools: `start_session` (`title`, `prompt`, `asked_by_user`, optional `model`), only for `.parent`; `family` (optional `wake`), for both. The descriptions carry the rules of the spec's "Starting" and "Steering and waking".
- `tools/call` emits `.familyRequested` with the CLI's request id and `claudecode/toolUseId`; `answer(_:with:)` replies. `control_cancel_request` and `notifications/cancelled` for an open call emit `.familyRequestWithdrawn`. Closing the session drops open calls.
- Neither tool brings up Claude Code's own permission card, in every mode but plan, where it may refuse.
- `--replay-user-messages` for every session with a purpose of `session`; `--name` when the request has a name. A message with `isFromUser` false opens an agent turn in the mapper.
- `ClaudeWireDrift` knows the new names. Free check: the tools' server is connected at startup. Live checks as in the spec.

## Task 3: The sidebar (ClaudeEngine files, ShuttleCore listing, ShuttleUI sidebar)

**Files:** create `ClaudeEngine/History/ClaudeDesktopSessions.swift`; modify `ClaudeEngine.swift` (`companionRecords()`), `ShuttleCore/Workspace/WorkspaceListing.swift`, `Workspace.swift` (`rebuildSessions`, state), `ShuttleUI/Sidebar/*`; tests in all three.

- `ClaudeDesktopSessions(root:)`: records by file, kept by date and size; `records() -> CompanionRecords` and `sessionID(forLocal:) -> (id: String, title: String)?`. A file is scanned for `"spawnedFrom"`, `"cliSessionId"`, `"sessionId"`, `"title"`, `"lastFocusedAt"` without decoding the rest where that is measurably cheaper.
- `Workspace` asks for the records beside each listing, one reading at a time per engine, and rebuilds only when the links changed.
- `rebuildSessions` sets `SidebarSession.parent` to the top of the chain within the same project's list; cycles and missing parents give none. Shuttle's own `links` win. Families are placed by their newest date.
- Fold, limits, status of a closed parent, chevron, opening on selection, and `FolderOrder` row counts as in the spec's "The sidebar". Open parents are kept in user defaults, as open folders are.

## Task 4: The thread (ShuttleUI, and "New" in ShuttleCore)

**Files:** modify `SessionLineView.swift`, `SubSessionCard.swift`, `ThreadRows.swift`, `ThreadView.swift`, `ApprovalView.swift`, `ApprovalChoices.swift`, `Shuttle/Views/MainWindow.swift`; create `Thread/NewDivider.swift`, `ShuttleCore/Workspace/WorkspaceNews.swift`; tests in both.

- `SessionLineView(line:isLinked:onOpen:onContinue:)` with an arrow that opens the text in place as Markdown. The name is a link when `Workspace.session(withAgentID:near:)` or a name match in the family finds a session.
- `ThreadRow.new` before the row of `model.newItemID`: a still wavy line in the folder's thread color with "New".
- `WorkspaceNews`: `seenAt`, `newSince`, the later of Shuttle's time and `CompanionRecords.seenAt`; sets and clears `newItemID` on opening, leaving, coming back to front, and sending.
- The card follows `PlanCard`: header, title, brief as Markdown, model if named, "Start" (1, Return), "Not now" (2, Esc) with an optional note.

## Task 5: Starting, waking, reports and the brake (ShuttleCore)

**Files:** create `ShuttleCore/Workspace/WorkspaceFamily.swift`, `FamilyBrake.swift`, `FamilyReports.swift`; modify `Workspace.swift` (`observe`, idle shutdown, delete, quit, save), `WorkspaceStatus.swift`; tests in `ShuttleCoreTests`.

- Roles: `.parent` for a session with a folder and no parent whose engine `hasSubSessions`; `.child` for one Shuttle started; the desktop app's sub-sessions get `.child`, side chats `.parent`.
- Start, card, refusals, names, waking, reports, the brake, sleeping and notifications as in the spec's "Starting", "Steering and waking" and "Hearing back".

## Task 6: Whole

- Merge, whole suite, `scripts/check-clis.sh`, then `--live` for the new checks, Codex review, a real family in Shuttle Dev in the VM, notes in `docs/notes/implementation-notes.md`.

## Status

Built on 2026-12-25, all tasks. Three full Codex reviews and a Claude review of the last fixes; tried with real Claude in Shuttle Dev in the VM.

Open:
- A held message can't be let in from Shuttle yet; the line says to match the permission modes.
- The sidebar's idle cost in the running app isn't measured. A repeat reading of the desktop app's 1,188 files takes about 2 ms.
- The live Codex tests haven't run on this version: the plan's limit was reached.
