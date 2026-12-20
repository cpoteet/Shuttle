# Implementation notes

Explanations that are too long for a code comment. Code points here with one line, for example
`// See docs/notes/implementation-notes.md#stdin-ordering`. One heading per concept.

## One process per session

`ClaudeEngine` runs one long-lived `claude` process per session: print mode (`-p`) with stream-json in and out, so
one process takes many messages on stdin and reports every event on stdout. A `result` line ends a turn, not the
session. Stdin stays open and stdout is read until the process exits, so background-task events, and the turn the CLI
starts on its own after a task finishes, are never lost.

A new session gets a lowercase UUID as its id (the CLI's own ids are lowercase). An empty resume id counts as none,
and any empty option counts as unset, because `--model ""` would make the CLI fail.

## Event ordering

`ClaudeLiveSession` reads stdout and stderr on one thread each, with blocking reads, so the chunks of one pipe stay
strictly in order. Those threads and the termination handler only post raw items (a chunk, an EOF, the exit) into one
`AsyncStream`. A single pump task reads that stream and hands each item to the actor in order, so lines are decoded
and events yielded in the order the bytes arrived. The pump holds the session weakly, so a session dropped without
`close()` can still deinit; its deinit terminates a process that is still running.

`send` yields its own events synchronously on the actor, between pump steps. Each reader thread keeps its file handle
alive until it has finished reading.

## Stdin ordering

Writes to the CLI's stdin run on `StdinWriter`'s serial queue, off the actor. A write blocks while the pipe is full;
running it on that queue keeps the actor free, so `close()` can still stop the CLI. Stopping the CLI fails the blocked
write with EPIPE, and the queue drains.

`send` emits the user's turn start before it queues the write, so output caused by that message can never be mapped
first. The write is queued from the actor, so it is always ahead of any later close of stdin. Closing stdin is queued
behind every pending write and never waited on, so a write blocked on a full pipe can't stall a close.

A write that fails with EPIPE means the CLI is gone, so `send` reports that the session is not running. Any other
write error keeps its own text.

## Control requests

`ClaudeLiveSession.perform` sends a `control_request` with the id `shuttle-<n>`, counting from 1 per session, and
waits for the `control_response` with that id. The request is written through the same `StdinWriter` queue as user
messages, so controls and messages reach the CLI in the order they were made. The CLI takes a control mid-turn, so it
is sent at once.

The waiter is stored, and its timer started, in the same actor step that queues the write, so a reply can never
arrive before its waiter. A waiter is settled exactly once, by whichever comes first:

- the reply: `success` returns (a missing `response` counts as success with no payload), `error` throws
  `controlRejected` with the CLI's text;
- `controlTimeout` (30 s) passing: `controlTimedOut`;
- a failed write: the same error `send` would give;
- `close()` starting, or the session ending: `sessionNotRunning`.

Settling removes the waiter, so a reply that comes later, or one whose id was never sent, is ignored. A `perform`
during `close()` or after the end throws `sessionNotRunning` at once.

`perform` and `undoFiles` share this path: the waiter resumes with the reply's `response` payload, which `perform`
drops and `undoFiles` decodes. A waiter for `rewind_files` has no `SessionControl`, so its reply yields no event.

The pump routes `control_response` lines to the waiters before the event mapper, in both the line loop and the final
partial-line flush. The event a successful change causes (`modelChanged`, `effortChanged`, `permissionModeChanged`) is
yielded in that same pump step, before the waiter resumes, so it keeps its place among the stdout events and always
comes before `.ended`. The model and mode come from the reply when it names them as strings, else the requested
values. `interrupt` and `stop_task` replies yield nothing: a task row changes only through the CLI's own task events.

## SIGPIPE is ignored

Writing to a child that has exited must throw, not kill the app, so the app ignores SIGPIPE before it starts the
first session. `Process` resets signal dispositions in the child, so the CLI and the commands it runs keep the
default.

## Ending a session

The session ends once the process has exited and both pipes have reached EOF. If a grandchild still holds a pipe
open, it ends `drainAfterExit` after the exit instead. Output written after the exit by such a child still arrives
before the end.

Ending runs once, in `finishSession`, the only place that yields `.ended`. It flushes the last partial line, then
yields `.failure` with the stderr text when the exit was non-zero, stderr has text, and the session itself did not
signal the process (neither `close()` nor `terminateNow()`). Then it yields `.ended(exitCode:)` and finishes
`events`. Stderr keeps only its last 4096 bytes.

A process killed by a signal reports `128 + signal` as its exit code. The code `-1` means no exit was ever seen, which
only happens when the session was ended without one (see Closing a session); it is never the code of a real exit.

## Closing a session

`close()` stops the CLI in steps, each waiting for the session to end:

1. Close stdin and wait `closeGrace` (5 s) for the CLI to exit on its own.
2. Send SIGTERM and wait `killGrace` (2 s).
3. Send SIGKILL and wait for the exit plus `drainAfterExit` for the pipes, with 5 s to spare.
4. If it still has not ended (which should not happen), end the session anyway, as the `LiveSession` contract
   requires, with the failure "Claude did not exit after being stopped."

An exit caused by the SIGTERM or SIGKILL from `close()` is not a failure. An exit that the CLI makes on its own,
including one after a plain stdin close or one seen before `close()` began, is reported as usual. A second `close()`
waits for the first.

## LiveSession close contract

`LiveSession.close()` must, before it returns, have yielded the session's final events (outcomes of tasks that
finished meanwhile, then `.ended`) and finished `events`. The caller reads the remaining buffered events after it
returns, for a bounded time (`SessionController`'s `drainTimeout`). `close()` is also called when the session already
ended on its own; then it returns once `events` has finished.

`events` always ends with `.ended(exitCode:)` and then finishes.

## Process group on quit

`terminateNow()` is the last-resort stop for when the app quits and cannot wait for `close()`. It is synchronous,
safe from any thread and best effort: it asks the session's process, and the commands it started, to stop now, and
does not wait for the exit. The session still ends through `events` as usual, and that exit is not reported as a
failure. It does nothing once the process has exited.

`ClaudeLiveSession` sends SIGTERM to the CLI's process group. `Process` starts the child as the leader of a new
process group, so the signal reaches the CLI and any children still in that group. If the CLI ever did not lead a
group, only the CLI would be signalled. The real CLI runs background commands in their own process groups and stops
them itself on SIGTERM (seen in live runs). Nothing is sent once the exit has been seen, because the pid may then
belong to another process.

## Quitting the app

`AppDelegate.applicationWillTerminate` calls `Workspace.terminateAllNow()`, which calls `terminateNow()` on every
controller the workspace holds. Closing the window closes no session, and a quit does not wait for a close, so a CLI
left running (with any command it started) would outlive the app. Only a normal quit runs this: a force quit, a kill
signal sent to the app, or a crash still leaves the CLI running.

The workspace keeps every controller it started until its session has ended (see [Workspace](#workspace)), so each
one that may still have a process is reachable at quit. A controller dropped by a delete or a project removal stays
reachable until its close has finished; an unstarted history controller it drops has no process to stop.

`SessionController.terminateNow()` works in every phase, including while `close()` is still waiting for the process
to exit; it keeps the session the open returned for that. A session still opening is stopped as soon as its open
returns. It does not update the model.

## Session controller lifecycle

A `SessionController` goes idle, opening, open, closed.

- `start()` acts only when idle. A failed open goes back to idle, so `start()` can be tried again; the messages
  queued while opening stay in the thread and stay queued (see [Send order](#send-order)).
- A send while idle records the message, queues it and starts the session, as a send while opening does; it is
  delivered once the session is open. `canSend` is true from creation until the controller closes or its session
  ends, so an idle controller (a session shown from history, or one whose open failed) takes a send. A send after
  `close()` is recorded and shows "No live session to send to."
- `beginStart()` is the synchronous part of `start()`: once it returns the controller is opening, so a session the
  workspace just started never reads as idle. `startOrWaitForOpen()` starts an idle controller or waits for the open
  in flight; a send while idle goes through it, and so does `planUndo` (which first refuses while a message is
  unsent, so an undo never delivers it). `hasUnsentMessages` is true while messages wait in that queue.
- `onTurnEnded` fires whenever the model's running turn stops running: a turn's end, the session's end, or the
  stream's close-out. The workspace uses it to refresh the session list.
- `loadHistory()` acts only on an idle controller with an empty thread and a `resumeSessionID`. It sets the model's
  `sessionID` and loads the engine's history, which starts no process; when a send later resumes the session, its
  `sessionStarted` keeps the loaded items. A failed read shows its message. History that arrives after a send
  started the session is dropped, since it would land below the live thread.
- `mayHaveProcess` is true while opening, while open and the session has not ended, and while a close is still
  waiting for its work; the workspace refuses to delete a session while it is.
- The event loop holds the controller weakly. If the controller is released while its session still runs, the loop
  applies whatever the coalescer still holds and then every event as it comes (no flush timer survives the
  controller), so the session's end, or the stream's, still brings the model to rest: no turn left running, not
  live, `canSend` false.
- `close()` is final from any state: closing an idle controller means a later `start()` does nothing. Every `close()`
  call returns only when the whole close has finished; a second call waits for the same work.
- If `close()` runs while an open is in flight, that close owns the opened session: it waits for the open and closes
  what it returns. No event loop ever ran for it, so the model never saw that session.
- Closing an open session waits for the session's own `close()`, then up to `drainTimeout` for the remaining events
  to reach the model. If the event loop has not finished by then it is cancelled, and `close()` still waits for it to
  finish, so its closing work on the model is done when `close()` returns.

## Stream coalescing

Streamed text and thinking arrive as many events for one row, each carrying the row's whole text so far, so
applying every one would redraw the thread dozens of times a second. `StreamCoalescer` holds `.assistantText` and
`.thinking` events, keyed by kind and id (a text and a thinking row may share an id). A held event for the same row
replaces the earlier one where it stands, so rows keep the order they first appeared in. Any other event releases
everything held, in order, and then itself, so a row's last text always lands before the tool call, turn end or
session end that follows it.

`SessionController` applies whatever `add` returns. While something stays held it schedules one `flush()` after
`flushInterval` (50 ms); later held events do not push that flush back, so a steady stream still paints every
interval. When nothing is held any more the scheduled flush is cancelled. When the event stream finishes, held
events are applied before the stream-end close-out, so the last text joins its turn. `send` applies held events
before it records the user message, so a reply row whose first text is still held cannot land below a message sent
mid-stream. Only how often the view updates changes; every event still reaches the model in order.

## Send order

A message sent while the session is opening is recorded in the thread, queued, and delivered in order once it is
open. The queued messages are put on the delivery chain in the same main-actor step that opens the session, so any
later send chains after them; delivery itself is asynchronous. Every delivery waits for the one before it, so
messages reach the session in the order they were sent.

When an open fails, the queued messages stay queued. The next send records its message and opens again, and when
that open succeeds every queued message is delivered first, in order, so the thread never shows as sent a message
the agent did not get. Until a message has been delivered, the open failure stays shown: sends while idle or
opening after a failure keep `lastError`, and the first successful delivery clears it if it is still that
failure's message. An open that succeeds with nothing queued (an undo starting the session) clears it at once.

A rewind (see [Undo](#undo)) joins the same chain: a message sent while it is in flight is recorded at once and
delivered when the rewind has its answer, so the agent never gets a message whose turn the rewind could touch.

## Sends after the session ended

After the session has ended, a send is recorded in the thread but not delivered. An error that already explains the
end (a crash's message or exit code) stays; otherwise the error says "The session has ended." The same applies to a
send that was pending when the session ended and fails afterwards: the CLI's own error stays, not the failed write's.
A send that fails because the user closed the session meanwhile shows no error.

Controls (interrupt, model, effort, mode, stop task) and approval replies follow the same rule when they fail after
the end or the user's close. While the session is not open, or after it ended, they do nothing and show no error. A
reply to a request the agent withdrew or already settled (`ApprovalNotPending`) shows no error either; its card is
removed before the reply is sent.

## User close is not an error

The controller tells the model that the user asked to close before it awaits the session's close, so the exit that
close causes is not shown as an error. After that, a non-zero `.ended` sets no generic "exited with code" message, but
a `.failure` event still sets `lastError`.

If the event stream finishes without an `.ended` event, the model closes out the session as for `.ended`, without
inventing an exit code. A close the user asked for is not an error; any other such end shows "The agent stopped
unexpectedly." unless an error is already shown.

Closing out a session stops every running task row (`.stopped`, with an end date if it had none), ends the turn
(the open `TurnRecord` keeps `outcome == nil`, see [Turns in the model](#turns-in-the-model)), marks the session not
live and ended (`hasEnded`), and clears pending approvals, queued message ids and stopping task ids. Finished rows are
left alone.

## Running-tasks list ends only listed rows

`runningTasks` carries the complete set of listed tasks running now, so an engine must never send a partial list. A
running row that appeared in an earlier list and is absent from this one has ended, with its outcome unknown
(`.ended`).

The model remembers every task id that has ever appeared in a list. Only those rows can end by being absent from a
later list. A task that is never listed, such as a foreground subagent or command, ends only from its own
`taskUpdated`/`taskFinished` events or when the session ends. Finished rows never change because of a list.

## Task status precedence

- `.running` never replaces a status that is not running.
- `.ended` (finished, outcome unknown) replaces only `.running`.
- A reported outcome (completed, failed, stopped) replaces anything.
- A rejected change keeps the row's `endedAt` unless it has none yet.
- When a task finishes without an end date, the model uses its own clock (`now`, fixed in tests).
- An event for a task the model has not seen creates a running row of kind `.other`.
- A kind of `.other` can mean the task type was unreadable, so it never replaces a known kind; a known kind replaces
  `.other`. A snapshot without a tool call id or start date does not erase the ones already known.

## Turn tracking

`ClaudeEventMapper` tracks whether a turn is open. A send, an assistant line and a `command_lifecycle` `started` line
for a message Shuttle sent open a turn; tool results, task, status and prompt lines do not. A turn opened by a send or
a `started` line is credited to the user, one opened by an assistant line to the agent.

Every user line carries a lowercase `uuid`, and the CLI reports each one's progress in `command_lifecycle` lines
(`queued`, `started`, `completed`, and `cancelled` after an interrupt, which counts as completed). Lines for ids
Shuttle did not send are ignored. A message written while a turn is open is queued by the CLI. Whether it joins the
running turn or gets its own `result` can't be predicted (spike Q3): during a tool call it joins, so both messages
finish under one `result`; during a reply with no tools it waits, and its `started` line after the `result` opens a
new user turn. So the "queued" state follows `command_lifecycle`, never a count of `result`s.

A user line with `isReplay: true` (the CLI echoing a local command such as `set_model`) is not a user message: it
produces nothing and opens no turn.

Every `result` line closes the turn, whatever its fields hold, with one outcome:

- `is_error` false: completed.
- `is_error` true, and an interrupt was sent while the turn was open or `terminal_reason` begins with `aborted`
  (`aborted_tools`, `aborted_streaming`): interrupted, shown as "Stopped" and not as an error.
- Otherwise failed, with the `result` text when there is one, else the `errors` joined by newlines (entries beginning
  `[ede_diagnostic]` are not for people and are dropped), else a sentence naming the error subtype (`success` is
  never named). The model shows that message as `lastError`.

An interrupt noted while no turn is open is ignored, and every `result` clears the note.

## Approvals

Shuttle always launches the CLI with `--permission-prompt-tool stdio`, whatever the permission mode. Without it the
CLI denies every prompt at once (spike Q1, Q5), and `AskUserQuestion`, `EnterPlanMode` and `ExitPlanMode` are not
offered at all.

A prompt arrives as a `can_use_tool` control request. `AskUserQuestion` becomes a question card, `ExitPlanMode` a
plan card (each falls back to a tool card if its input can't be read), and any other tool a tool card. The mapper
keeps each pending request's `input` and its `addRules` suggestions by request id, and drops the entry when the reply
is built or the CLI withdraws the request with `control_cancel_request`. So a reply is built at most once, and an
answer to a withdrawn request writes nothing: `respond` throws `ApprovalNotPending`.

Replies:

- Allow: `behavior` `allow` with `updatedInput` set to the input as received.
- Allow for the session: the same, plus `updatedPermissions` holding each `addRules` suggestion with its
  `destination` changed to `session`. Other suggestion types (`setMode`, `addDirectories`) are never sent, and the
  CLI's `permission_suggestions` are never passed back unchanged: echoing them once wrote
  `.claude/settings.local.json` at the git root and switched the session's mode. With no `addRules` suggestion the
  card does not offer this, and a reply sends no `updatedPermissions`.
- Deny: `behavior` `deny` with the message, which Claude reads as the tool result.
- Answers: allow, with `answers` added to the input, mapping each question to its chosen labels joined by `", "`
  (spike Q10).

After a plan is approved, the CLI reports the new mode in a `system/status` line, so the reply itself changes no mode.
The first `init` line's `permissionMode`, and every `status` line that names one, report the session's mode.

## CLI feature variables

`ClaudeEngine.open` sets `CLAUDE_CODE_ENABLE_SDK_FILE_CHECKPOINTING=1` (file checkpoints, for rewinding files) and
`CLAUDE_CODE_ENABLE_TODO_TOOLS=1` (Claude's task checklist tools) in the CLI's environment. Both are off under `-p`
otherwise (spike Q2, Q8). `extraEnvironment` still wins over them.

## Turns in the model

`SessionModel` keeps one `TurnRecord` per `.turnStarted`, with ids `turn-1`, `turn-2`, … in order. The model tracks
the open turn itself rather than reading it from the records. Every item the reducer appends while a turn is open
joins that turn's `itemIDs`, notices included: a permission denial, the compaction notice, and the "Stopped" notice an
interrupted turn's `.turnFinished` adds, which is appended before the turn closes. An item replaced in place (same
row id) stays where it is and is not listed twice. User items never join a turn; the turn points at its message
through `userMessageID` instead. Items appended while no turn is open belong to none.

`userMessageID` is set by the first `.userMessage(id, .started)` of a turn the user started. A message that joins a
turn the agent started (after a background task, say) leaves it nil: the turn's earlier edits came before that
message, so undoing "to before the message" would leave them in place while the card lists them. For a turn with a
nil `userMessageID`, Undo rewinds to the nearest earlier turn that has one instead (see [Undo](#undo)).

A turn's `outcome` and `durationMs` are nil while it runs. When the session ends, or a history load finishes, with a
turn still open, that turn stops being open but keeps `outcome == nil`; nothing runs any more (`isTurnRunning` is
false), so views must read "running" from `isTurnRunning` together with the turn being the last one, not from a nil
outcome alone.

## Loading history into the model

`loadHistory(_:)` runs on a fresh model before any live event. It records each user message without clearing
`lastError` and applies each event through the same reducer as live events, so history and live threads build the
same items and turns. Afterwards the model is at rest: no turn is open or running, the session is neither live nor
ended, pending approvals, queued messages and stopping ids are cleared, and `stats` is zero (history carries no
reliable usage). A task still running is set to `.ended` without an end date, since when it ended is unknown.
`sessionID` keeps the value the caller seeded, even if the entries carried a `sessionStarted`.

**Item index.** A long session has tens of thousands of items, and every tool result, streamed text and permission
notice looks its row up by id. The model keeps a dictionary from row id to index in `items`, filled on every append
(the first item with an id keeps it, as a front-to-back search would). Items are only appended or replaced in place,
never removed or reordered, and `items` is `private(set)`, so the indexes stay valid. `items(of:)` maps a turn's
`itemIDs` through it, so `changedFiles(of:)` and `markUndone(from:)` cost the turn's size, not the thread's. Loading
18,200 rows (6,000 tool calls with results) took 34.7 s in a debug build with linear searches and takes about 35 ms
with the index (`SessionModelTests.longHistoryLoadsQuickly`).

## Thread rows

`ThreadRows.build` turns the model into rows in one pass: it maps item ids to turns once, decides per turn what each
item becomes, then walks `items` in order, so a user message shows where it is, also between a turn's items. Thinking or
assistant text that is empty or only whitespace never shows in any density, not even inside a `.work` row. Notices
always show. In Full every other item shows as itself. In Summary and Answers only a turn's answer is its last assistant
text; while the turn runs (the last turn, `isTurnRunning`, no outcome) it is that text only when nothing but notices
followed it, so a text a tool followed folds as the work grows. Failed or denied tools always show. Question and plan
tools always show: they are conversation, not work. Everything else folds in Summary and hides in Answers only. A turn has
at most one `.work` row (`work-<turn id>`), placed where its first folded item was, holding every folded item, also work
after the answer (an interrupted turn); a turn with nothing to fold has none. Its `WorkSummary` counts only the folded
items, as Clarc's did, so `failures` is zero there, and carries the turn's duration. A turn whose items carry file
changes ends with `.changedFiles` after its last item, in every density and also while it runs. The `.work` row carries the
turn's `startedAt` and the card whether the turn ran a `.command` tool, so views need no lookups in the model. While a
turn runs, the work line names the tool still waiting for its result, else the last one; a tool whose summary is its
`filePath` shows that path relative to the session folder (`FilePaths.display`, as the changed-files card does).

## Following the thread

`ThreadView` follows the bottom of the thread while the reader is there. A reader is following until they scroll:
`ScrollFollow` re-decides the flag only on a geometry change that leaves both the content height and the viewport
height as they were, which is a scroll, to "within 120 pt of the bottom". Content growth and a viewport resize (a
shorter window, a taller message box) keep the flag, and while following they scroll back to the bottom; growth alone
never turns following off, however much text arrives between two scrolls. `ScrollTrigger` changes with the row count,
the last row, the item count, the running turn's tool results (a second file in an existing card, a result in Full)
and its total text length (text streaming above a changed-files card), the running state, the error and the end. Each change requests a scroll
50 ms later through `ScrollThrottle`: a pending scroll is never postponed, so a stream at the coalescer's 50 ms pace
still scrolls. The anchors are explicit: bottom for the initial offset, top for alignment (a short thread starts at
the top) and top for size changes, so content growing below never moves a reader who scrolled up. Only the running
turn's last item streams (`RunningTurn.streamingItemID`) when it is text or thinking; earlier text renders settled.

## Reading the CLI's session history

The CLI writes each session to `<projectsRoot>/<directory>/<session id>.jsonl` (spike Q11). `ClaudeEngine` takes
`projectsRoot` (default `~/.claude/projects`) so tests use temp folders and never the real one.

**Which directories belong to a folder.** The CLI names the directory after the folder's path; the spike saw `/`,
`.` and spaces become `-` and one name with a `.<suffix>`. Shuttle's candidate name is a guess beyond that: every
UTF-16 unit of the NFC path that is not an ASCII letter or digit becomes `-` (`/tmp/a b.c` → `-tmp-a-b-c`), as a
JavaScript `[^a-zA-Z0-9]` replace would do. The name is lossy (`/tmp/a/b/c` gives the same name), so a name only
nominates. Each `.jsonl` records its folder as the `cwd` of its first line that has one (read from its first 100
lines). A directory counts when it is named `<candidate>` or `<candidate>.<suffix>` and at least one of its files
records the folder. When no named directory counts, every directory under the root gets the same test, which finds
folders whose name the CLI formed differently from the guess (other characters, a shortened long path). Two folders
with the same name can share a directory, so within a counted directory only the files that record the folder are
its sessions; a file with no `cwd` yet (its first lines still being written) counts for every folder its directory
counts for. A file's `cwd` is cached by its modification date and size, and a directory's set of `cwd`s by the
directory's modification date (a new session file changes it); neither is cached while a file has no `cwd`, so it is
looked at again. Several directories may count, and their sessions merge; a session id found in more than one is
listed once, from its newest file. History and delete look an id up among the same files, so one folder can never
load or delete another folder's session.

**Listing.** Only top-level `<uuid>.jsonl` files are sessions (subagent transcripts live in `<id>/subagents/`).
`updatedAt` is the file's modification date. The title is the last `custom-title` line's `customTitle` (set by
`rename_session`), else the last `ai-title`'s `aiTitle`, else the first line of the first user message the thread
would show (80 characters), else "New session". Titles come from the first 400 lines and the last 64 KB only, and are
cached by the file's modification date and size.

**Loading.** Each line is decoded on its own; one that does not parse (a last line still being written, an unknown
shape) is skipped. Lines marked `isSidechain` or `isMeta` are skipped. A user line's text is its string content, or
its text blocks joined (Shuttle sends text blocks, and the CLI may record them that way). Then:

- `isCompactSummary`, and text starting `<local-command-`, `<system-reminder>` or `<artifact-`: skipped. The live
  thread shows none of them either.
- Text starting `[Request interrupted by user`: not a message; it marks the open turn interrupted, so the turn ends
  with outcome interrupted and the model adds the "Stopped" notice, as live does.
- `<task-notification>…`: opens an agent turn (the CLI's own follow-up).
- `<command-name>/x</command-name>` (with optional `<command-args>`): a user message `/x args`.
- Anything else: `.turnStarted(.user)`, the user message with the line's `uuid` as its id (the id Shuttle sent), and
  `.userMessage(id, .started)`, so the turn records its message as a live one does.
- `system/compact_boundary`: `.compacted`, held until it has a place. The CLI writes the boundary before the
  `/compact` command line, so the notice is emitted as soon as the next turn has started (after its user message,
  which is where live puts it), before the next row of the open turn if one comes first (a compaction during a
  turn), or at the end of the file. Live, the mapper maps the same line to `.compacted` inside the `/compact` turn,
  after the sent message. System lines never reach the mapper in history, so the notice comes once.
- `system/local_command`: its `<local-command-stdout>` text as an assistant row, id `local-command-<n>`, which never
  matches the mapper's ids.
- Assistant lines and tool-result user lines go through a `ClaudeEventMapper`, so history and live give the same rows,
  ids, tool calls and file changes. The history file names two fields differently, `toolUseResult` and
  `thinkingDurationMs`, and the wire decoder reads both names.

History has no `result` lines, so the reader owns turns: it keeps only the mapper's row events (text, thinking, tool
call, tool result) and drops its turn events. A turn ends at the next turn start or at the end of the file with
`.turnFinished`: zero tokens, outcome completed (interrupted when marked), and a duration from the turn's first
line's `timestamp` to the last line of its own conversation before the next turn: an assistant line, a tool result,
an interruption marker or a command's output (`system/local_command`, `<local-command-stdout>`). Meta, sidechain,
compaction, title and other bookkeeping lines never count: the CLI writes some of them seconds after the turn. Lines
are not always written in time order, so a negative duration becomes zero. A row arriving with no turn open opens an
agent turn. The reader never emits `.sessionStarted`, so loading history never clears `lastError`.

Head reads (`JSONLines.forEachLine`) stay linear in the bytes read: real history files have lines of several MB
within their first 400 lines. Each chunk is searched only from where the last search stopped, and read lines are
dropped from the buffer only once they fill half of it.

## Deleting a session

`deleteSession` moves the `<id>/` folder beside the session's `<id>.jsonl`, if there is one, and then the `.jsonl`
to the Trash (`FileManager.trashItem`; tests inject a move into a temp folder). Folder first: if a move fails, the
session is either whole or only its folder is gone, never a session file deleted with its folder left behind; a
failure on the folder leaves the session fully listed. Nothing else in the directory is touched. The id
must parse as a UUID before any path is built, so it can't name another file; an id with no file throws
`sessionNotFound`. If the id has a file in more than one of the folder's directories, each is trashed.

## Workspace

`Workspace` owns the projects, the sidebar's session list, title overrides, the selection, and every controller the
app has made. `<storage>/workspace.json` holds the projects, title overrides by session id, the selection and, by
session id, the user message ids whose replies were undone, written atomically after each change. A file that cannot be read or decoded is renamed `workspace.json.unreadable`
(replacing an older one) and the workspace starts empty; a missing file just starts empty. A saved selection whose
project or engine is gone is dropped on load, and removing a project clears a selection in it. A restored
selection is checked once more against the first listing of its project: if the engine does not list it and no live
controller holds it (a new session that never sent a message before the app quit), the selection is cleared.

**Listing.** `refresh()` asks every engine for each project's sessions and keeps them. The list is rebuilt from that
cache, the overrides and the live controllers, so `newSession`, `rename` and `removeProject` show at once without a
refresh. A session's title is its override, else the engine's title; renaming to an empty or blank title removes
the override. A controller the workspace started whose session the engine does not list yet appears as "New
session" (or its override), dated when it was created; once the engine lists it, the engine's entry replaces it.
Each project's list is newest first. When any hosted controller's turn stops running (`onTurnEnded`), the workspace
refreshes, so a session that finished in the background gets its saved title and time. Projects are matched by standardized path, so adding a folder twice returns
the first project. A row's id is its whole `SessionRef`, not the session id: a session file with no recorded folder in a
shared directory is listed under two projects, and a bare session id would give two rows of one `List` the same id.

**Saved history.** `hasSavedHistory` is false for a session the engine's last listing lacks and whose controller holds
no message yet (a new session before its first send), so the delete confirmation says "It has no saved history."
instead of "Its history moves to the Trash." A session with a message is treated as saved even before a refresh
lists it, since the delete asks the engine afresh.

**Controllers.** Keyed by engine and session id, not by project: a session file with no recorded folder in a shared
directory can be listed under two projects, and one session must never run in two processes. A controller still
runs only in the folder of the project it was made for. When the ref asks for another project's folder, an unused
history controller (idle, nothing unsent) is closed and replaced by one for that folder; a controller that started,
or holds unsent messages, stays, and the other project gets a closed, read-only controller with the history and
"This session is open in <project>. Continue it there." Delete and busy checks stay by session id. `newSession` passes a fresh
lowercase UUID as `newSessionID` (history matches ids by exact string), and the permission mode the app chose, and
starts the controller synchronously.
`controller(for:)` returns the existing controller, after its history load if one is in flight, or makes one with
`resumeSessionID` and loads its history; nothing starts until a send (or an undo). A history controller that never
started is closed and dropped when the selection moves away from it or its project is removed, so a view still
holding it cannot start a process the workspace does not know; selecting it again loads it again. One whose open
failed while it holds unsent messages is kept (it is not unused): the messages and the error stay until a send
delivers them or the session is deleted. An open failure with nothing unsent (an undo's) is not kept; it was shown in
the card. A started
controller stays, and `terminateAllNow()` reaches it, until its session has ended and the engine lists the session:
then `controller(for:)` closes it and returns a fresh history controller, so the thread can be resumed instead of
answering "The session has ended." A session that ended before anything was saved keeps its ended controller.
A ref whose project or engine is gone gets a controller whose open, history and delete fail with "This session's
project or agent is not available."

**Running.** `isRunning` (the sidebar's dot) is true while the controller's model has a running turn or a running
task. A controller is busy while it is running, an approval waits, the CLI holds a queued message, an undo's rewind
is in flight, or a message it sent is still unanswered. A message is unanswered from `send` (also while the session
opens, or after a failed open) until the model sees a delivery state for its id or any turn start; the session's
end, its event stream finishing and a close clear them all. Unanswered messages count only while a process may
exist, so a session whose open failed is not held busy. Without this, a message already written to the CLI would
not count until its echo came back through the event stream, and a close in that gap could leave the CLI running a
turn nobody sees. `canDelete` and `canRemoveProject` are false while a controller they would close is busy, so the
sidebar can refuse before asking; `canDelete` is also false while a delete of that id runs, which `isDeleting`
reports so the sidebar shows "Deleting…" instead of a refusal.

**Remove project.** Refused with `SessionIsRunning` while a controller made for that project is busy. Otherwise
those controllers are dropped and their closes begun, the project, its listing and a selection in it go at once (so
nothing can start a session in it meanwhile), and the call returns when the closes have finished. A started session
that sat idle no longer keeps its process unlisted until quit.

**Delete.** Refused with `SessionIsRunning`, before anything changes, if any controller for that session id, under
any project, is busy, or if a delete of that id is already in progress. Otherwise the session's controllers are
dropped and closed first, and the delete waits for those closes, so a session started in this launch and now idle
can be deleted. While a delete runs, its session id is marked across the workspace: `controller(for:)` returns a
closed controller that is not kept, so a send to it opens nothing (it shows "No live session to send to."), and the
delete checks again for a process (see [Session controller lifecycle](#session-controller-lifecycle)) just before
the engine call. The engine moves its files to the Trash if it lists the session now (asked afresh, not from the
cache; a session that never saved a message has no files, and the engine would report it missing). Only then are its
override and a selection naming it cleared and the list refreshed. If the engine's delete throws, the list is
rebuilt, the override and selection stay, and the error is rethrown; the session can be loaded again from history.

**Refresh order.** Each project's fetch takes a generation number; a fetch that returns after a later one started
is dropped, so an older listing never brings back a session a newer one (or a delete) no longer has.

**Search.** Every whitespace-separated term must appear in the title (`localizedStandardContains`, so case and
diacritics are ignored); projects with no match are left out, and an empty query returns everything.

## Undo

Undo restores the files a reply changed through Claude Code's own file checkpoints (`rewind_files`, spike Q11). A
checkpoint is a point in time: rewinding to the user message that opened a reply restores every file changed since,
later replies' changes included. Chris's decision (2026-12-19): Undo is offered on any reply, and when later replies
or anyone else changed files since, a confirmation names them and Undo restores them too.

**Anchor.** An undo rewinds to the message of its anchor turn (`SessionModel.undoAnchor`): the turn itself when it
has a `userMessageID`, else the nearest earlier turn that has one. A reply the CLI started has no checkpoint of its
own (spike Q11; see [Turns in the model](#turns-in-the-model)), and the reply before it may have changed nothing ("run
the tests in the background and fix what fails": the follow-up does the edits), so rewinding to the message before
it is the only way to restore its files. That rewind also restores whatever the replies in between changed.

**Availability** (`SessionController.undoAvailability`), checked in this order: no button for a turn that changed no
files (`ChangedFiles`); `unsupported` when the engine lacks `canUndoFiles`; `undone` once undone; `noUndoPoint` when
no turn up to it has a `userMessageID`; `running` while any turn runs; `available` when the anchor is the turn
itself; else `availableFromEarlierReply`. Both available cases may plan and undo; the enum stays agent-neutral.

**Recorded hashes.** When a tool result with a file change arrives in an open turn, the controller hashes that file
with SHA-256, off the main actor, and keeps the task by turn id and path for this controller's life; a later result
for the same path in that turn replaces it. Hashing at the result, not at the turn's end, means an edit Chris makes
while the reply is still running counts as a change since, instead of being baked into the recorded hash.
`planUndo` awaits the tasks, so a plan made right after a result still sees them. The cost: a command in the same
reply that changes the file after the tool did (Bash after Edit) also reads as changed, so Undo asks. A session
loaded from history has no hashes.

**Plan.** `planUndo` refuses a turn that is in neither available case without asking the engine. It also refuses,
before opening anything, while another undo's rewind is in flight or while a message is unsent (queued while opening
or after a failed open): opening would deliver that message before Chris confirmed anything. Then it starts an idle
controller through `startOrWaitForOpen()` and asks for a preview (`rewind_files` with `dry_run`) at the anchor's
message. The plan keeps `turnID` (the card that asked, which keys the view's progress and errors) and `anchorTurnID`;
`undoesEarlierReply` is true when they differ. The plan's own files are those of every turn from the anchor through
`turnID` (just the turn itself when it is its own anchor), and its recorded hashes are those turns' hashes merged, a
later turn's winning for a path. `changedSince` is the preview's files that are not its own, in preview order, then
its own files whose current hash differs from the recorded one: for an anchored plan, the files changed after this
reply, not the earlier reply's own. A missing file, or an own file with no recorded hash, counts as changed. With no
recorded hashes at all the state is unknown (`isKnown` false) and `mustAsk` is true. The plan also keeps `contents`,
the hash of every file it names (preview and own) when it was made. A plan that undoes an earlier reply always asks. Otherwise `mustAsk` is true exactly when
`changedSince` is not empty. A preview that cannot undo, a failed open, or an ended session gives a plan with `error`
set and `isKnown` false.

**Undo** (Ruling T6a). The confirmation can stay open for a while, and in that time a reply may start and finish (a
background task reporting back) or Chris may edit a file. So `undo` refuses a plan with an error, then plans again:
a fresh preview and fresh hashes. If the fresh plan's `files`, `changedSince` or `anchorTurnID` differ from the
confirmed plan's, or the thread's turn count changed since the plan was made, nothing is rewound and `undo` returns
`.changed(fresh)` so the view asks again. The comparison includes `contents`, so a file that changes again while the
confirmation is open (already listed, now different again), or a later reply's file edited meanwhile, asks again
too. Otherwise it checks availability, the anchor and the rewind lock once more, with no await before the rewind,
and sends it. While the rewind awaits its answer it counts in `rewindsInFlight` (busy, so no delete; a second plan or
undo is refused) and sits on the delivery chain (see [Send order](#send-order)). On success (`.restored`) it marks
the anchor turn and every later turn with file changes undone, but only among the first `turnCount` turns
(`SessionModel.markUndone(from:before:)`): a turn the agent started while the rewind was in flight was not in the
confirmed plan and stays as it is. Later turns without changes stay as they are. A thrown error, or a reply with `canRewind` false, gives `.failed`,
sets `lastError` and marks nothing; after the session's end, the error that explains the end stays (see
[Sends after the session ended](#sends-after-the-session-ended)).

**In the thread.** `ThreadView` reads `undoAvailability` once per card per render and keeps one `UndoFlow` for the
whole thread, so only one plan or rewind is in flight at a time and every Undo button is disabled meanwhile; the state
outlives a card that scrolls out of the lazy stack. A plan with an error shows it in the card. A plan that must ask
opens a confirmation. A plan that undoes an earlier reply names every file the preview lists and adds "This also
restores files the reply before it changed."; then, when it is known, the files changed after this reply
(`changedSince`), or, when it is not, that Shuttle can't tell whether they changed since, and the later replies'
files when there are any. Otherwise, when the plan is not `isKnown`, it says Shuttle can't tell
whether this reply's own files changed (they may have changed unseen, so a list of them would be incomplete) and names
`changedSince`, the later replies' files, when there are any; when it is known, it names `changedSince`. A card whose
turn the agent started says so: with an anchor, that Undo also restores the reply before it; without one, that it
can't be undone. The card names the agent through
`SessionController.agentName`, the engine's display name, so ShuttleUI never names a CLI. `.changed(fresh)` always
asks again with the fresh plan, also when it would not have to ask on its own. `.failed` shows `lastError` in the card.

**After a relaunch.** History carries no undo marks, so the workspace keeps them: after a `.restored`,
`SessionController.onUndone` reports the user message id of every turn now undone, and the workspace adds them to
`workspace.json` under the session id. `loadHistory(undone:)` marks exactly the turns whose `userMessageID` is in
that set; it does not re-run `markUndone(from:)`, which would also mark replies made after the undo. A turn the agent
started has no message id, so after a relaunch it is not marked and offers Undo again from its anchor. Reading it as
undone because its anchor is undone would be wrong for a reply the agent made after that undo, which the same ids
cannot tell apart. The repeated Undo always asks and names the files, and a rewind to the same message restores only
what differs from the checkpoint. Deleting the session forgets its ids.

**Claude wire.** `{"subtype":"rewind_files","user_message_id":<lowercase uuid>}` plus `"dry_run":true` for a
preview; the real request carries no `dry_run` key. A preview reply `{canRewind, filesChanged, error}` maps to
`FileUndo`; the real reply `{canRewind:true, skippedLinks}` maps to `canUndo` with no files. A missing `canRewind`
counts as false for a preview and for a reply with no payload, so an odd reply never reads as restored. A control
error throws `controlRejected`. Only Edit and Write changes are checkpointed: a file only a command created or changed
is not restored (spike Q11). Paths are compared as the CLI wrote them.

## Message ids for split assistant lines

The CLI sends one content block per assistant line, several lines sharing one `message.id`. The mapper counts blocks
per message, so each block gets its own row id. A real id gives `<id>#<block>`, which always ends in `#` and digits.
A line without a `message.id` gets a synthetic key from a counter that is never reset, giving `<block>#anon-<n>`,
which never ends that way. Real and synthetic keys are separate cases, so the two can never share a count or produce
the same row id, and every id-less line gets an id no other line in the session has (the model updates rows by id).

Streamed blocks (`--include-partial-messages`) take their row from the same counter, so a streamed block and its
final `assistant` line make one row. `message_start` names the open message; each `content_block_start` takes the next
row of that message, whatever its type, and `StreamedBlocks` remembers the block's API index, type and row. Text and
thinking deltas grow that block's buffer and emit the whole text so far under the block's row id; empty deltas emit
nothing. The final line carries no API index, so each of its blocks takes the oldest unmatched streamed block of the
same type in its message and replaces the buffer with its own text; a block with no streamed counterpart (a message
with no id, history files) takes the next row as before. So the rows and ids are the same with or without
`stream_event` lines, and a stream cut by an interrupt ends with the aborted line's text. A thinking block always
makes a row, empty or not (the CLI's default `updates` display streams no thinking text); its duration comes from
the line's `thinking_duration_ms`. `result` clears the stream state with the counters.

## Lenient decoding

The wire decoder reads only the stream-json lines Shuttle uses. Unknown types and subtypes decode to nothing and are
ignored, and unknown fields are ignored. Fields and list elements that Shuttle can do without decode leniently, so one
odd value never drops a whole line:

- A field that is missing, null or of another type reads as nil.
- One bad element of an array or dictionary is skipped; the rest still decode.
- Task lines (`task_started`, `task_updated`, `task_notification`, and elements of `background_tasks_changed`)
  require only `task_id`.
- A `result` line always decodes: a field that cannot be read is nil (or zero usage), and `is_error` is true only when
  it reads as `true`.
- An assistant message whose `content` is not an array fails to decode, so it neither opens a turn nor shows
  anything. A real array, even an empty one, opens the turn.
- A user line's `content` is a plain string for some lines; only block arrays carry tool results.
- A rate-limit window without a readable utilization is skipped; the others still show.
- Timestamps are ISO-8601, with or without fractional seconds.

## A list with no readable task is skipped

A `background_tasks_changed` list that cannot be read (its `tasks` is not an array, or none of its elements decode)
produces no event. An empty list would end every running task. A real empty array stays empty and does end them.
Elements need only `task_id` for the same reason: a task dropped from the list would end its row.

## Subagent lines are skipped

A subagent's own `assistant`, `user` and `stream_event` lines come through the main stream, marked by a non-null
`parent_tool_use_id`. Shuttle skips them: they are not Claude's reply, and one arriving after `result` would open a
turn the CLI never started. A subagent's `message_start` would also take over the open streamed message, so its
`stream_event`s are dropped at decoding, before the mapper sees them. A later plan may show them nested.

## Foreground agent start time

A foreground agent's `task_started` has no `start_time`, and the agent never appears in `background_tasks_changed`,
so the line's `written_at` (when the CLI wrote it) is its only start. It is used when `start_time` is missing or
unreadable; a readable `start_time` wins. With it, elapsed time and duration can show.

## Finding the CLI

A Mac app launched from Finder inherits a minimal PATH without Homebrew, nvm or npm-global, so the CLI (a `node`
script) can fail to start. `CLILocator` builds the spawn PATH from the login shell's PATH, then well-known tool
folders, then the newest nvm-installed Node with a `node` binary, then the app's own PATH, without duplicates. The
logic is ported from Clarc's `ClaudeService` (`resolvedShellPath`, `findClaudeBinary`).

To find an executable it checks a still-executable earlier hit, then the candidate folders, then asks the login shell
(`whence -p`). Hits are cached; misses are not, so a CLI installed while the app runs is found on the next call.

## Reading values from the login shell

`LoginShell` runs a script in the user's interactive login shell (`/bin/zsh -ilc`), so the shell's init files (nvm,
asdf, Homebrew) have set up PATH. `CLILocator` wraps each command between two markers, so anything the init files
print on stdout cannot leak into the answer. A missing marker, an empty value or a failed run gives no answer.

A PATH built after the shell read failed is used but not cached, so a transient failure does not stick. Callers that
arrive while a read is in flight join it. When a read finishes, only that read may be cleared: a waiter that resumes
late must not drop a newer read that started after this one failed.

## Login shell timeouts

`LoginShell.run` finishes its caller exactly once, on the first of:

- The shell exited, and stdout reached EOF or `exitGrace` (200 ms) passed: its output, or `failed(status:)` for a
  non-zero status. A background child that inherited stdout can hold the pipe open long after the shell is gone,
  which is what `exitGrace` bounds. Tests lengthen it.
- `timeout` passed while the shell still runs: `timedOut` at once, without waiting for EOF or the exit, then SIGTERM,
  then SIGKILL a second later. Once the shell has exited, the grace wait decides instead.
- The shell could not be started: that error.

Stdout is drained while the shell runs, so a shell that writes more than the pipe holds never blocks, and no thread
waits on the pipe, so a child holding it open leaks nothing. The termination handler is set before `run()`, so an
exit can never be missed. Chunks reach the buffer in order, and EOF only after the last one.

## Window restoration is off

macOS restores no windows: a saved window from an older build otherwise failed to restore and left the app with no
window at launch, and a scene id plus `.defaultLaunchBehavior(.presented)` did not prevent that, so the app sets
`ApplePersistenceIgnoreState` app-wide. Shuttle restores its own state instead: the selected session (the workspace
saves it; it is shown from history and starts no process until a send), which projects are expanded in the sidebar
(`sidebarExpandedProjects` in user defaults), and the window frame (autosave name `ShuttleMain`).

## Main window

One `Window` scene. The app delegate builds the engine and the `Workspace` (storage
`~/Library/Application Support/Shuttle/`) and owns them for the app's life, so closing the window closes no session;
the app keeps running with no window, and a Dock click opens it again through the `openWindow` action the window
captured when it first appeared. The sidebar's New session and search are reached from the menus through a focused
scene value, so ⌘N and ⌘F work wherever focus is in the window. New sessions open in the "auto" permission mode,
as Plan 2's dev window did, until the default-mode setting (Plan 7); the app names the mode, the workspace passes it
through.

The detail shows the controller `Workspace.controller(for:)` returns for the current selection, fetched again when the
selection changes and dropped at once, so a send can never reach the previous session. A fetch that returns after the
selection moved is discarded: that controller was closed when the selection moved. After a delete attempt the
controller is fetched again, since a delete closes the session's controllers and a failed one leaves the selection on
a closed controller. The session list refreshes itself when any session's turn ends (see [Workspace](#workspace)).

## Live CLI tests

`LiveClaudeTests` runs the real `claude` CLI on model haiku, one test at a time. The tests are skipped unless
`SHUTTLE_LIVE_TESTS=1`. Run them with the host session's `CLAUDE*`, `ANTHROPIC*` and `MCP_*` variables unset, to mirror
a Finder launch; the control and approval tests refuse to start otherwise.

The background-task and quit tests use `auto` mode and a temp folder. The quit test checks that `terminateNow()`
stops `claude` and the background command it started; its cleanup kills only the CLI and the descendants it saw before
the stop.

The control and approval tests each work in `.superpowers/spikes/runs/p2-live-<name>`, made fresh per run, so the
Shuttle repo is the git root above the working folder, as it was when echoed suggestions once wrote
`.claude/settings.local.json` there. The approval and question tests use `default` mode (launched as `manual`) so
prompts arrive; the interrupt, control, mid-turn and stop-task tests use `auto`, with Bash allowed where a command
runs. Prompts name the exact command, and the tests check events and files, not reply wording (except that the
free-text answer must come back in the reply). Each session is closed in every path, and the CLI and every descendant
seen before the close must be gone within 15 s; survivors are killed and fail the test.

The thread, undo and history tests work the same way in `.superpowers/spikes/runs/p3-live-<name>`, in `auto` mode
with the tools they need allowed, and fail on any prompt. `streamsTextInPieces` needs at least five text updates for
one row before the turn finishes. `undoRestoresAReplysFiles` writes `a.txt` = `v1` with Write, then `v2` with Edit
(Bash is never asked for: only Edit and Write are checkpointed), previews undo to the second message, then undoes it.
The history tests read the CLI's real history file for the scratch session they just made, through `sessions(in:)`
and `history(of:in:)` on the scratch folder, after `close()`, when the file is complete; they never change or delete
anything under `~/.claude`, so earlier runs' sessions stay listed. `historyMatchesTheLiveThread` builds the live model
as `SessionController` does (each input recorded where it was sent) and compares it with the loaded history turn by
turn: user text, assistant texts, tool ids and kinds, and file changes; thinking is left out. `resumeContinuesHistory`
makes its own first session rather than depending on another test, closes it, and resumes it in the same folder (a
resumed session keeps its folder): the reply arrives, every `sessionStarted` carries the first id, and the history
then holds both user messages.

## Fixture replay exceptions

`FixtureReplayTests` replays every captured stdout fixture through the whole decode path (line buffer, event mapper,
session model) in odd-sized chunks and checks that each capture ends with no turn open and no task still running. A
fixture that legitimately ends mid-work goes in `exceptions`, with its reason and the exact leftover state (the turn
open and the task ids still running), rather than loosening the check. The test also requires a minimum number of
captures, so a lost resource bundle cannot pass with nothing to replay.
