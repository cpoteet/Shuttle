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

`AppDelegate.applicationWillTerminate` calls `terminateNow()` on every live controller. Closing a window closes its
session, but a quit does not wait for that, and a CLI left running (with any command it started) would outlive the
app. Only a normal quit runs this: a force quit, a kill signal sent to the app, or a crash still leaves the CLI
running.

`LiveControllers` holds every controller whose session may still have a process: added when it is created, removed
once its `close()` has returned. It holds them strongly, so a controller whose window has closed stays reachable while
its close is still waiting for the CLI to exit.

`SessionController.terminateNow()` works in every phase, including while `close()` is still waiting for the process
to exit; it keeps the session the open returned for that. A session still opening is stopped as soon as its open
returns. It does not update the model.

## Session controller lifecycle

A `SessionController` goes idle, opening, open, closed.

- `start()` acts only when idle. A failed open goes back to idle, so `start()` can be tried again; the messages
  queued while opening stay in the thread and the open failure explains them.
- `close()` is final from any state: closing an idle controller means a later `start()` does nothing. Every `close()`
  call returns only when the whole close has finished; a second call waits for the same work.
- If `close()` runs while an open is in flight, that close owns the opened session: it waits for the open and closes
  what it returns. No event loop ever ran for it, so the model never saw that session.
- Closing an open session waits for the session's own `close()`, then up to `drainTimeout` for the remaining events
  to reach the model. If the event loop has not finished by then it is cancelled, and `close()` still waits for it to
  finish, so its closing work on the model is done when `close()` returns.

## Send order

A message sent while the session is opening is recorded in the thread, queued, and delivered in order once it is
open. The queued messages are put on the delivery chain in the same main-actor step that opens the session, so any
later send chains after them; delivery itself is asynchronous. Every delivery waits for the one before it, so
messages reach the session in the order they were sent.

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

Closing out a session stops every running task row (`.stopped`, with an end date if it had none), ends the turn,
marks the session not live and ended (`hasEnded`), and clears pending approvals, queued message ids and stopping task
ids. Finished rows are left alone.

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

## Message ids for split assistant lines

The CLI sends one content block per assistant line, several lines sharing one `message.id`. The mapper counts blocks
per message, so each block gets its own row id. A real id gives `<id>#<block>`, which always ends in `#` and digits.
A line without a `message.id` gets a synthetic key from a counter that is never reset, giving `<block>#anon-<n>`,
which never ends that way. Real and synthetic keys are separate cases, so the two can never share a count or produce
the same row id, and every id-less line gets an id no other line in the session has (the model updates rows by id).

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

A subagent's own `assistant` and `user` lines come through the main stream, marked by a non-null
`parent_tool_use_id`. Shuttle skips them: they are not Claude's reply, and one arriving after `result` would open a
turn the CLI never started. A later plan may show them nested.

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

Sessions aren't restorable yet. A saved window from an older build otherwise fails to restore and leaves the app with
no window at launch. A scene id plus `.defaultLaunchBehavior(.presented)` did not prevent that, so the app sets
`ApplePersistenceIgnoreState` app-wide.

## Dev window close

Each dev window has one `DevSessionHost`, which owns the folder's one controller and closes it exactly once when that
window closes. Only that window's close counts. A view that moves to another window follows it; a nil window (the
view left its window for a moment) keeps the current one. If the window closes while the CLI is still being looked
for, nothing starts.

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

## Fixture replay exceptions

`FixtureReplayTests` replays every captured stdout fixture through the whole decode path (line buffer, event mapper,
session model) in odd-sized chunks and checks that each capture ends with no turn open and no task still running. A
fixture that legitimately ends mid-work goes in `exceptions`, with its reason and the exact leftover state (the turn
open and the task ids still running), rather than loosening the check. The test also requires a minimum number of
captures, so a lost resource bundle cannot pass with nothing to replay.
