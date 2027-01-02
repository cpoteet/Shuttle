# Implementation notes

Explanations that are too long for a code comment. Code points here with one line, for example
`// See docs/notes/implementation-notes.md#stdin-ordering`. One heading per concept.

The specs and spikes named here (`docs/superpowers`, `docs/spikes`, "spike Q12") are working papers that aren't in the
repository. What matters from them is in these notes.

## One process per session

`ClaudeEngine` runs one long-lived `claude` process per session: print mode (`-p`) with stream-json in and out, so
one process takes many messages on stdin and reports every event on stdout. A `result` line ends a turn, not the
session. Stdin stays open and stdout is read until the process exits, so background-task events, and the turn the CLI
starts on its own after a task finishes, are never lost.

A new session gets a lowercase UUID as its id (the CLI's own ids are lowercase). An empty resume id counts as none,
and any empty option counts as unset, because `--model ""` would make the CLI fail.

## Mods are blocked

A mod is a Claude plugin's own code (`"modules"` in its `hooks.json`), written for an interface that Claude Code draws.
Shuttle draws none, so every launch passes `--managed-settings` with `allowManagedModsOnly`, and no mod the user
installed runs: not its messages, its tools or its commands. The rest of its plugin stays: ordinary hooks, skills,
commands, agents and tool servers. Mods go on working in the terminal and the desktop app.

- **Why this setting.** `disableAllHooks` and `--safe-mode` take ordinary hooks along, and `enabledPlugins` needs every
  plugin's name and turns off all of it. `allowManagedModsOnly` is meant for organizations, and Claude ignores it in
  `--settings` (tested on 2.1.358).
- **The flag isn't documented.** The setting is, and so is the Agent SDK's `managedSettings` option. An unknown name
  inside the setting is ignored without a word, so `modsAreBlockedAndTheRestOfTheirPluginIsNot` starts a scratch mod with
  and without the block.
- **A Mac with managed settings of its own.** By the documentation Claude then ignores these, unless the administrator
  lets them merge. Mods run there, and their messages are skipped (see [Drift record](#drift-record)).
- **Built-in mods stay.** Claude's own aren't covered. "You should know" is one: it asks what can draw its note, gets
  nothing, and doesn't start its side agent. A 42 minute session on 2.1.358 had 132 requests, all the session's own.
- **Codex** has no mods.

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
write error keeps its own text. A message held for the settings reply (see [Fast mode](#fast-mode)) is the exception:
`send` returns before its write is even queued, so it reports no write error; the CLI's exit ends the session.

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

`perform` and `goBack` share this path: the waiter resumes with the reply's `response` payload, which `perform` drops
and `goBack` decodes. A waiter for `rewind_conversation` has no `SessionControl`, so its reply yields no event.
The `interrupt` behind a deny that interrupts (see [Approvals](#approvals)) is queued with a waiter that no caller
reads; it takes a `shuttle-<n>` id and yields events as any other control would. Fast mode asked for at launch is
written as `shuttle-1` with no waiter at all (see [Opening a session](#opening-a-session)), so its reply is ignored.

The pump routes `control_response` lines to the waiters before the event mapper, in both the line loop and the final
partial-line flush. The event a successful change causes (`modelChanged`, `effortChanged`, `permissionModeChanged`,
`extraFoldersChanged`) is yielded in that same pump step, before the waiter resumes, so it keeps its place among the
stdout events and always comes before `.ended`. The model and mode come from the reply when it names them as strings,
else the requested values. `interrupt` and `stop_task` replies yield nothing: a task row changes only through the
CLI's own task events. A fast mode reply yields nothing either (see [Fast mode](#fast-mode)).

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
   requires, with the failure "Claude Code did not exit after being stopped."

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

`AppDelegate.applicationShouldTerminate` asks first when `Workspace.runningWorkCount` is above zero: "2 tasks still
running. Quit and stop them?" (one: "1 task still running. Quit and stop it?"), with "Quit" as the default button and
"Cancel", which returns `.terminateCancel`. The count covers every session the workspace holds, not only the shown
one, a running turn counts as one task, and so does a [command from a reply](#commands-from-a-reply). With nothing
running or scheduled the app quits without asking. [Scheduled runs](#scheduled-runs) add "1 scheduled task won’t run
while Shuttle is closed.", or are the question when nothing runs (`QuitQuestion`).

`AppDelegate.applicationWillTerminate` stops the idle check and calls `Workspace.terminateAllNow()`, which calls
`terminateNow()` on every controller the workspace holds. Closing the window closes no session, and a quit does not wait
for a close, so a CLI left running (with any command it started) would outlive the app. Only a normal quit runs this: a
force quit, a kill signal sent to the app, or a crash still leaves the CLI running.

The workspace keeps every controller it started until its session has ended (see [Workspace](#workspace)), so each
one that may still have a process is reachable at quit. A controller dropped by a delete or a project removal stays
reachable until its close has finished; an unstarted history controller it drops has no process to stop.

`SessionController.terminateNow()` works in every phase, including while `close()` is still waiting for the process
to exit; it keeps the session the open returned for that. A session still opening is stopped as soon as its open
returns. It does not update the model.

## Session controller lifecycle

A `SessionController` goes idle, opening, open, closed. An open controller can also suspend: through suspending
back to idle, keeping its thread (see [Idle shutdown](#idle-shutdown)).

- `start()` acts only when idle. A failed open goes back to idle, so `start()` can be tried again; the messages
  queued while opening stay in the thread and stay queued (see [Send order](#send-order)).
- A send while idle records the message, queues it and starts the session, as a send while opening does; it is
  delivered once the session is open. `canSend` is true from creation until the controller closes or its session
  ends, so an idle controller (a session shown from history, or one whose open failed) takes a send. A send after
  `close()` is recorded and shows "No live session to send to."
- `beginStart()` is the synchronous part of `start()`: once it returns the controller is opening, so a session the
  workspace just started never reads as idle. `startOrWaitForOpen()` starts an idle controller or waits for the open in
  flight; a send while idle goes through it, and so does an edit of an earlier message. `hasUnsentMessages` is true
  while messages wait in that queue.
- `onTurnEnded` fires whenever the model's running turn stops running: a turn's end, the session's end, or the
  stream's close-out. The workspace uses it to refresh the session list.
- `onReplyStarted` fires for the first text, thinking or tool call after a send, whoever's turn it is in. A turn the
  agent starts on its own, and loaded history, never fire it. The workspace uses it to ask for a title (see [Session
  titles](#session-titles)).
- `loadHistory()` acts only on an idle controller with an empty thread and a `resumeSessionID`. It sets the model's
  `sessionID` and loads the engine's history, which starts no process; when a send later resumes the session, its
  `sessionStarted` keeps the loaded items. A failed read shows its message. History that arrives after a send
  started the session is dropped, since it would land below the live thread.
- `mayHaveProcess` is true while opening, while open and the session has not ended, while suspending, and while a
  close is still waiting for its work; the workspace refuses to delete a session while it is.
- `onTurnEnded` and notices never fire while suspending. `onTasksChanged` fires after any batch of applied events
  (or the stream's close-out) that changed `model.tasks`; `onPlanUsage` gets every `.planUsage` event.
- `lastActivityAt` starts at creation and moves, by the injected `now`, on each send, control, setting change,
  approval reply and applied batch of events. History loading does not move it.
- `readOnly(engine:folder:entries:)` makes a controller that shows the entries through the model's history load and is
  closed at once: `canSend` false, a send shows "No live session to send to.", and `isReadOnly` true. It is for a
  transcript, which has no process to resume.
- The event loop holds the controller weakly. If the controller is released while its session still runs, the loop
  applies whatever the coalescer still holds and then every event as it comes (no flush timer survives the
  controller), so the session's end, or the stream's, still brings the model to rest: no turn left running, not
  live, `canSend` false.
- `close()` is final from any state: closing an idle controller means a later `start()` does nothing. Every `close()`
  call returns only when the whole close has finished; a second call waits for the same work.
- If `close()` runs while an open is in flight, that close owns the opened session: it waits for the open and closes
  what it returns. No event loop ever ran for it, so the model never saw that session.
- If `close()` runs while suspending, it waits for the suspend's work and the controller stays closed: the suspend
  does not return it to idle, and messages sent while suspending are dropped as on any close.
- Closing an open session waits for the session's own `close()`, then up to `drainTimeout` for the remaining events
  to reach the model. If the event loop has not finished by then it is cancelled, and `close()` still waits for it to
  finish, so its closing work on the model is done when `close()` returns.

## Idle shutdown

The controller half: `suspend()` closes the live process of a session nobody is using and leaves the controller
idle, so the next send resumes it. The workspace decides when (see [Workspace](#workspace)).

**When.** `canSuspend` is true only while the controller is open, its session has not ended, it is not busy (see
[Workspace](#workspace): no running turn or task, no approval waiting, no message queued in the CLI or still
unanswered, no rewind), and no work is waiting on the session: no chained delivery or setting change, no control or
approval reply in flight. `suspend()` checks this in the same main-actor step in which it moves to
suspending, and otherwise returns false having changed nothing. A session that got a message but whose id is
unknown (no reported id and none in the request) is never suspended, since nothing could resume it. "Got a message"
means the engine's `send` returned: a send that threw (an attachment that could not be read throws before anything is
written) gave the CLI nothing to save.

**Close.** Suspending closes the session as `close()` does, then waits up to `drainTimeout` for the last events. First
`noteSuspending()` tells the model the close was asked for (see [User close is not an
error](#user-close-is-not-an-error)) and that it is a suspend: until the suspend finishes, the model's close-out does
not set `hasEnded`, and neither a `.failure` nor a failed turn sets `lastError`, so the thread never flashes "Session
ended." or the close's own stderr, and the error shown before the suspend stays. The session's end closes out the model
otherwise as usual: not live, no turn running, no approval pending (nothing was running, so it stops no row). Then, in
one main-actor step, the controller goes idle and `noteSuspendFinished(reopened: true)` clears the model's flags, so a
later crash shows its error again. `canSend` stays true throughout. The model keeps its thread, turns, tasks, checklist,
stats and `sessionID`. The set of approval ids already notified starts empty again, since a new process may reuse an id.
`suspend()` returns true once the controller is idle; if a `close()` took the suspend over it returns false, and
`noteSuspendFinished(reopened: false)` leaves the model ended, as any close does.

**Resume.** The request switches to resuming: `resumeSessionID` becomes the model's reported session id (else the
request's resume or new id) and `newSessionID` nil, and `onRequestChanged` fires. A new session that never got a
message saved nothing to resume (ruling T4b: a process given `--session-id X` and no message leaves no history, and a
new process takes `--session-id X` again), so its request stays as it is and the next open starts it fresh with the same id.
The id is chosen when the suspend begins, so a send made while suspending does not turn an unsaved session into a
resume. The next send opens through the idle path, with every setting the request now holds as a launch flag.

**Sends and controls while suspending.** A send is recorded, counted as unanswered (a turn start from the closing
process does not clear it) and queued as on an idle controller, and waits for the suspend; the same main-actor step that
returns to idle starts the open when anything is queued, so each message is delivered exactly once, to the new session,
in order. A send while suspending clears the error as a send while idle does. A setting change goes straight into the
request, as when idle. Interrupt, stop task and approval replies do nothing (no session is open). An edit waits for the
suspend, then starts the session as it does from idle. `terminateNow()` still reaches the closing session; after the
suspend there is no process to stop.

**The workspace half.** `Workspace.startIdleShutdown(after:checkEvery:)` runs a loop that sleeps `checkEvery` with the
workspace's injected `sleep`, then suspends every hosted controller whose `canSuspend` is true and whose
`lastActivityAt` is at least `after` before the injected `now`, or that still runs an older CLI (below). The suspends
run together; the next sleep starts once they have all returned. Calling it again replaces the loop.
`stopIdleShutdown()` cancels it, and a cancelled loop runs no further check even when its sleep returns normally. Each
session's task list is written before its suspend (see [Saved task lists](#saved-task-lists)): a suspended history
controller reads as unused, so the selection moving away drops it, and its rows then come back only from the saved
file.

**A session with a scheduled run** is never suspended for being idle, since the run only comes while its process lives
(see [Scheduled runs](#scheduled-runs)).

**A process that got no message** (a new session nobody wrote in, one [opened while the user
typed](#opening-while-the-user-types)) is suspended after 5 minutes instead of 20: it holds about 100 MB with its MCP
servers, and starting it again loses nothing.

**After a CLI update.** Each controller of that engine with a process, one still opening included, is remembered as
outdated, and suspended as above as soon as `canSuspend` allows, whatever its `lastActivityAt`: at once, else after any
session's turn ends, else at the next idle check, which also catches one whose approval or background task ended without
a turn. Its next message then starts the installed CLI. What is remembered is the controller's `openCount`, so one that
was closed or opened again for another reason is forgotten without being told.

The agent answers a background task's end in a turn of its own, and until that turn starts the session looks idle. It
can come after the turn the task ended in, however long that went on, and two tasks can bring two such turns. So when a
background task ended since the user's latest turn began, or in the minute before, an outdated session is suspended only
once `lastActivityAt` is a minute old. This can't hold a session on the old CLI for good: a minute's
quiet is enough, and so is a later user turn in which no task ends. The 20-minute limit leaves room for these turns by
itself.

One small window stays: a session still opening on the old CLI when the models are reread reports the old CLI's models
once it is open, and they replace the new ones until the next report or reading.

**The thread goes too.** Each check ends by letting go of threads opened from history that have no process left and aren't
on screen, as a change of the selection does. They are read again when they are opened; before, they stayed in memory for
as long as the user stayed in one session.

## Scheduled runs

An agent can schedule a turn of its own. Claude does with `CronCreate`, `ScheduleWakeup` and `/loop`; the run comes only
while the session's process runs, and one that was missed is not made up for. Such a session looks idle, so the idle
check used to close it and the run never came. The engine now reports `.scheduledRuns`, always the whole list, and the
model keeps it.

- **The idle limit** doesn't apply while `pendingRuns` has any. A run counts until a day after its time: one that
  should have come but didn't, or whose turn failed so that no newer list followed, can't hold a process for good. A day
  is long enough for a Mac that slept over the time, since the CLI and the idle check wake together.
- **A new CLI or other tool servers** need a new process. Claude restores what `CronCreate` made when the session is
  resumed, also before any message, but forgets a `/loop` wakeup (`survivesRestart` false). So the first kind lets the
  process go and `finishSuspend` opens the next one at once; the second makes the restart wait. Removing a folder is the
  user's own act and restarts the process either way, which ends a `/loop` wakeup. A session that moves to the
  [companion app](#opening-a-session-in-the-companion-app) isn't opened again.
- **At quit** the question counts them (see [Quitting the app](#quitting-the-app)). After a quit, nothing runs until the
  session gets its next message or is opened by typing. Repeating tasks then go on; a single one whose time has passed is
  gone.
- **History** shows the calls that made them, but loading it leaves the list empty: only a process has any.

**Where Claude says so** (`ClaudeSchedule`). `initialize` registers a `Stop` hook. The CLI calls it at the end of each
completed turn, and its input has `session_crons`: every task with its next time, those restored by a resume
included, without those that ran, were deleted or expired. Shuttle answers at once with an empty reply, which changes
nothing. The `initialize` reply has the same list (`work_in_flight.session_cron_list`), so a resumed session's tasks are
known before its first turn. `disableAllHooks` in the settings doesn't turn it off. An interrupted or failed turn calls no `Stop` hook, so
the results of `CronCreate`, `CronDelete` and `ScheduleWakeup` count too, until the next list replaces them. Seen with
2.1.358; tasks that `/schedule` makes run on Anthropic's servers and don't appear.

**Codex** (0.180.0) has nothing like it. Asked for a turn two minutes after its last, it answered that it can't, and
nothing came. `clock.sleep` waits inside a turn, which counts as running, and its automations are made through
the account's ChatGPT apps, not in the session's process. Goals were not tried.

## Opening while the user types

Starting a CLI, connecting its MCP servers and the requests Shuttle opens with take about 2 s, which a send to a saved
or suspended session would wait for. So the message box calls `openAhead()` on every edit whose text doesn't begin with
`/` (many commands never reach the agent), and an idle controller opens then, if its engine says `opensAhead`: opening
changes nothing the user sees. Claude adds one bookkeeping line (`cost-state`) to the session's file, no message, and
the listing doesn't date by it. Codex doesn't say so, since resuming a thread there loads it in the server.

Nobody asked for that process yet, so until a send, a setting, an edit or a side question (`isAhead`) nothing that goes
wrong with it shows: an open that fails leaves the controller idle with no error, and a process that ends by itself is
put away as a suspend is, with the session still ready for a send. Either way `gaveUpAhead` keeps the next keystrokes
from trying again; the next send opens as always and shows what is wrong.

Selecting another session closes the process of a saved session nobody asked anything of, so it takes no memory and the
history is read afresh on the way back, as for one that was never opened. Typing saves nothing either. The launch gets
the model history showed, but the request takes it, and `onRequestChanged` saves it, only when the process is first used
(`noteUsed`): a draft that is thrown away must not pin a session to a model that may be changed in another app.

## Session notices

`SessionController.onNotice` reports what the user may want to hear about while looking elsewhere. Notices come only
from live events the controller applies, never from a history load, and never while suspending.

- `replyFinished(failed:followsTask:)`: a running turn finishes `completed` (false) or `failed` (true). An interrupted
  turn gives none. An agent that goes while a turn or a task runs, with `.ended` or without a word, gives a failed one,
  unless Shuttle closed or suspended it. `followsTask` is true when the agent opened the turn itself (`.agent` origin)
  and a `taskFinished` notice was reported since the last user turn started: the reply is the agent's follow-up to that
  task. The mark stays until the next user turn, because two tasks ending together give two follow-ups. A stopped task
  gives no notice, so its follow-up is an ordinary reply. A user message that starts inside an agent's turn
  (`.userMessage` with `.started`) joins that reply and opens no user turn, so it clears the mark too: the reply also
  answers the user and is announced as an ordinary one. That holds for the whole turn; a task notice after the message
  marks only the turns that follow.
- `taskFinished(title:failed:)`: a background row that was running moves to `completed` or `failed` on a
  `taskUpdated` or `taskFinished`; the title is the row's description. A foreground row, a row the user asked to stop
  (in `stoppingTaskIDs` before the event), a row ending as `stopped` or `ended` (a list, the session's end) and a row
  an event creates already finished give none.
- `waiting(ApprovalRequest)`: an approval id the controller has not seen since it opened the current process, with the
  request as the card gets it. An update of a pending request, or the same id again after it was
  answered, gives none.

The controller reports every notice; `NoticeChoices.wants` decides which the user hears, from the two switches.
`tasks` covers finished tasks, approvals and questions, `replies` covers replies. A finished task and its follow-up are
one event to the user, so a completed follow-up is silent while `tasks` is on (the task's own notice said it) and counts
as a reply when only `replies` is on. A failed follow-up is wanted with either switch, since the task's notice did not
say it.

`NoticeGate` has the last word, because nothing is posted while the app is in front. A task notice dropped for that
reason told the user nothing, so it must not silence the follow-up that ends after they left. The gate counts those
drops per session; each follow-up uses one up and is then judged as an ordinary reply too. An ordinary reply leaves the
count alone, because a task can end during the user's own turn and get its follow-up after it. When an unseen task gets
no follow-up of its own (two share one, or its result joined a running turn), a count is left over and a later follow-up
is announced beside its task: one banner too many rather than a reply nobody hears of.

## Stream coalescing

Streamed text and thinking arrive as many events for one row, each carrying the row's whole text so far, so
applying every one would redraw the thread dozens of times a second. `StreamCoalescer` holds `.assistantText` and
`.thinking` events, keyed by kind and id (a text and a thinking row may share an id). A held event for the same row
replaces the earlier one where it stands, so rows keep the order they first appeared in. Any other event releases
everything held, in order, and then itself, so a row's last text always lands before the tool call, turn end or
session end that follows it.

`SessionController` applies whatever `add` returns. While something stays held it schedules one `flush()` after
`flushInterval` (150 ms); later held events do not push that flush back, so a steady stream still paints every interval.
The interval is what a reply's text used to be redrawn at anyway; see [What a streamed word
costs](#what-a-streamed-word-costs). When nothing is held any more the scheduled flush is cancelled. When the event
stream finishes, held events are applied before the stream-end close-out, so the last text joins its turn. `send`
applies held events before it records the user message, so a reply row whose first text is still held cannot land below
a message sent mid-stream. Only how often the view updates changes; every event still reaches the model in order.

## Send order

A message sent while the session is opening is recorded in the thread, queued, and delivered in order once it is
open. The queued messages are put on the delivery chain in the same main-actor step that opens the session, so any
later send chains after them; delivery itself is asynchronous. Every delivery waits for the one before it, so
messages reach the session in the order they were sent.

When an open fails, the queued messages stay queued. The next send records its message and opens again, and when
that open succeeds every queued message is delivered first, in order, so the thread never shows as sent a message
the agent did not get. Until a message has been delivered, the open failure stays shown: sends while idle or
opening after a failure keep `lastError`, and the first successful delivery clears it if it is still that
failure's message. An open that succeeds with nothing queued (an edit starting the session) clears it at once.

Going back to an earlier message (see [Forking and going back](#forking-and-going-back)) joins the same chain: a message
sent while it is in flight is recorded at once and delivered when the agent has answered, so the agent never gets a
message whose turn that could remove. Setting controls on an open session join it too (see [Controls before the first
message](#controls-before-the-first-message)): a message sent after a setting waits for that setting's reply (at most
the 30 s control timeout), so it never runs under the setting it replaced, such as a more permissive permission mode.
The CLI answers controls mid-turn, so the wait is normally a moment.

## Sends after the session ended

After the session has ended, a send is recorded in the thread but not delivered. An error that already explains the
end (a crash's message or exit code) stays; otherwise the error says "The session has ended." The same applies to a
send that was pending when the session ended and fails afterwards: the CLI's own error stays, not the failed write's.
A send that fails because the user closed the session meanwhile shows no error.

Controls (interrupt, model, effort, mode, fast, extra folders, stop task) and approval replies follow the same rule
when they fail after the end or the user's close. After the session ended or the controller closed, they do nothing
and show no error. Interrupt, stop task and approval replies also do nothing while the session is not open yet; the
setting controls (model, effort, mode, fast, extra folders) instead apply at launch or once the session opens (see
[Controls before the first message](#controls-before-the-first-message)). A reply to a request the agent withdrew or
already settled (`ApprovalNotPending`) shows no error either; its card is removed before the reply is sent.

## Controls before the first message

A new session sends no model, effort, permission mode or fast mode unless the user picked one, in the session or as a
default in Settings: `newSession(in:engine:)` starts with the engine's defaults (see
[Session defaults](#session-defaults)). For everything left unset the agent's own config decides, and the chip and mode
menu show nothing until the session reports its values. Shuttle never makes up a default the agent can report.

The setting controls (model, effort, permission mode, fast mode, add or remove an extra folder) always work, and no
process is started just to change one. `SessionController.request` holds what a launch or resume uses, and changes
only when a setting takes effect:

- **Idle** (a new session not yet started, a history session not yet resumed, or after a failed open): the request
  changes at once, the model shows the new value, and `onRequestChanged` fires. The next open passes it as a launch
  flag, never also as a control.
- **Opening:** the setting is queued and the call returns. When the open succeeds, the queued settings join the
  delivery chain (see [Send order](#send-order)) in the same main-actor step: those made before any message was queued
  first, so that message never runs under a looser mode the user had replaced, then the messages, then the settings
  made after one; a later send waits for them. When the open fails they are folded into the
  request in order, as on an idle controller. A close drops them, as it drops queued messages.
- **Open:** sent as a control on the delivery chain: each waits for every earlier message and setting, and every
  later message and setting waits for it, so they reach the session in the order made and an extra folder's list is
  built from the one before. The request changes only
  when the control succeeds; a rejected control leaves it as it was and shows the error.

Adding an extra folder sends the whole list (see [Extra folders](#extra-folders)), built at the moment it is sent
from the folders the model shows, the request's and the new one. The model's count because the agent's own config can
bring folders the request never holds, and the list replaces them. They enter the request only with such an add or a
removal. The main folder, or a folder already listed (compared by standardized path without a trailing
slash), changes nothing.

Removing one sends the same list without it; a folder that is not listed changes nothing. When the control succeeds the
model takes the list at once, because the next folder change builds on what the model shows and could otherwise bring
the folder back before the engine's own report arrives. A removal that takes effect, in any state, also clears an
earlier refusal of a removal (below) if that is the error shown, since the refusal asked for this retry.

An agent may remember a session's folders itself, so a shorter list at the next launch would not take one away. Every
removed folder therefore also goes into `SessionRequest.droppedFolders`, whether or not a process runs. Adding it again
takes it out. The list is saved with the session's settings and stays through a failed open; only an open that carried
it and succeeded clears it. A control that succeeded does not, and neither does the engine's report of the shorter list:
both speak for the running process, which may keep the change for its next turn or lose it when it ends (Codex does
both, see [Codex sessions](#codex-sessions)). A copied session starts without the list, having no folders to remember.

**The mode before the picked one.** `SessionRequest.previousPermissionMode` is the mode that was in force when the
current one came: the request's, else the one shown. Some modes only add to the mode before them (Codex's Plan), and an
engine that opens a session in such a mode needs to know what it was added to. It moves only when the mode changes, so
picking the same mode twice does not lose it, and a mode the agent switched to by itself counts as a change too. For a
live pick the mode is noted before the control is sent, because the report of the new one can arrive first. Picking the
mode the engine's resume answer shows takes the mode that answer named beneath it. It is saved and copied together with
the mode.

**A removal that needs a new process.** `perform` throws `RequiresReopen` when the running process can't let the
folder go. The controller then closes the process as an [idle shutdown](#idle-shutdown) does: the request and the
model take the shorter list first, so whatever reopens the session launches without the folder. `canSuspend` can't be
asked here, since the removal is itself chained work and a message sent meanwhile is unanswered work. So chained work
that has not started is kept as data (`waitingWork`), and the check leaves out exactly the removal and that waiting
work: nothing of it has reached the process. Anything else in flight (a turn, a task, an approval, a sent message with
no answer, another control) refuses the removal with "Wait for running work to finish, then remove the folder.", and
nothing changes.

The waiting work follows the session to its next process, in order and once:

- Settings at its front go into the request, as on an idle controller. If a message is left, the session opens at once;
  if not, it stays idle until the next send.
- The removal holds the chain until that open is done, so the rest runs against the new session. Sends and settings
  made meanwhile join the chain behind it instead of the queues for an ordinary open.
- If the open fails, the waiting messages go to the front of the unsent messages and the waiting settings into the
  request, as after any failed open. A close drops them.
- An edit is refused while a message is queued for an open.

An idle controller shows the values its request sets (at creation and after loading history),
leaving a value history showed when the request has none, so a resumed session's chip shows what it will launch
with. Within each open, the first report of each setting (`.modelChanged`, `.effortChanged`,
`.permissionModeChanged`, `.extraFoldersChanged`) is the agent's config and only drives the model; a later report that
differs from the last one this open reported updates the request and fires `onRequestChanged`. So config defaults
are never saved or passed back as launch flags over a project's own config, while a plan approved into `acceptEdits`
is kept and a resume does not come back in plan mode; the user's picks always update the request. A
resumed controller whose request has no model takes the model history showed into the request when it starts (not
before) and fires `onRequestChanged`, so the resume passes it as a launch flag instead of falling back to the engine's
default; a requested model always wins. `/clear` and Change folder copy the same model into the new session's
settings (`requestWithQueuedSettings`), without changing the old controller's request. Fast
mode is never taken from a report: it stays the user's choice, and the reported state only drives the model (the
chip). The `initialize` reply says off with `sdk_opt_in_required` before Shuttle's opt-in is even sent, and a model
without fast mode says off with no reason, so taking reports would overwrite and save the user's choice. History replay goes through the model only and never changes the request. A setting control that succeeds sets
the value it sent, unless the session's own report already made the request equal.

**What a saved session will open with.** With no requested mode, the engine decides at the resume, and what the
history shows may not be it. So after the history is loaded, `loadHistory` asks `AgentEngine.resumeSettings(of:in:)`
and shows the answer. It can also name the model and effort, shown only when neither the request nor the history gave
one. The effort is shown only while the open will name no model, whether requested or from the history, and picking a
model before the open takes it off: an engine that is given a model may start from another effort (Codex does). It
goes straight into the model: the request must stay without them, or the agent's choice would be saved and sent as the
user's, and the reported baseline must stay empty, or the first live report would read as a change. An answer that
arrives after a send, a pick by the user or a live report is dropped. An open shows the request's values, which would
blank these, so the controller keeps the answer and shows it again while opening and after a failed open. The engine's
first report of each value ends that for it: from then on the answer may be out of date.

An open without a requested mode carries the mode that was on screen as `SessionRequest.shownPermissionMode`: the resume
answer, or after a suspend the last one the engine reported. Another client can loosen the session in between, or the
engine can lose what it read, and the engine must not open looser than what the user saw. For a mode that only adds to
another, `previousPermissionMode` then holds the mode beneath the shown one, if the answer named it. Both go only into
the request handed to `open`, never into the controller's own, so they are neither saved nor sent as a pick. After a
failed open the next one carries them again.

An engine that takes the mode from its config again at every resume (Claude) has no answer about one session. For it the
controller asks `AgentEngine.modeInEffect(of:in:)` once the history is loaded, without the thread waiting for it (see
[The mode of a saved Claude session](#the-mode-of-a-saved-claude-session)). That mode is shown like the answer above and
dropped in the same cases, but it is never a `resumeAnswer`, or `/clear` and Change folder would save the config's mode
as if the user had picked it, and carry one folder's into another.

An open blanks what the request doesn't name, so with neither of these the last mode shown stays until the engine
reports one: a session waking from an idle shutdown keeps its label.

Apart from what is shown, `resumeAnswer` keeps the answer as long as the controller lives, also one that arrives after a
send. `/clear` and Change folder need its modes (see [Session defaults](#session-defaults)).

A message is marked `isCommand` when its text starts with `/` and the name after it (up to the first whitespace) is a
command or alias in the model's catalog or the engine's bundled catalog, available or not.

## Catalog

`Workspace.catalogs` holds each engine's models app-wide, with its bundled commands; until a session reports a
catalog the models are the bundled ones. Commands are kept per engine and folder (standardized path without a
trailing slash), because a project's own commands and skills differ. `catalog(for:folder:)` gives the app-wide
models with that folder's commands when a session there has reported them, else the bundled commands. Every
controller the workspace makes starts with `model.catalog` set to that, so autocomplete and `isCommand` work before
the first `initialize` reply. A `.catalog` event from any controller replaces the models (a catalog with no models
keeps the earlier ones) and that folder's commands, and is saved, only when something changed. The session's own
`model.catalog` follows the same rule (`EngineCatalog.filled`): Claude's `commands_changed` can come before the
`initialize` reply, or after a failed one, and names no model.

A change reaches every controller of the engine. An idle one gets the whole catalog; one with a session gets the
models alone, because its commands are its own report, and so are its modes (a Codex session's list holds the custom
modes it met). Both engines report a session's catalog again whenever its commands change, and Claude does with the
first message, always with the models the session opened with. `SessionController` therefore drops the models and the
modes that one open reports a second time unchanged, or each message in an older session would bring old models back.

`CatalogStore` writes, on a queue of its own since it can be 900 KB, `<storage>/catalog.json` (the app's Application Support folder): by engine id, the models and the
commands by folder, each command with its `action`. Every field is read if present, and an action Shuttle doesn't
know reads as none. A command saved without an action takes the action of the bundled command with the same name, so
a file written before commands carried actions still routes `/clear`. A file that can't be read or decoded is renamed
`catalog.json.unreadable` and the bundled catalog is used, as for `workspace.json`.

A command also carries its `group` (`command`, `skill` or `plugin`; nil when the engine does not say), saved the same
way: a file written before groups, or a group Shuttle doesn't know, reads as none. A model carries `defaultEffort`, the
effort the agent uses for it when none is chosen (nil when the agent reports none), saved as an optional key.
`EngineCatalog.permissionModes` is the agent's own mode list; empty means it reported none, and
`modes(fallback:)` then gives the descriptor's `capabilities.permissionModes`.

The workspace keeps the reported modes with the models: a catalog with no modes keeps the earlier ones (as one with no
models keeps the models), so a commands-only report never drops them, and they are saved under `permissionModes`
(each `id`, `name`, `summary`; a missing key reads as none, a missing name as the id). Entries for engines not
registered this launch are loaded aside and written back unchanged, as `otherEnginesUsage` does for usage.

**Reading without a session.** `refreshCatalogs(of:)` asks the engines' `catalog(in:)` at once, for the selected
session's section (else `startProject`, else the project highest in the sidebar, else No folder), and reads the installed versions beside them (see [CLI in use](#cli-in-use)). Each non-empty answer goes through
the same path as a `.catalog` event. An engine that throws keeps its catalog, and no thread shows it. The models are
read at launch, when an engine's CLI version changes, and when the app comes to the front `catalogMaxAge` (an hour) or
more after that engine was last asked. The hour counts from the question, not the answer, so an engine that fails isn't
started again at every activation. An engine never asked is not due either: launch asks each one itself, before or after
the first activation.

An engine has one reading at a time, a task of its own: a later one cancels it and what it still answers is dropped, and
a caller that goes away doesn't lose it. Nothing a session does waits for a reading.

## Engine capabilities

The contract states what an engine does, so the interface and core never branch on which agent it is.
`EngineCapabilities` has three flags whose defaults are Claude's behavior: `reportsBackgroundTasks` (false: the
Activity panel says the agent doesn't report them instead of listing none), `reportsPlanUsage` (false: no usage
reading is expected) and `assignsSessionIDs` (true: the agent picks the session id when the session starts, so
`SessionRequest.newSessionID` is not honored and the workspace maps its own id to the agent's). `permissionModes` is
the engine's built-in list, used until the agent reports its own through the catalog.
`canStopTasks` is about the engine; a single task it can't stop on its own is reported with `TaskSnapshot.canStop`
false (see [Task rows](#task-rows)).
`EngineDescriptor.deletedHistoryNote` is the delete confirmation's note for a session with saved history, because
engines remove a session differently (to the Trash, or archived in the agent).
`PermissionModeOption.isReportedOnly` marks a mode read back from the agent's config: it is shown while it is the
current mode, but it is no choice to offer as a default. It is saved with the catalog; a missing key reads as false.

`AgentEngine.sessions(in:)` takes many folders, so an engine that can list them in one call does. Each summary's
`folder` is the folder as it was passed, since the caller matches rows by it. It throws when the listing failed, which
an empty list can't say. `advisory()` is one sentence about the installed CLI (such as a version that will stop
working); the app shows it as it is and never knows a version number. `resumeSettings(of:in:)` is described under
[Controls before the first message](#controls-before-the-first-message). `modeOption(for:)` names a mode id the catalog
may not list. All three default to nil. `RequiresReopen`, thrown
by `LiveSession.perform`, means the change is possible, but only in a new process.

`opensAhead` (false by default) allows opening a saved session before a message is sent (see [Opening while the user
types](#opening-while-the-user-types)).

`ApprovalRequest.requester` names the subagent that asks; nil is the session's own agent.

`EngineCatalog.effortLevels(forModel:)` answers which efforts can be offered or sent. With no model chosen it gives
only the levels every current model lists, because any of them may be the one that runs. A model the catalog doesn't
know gives none.

`AgentEngine.catalog(in:)` returns the engine's models and a folder's commands without an open session, so the
workspace can refresh catalogs by itself. An engine that cannot answer throws, and the saved catalog stays.
`cliChanged()` tells an engine that its installed CLI is another version, so what it keeps running between calls starts
anew; it does nothing by default. It is called before the catalog is read again, or the old version would answer.

Engine ids are declared by the engine modules (`EngineID.claude` in ClaudeEngine, `EngineID.codex` in CodexEngine),
never in ShuttleCore; core tests use their own ids. `JSONValue` and `NDJSONLineBuffer` live in `ShuttleCore/Wire` with
`package` access: generic JSON and line framing that more than one engine reads, not part of the public API and not any
agent's wire format.

## Session settings

`WorkspaceState.sessionSettings`, by session id, holds model, effort, permission mode (with the one before it), fast
mode, extra folders and dropped folders.
A session's entry is written when its request changes (`onRequestChanged`) and on its first send, so a new session's
choices persist once it is used; all-default settings are not stored. Only a controller the workspace still hosts
for that session writes them, so a change that arrives late (draining events) from a session `changeFolder` dropped or
a delete closed never brings its settings back. `controller(for:)` builds the resume request
from them, so a resume launches with the same choices and `--add-dir` folders; without a folder, saved extra
folders are left out (see [Session defaults](#session-defaults)).
`newSession(like:)` (for `/clear`) starts a session in the same project with the same settings, and a mode if the old
session has none (see [Session defaults](#session-defaults)). Deleting a session forgets its settings.

## Session defaults

`SessionDefaults` is what the user chose in Settings for one agent's new sessions: model, effort, permission mode and
fast mode, each nil for "the agent's own config". They are saved in `workspace.json` under `defaults` by raw engine id,
so those of an engine not registered this launch stay as they are. Reading them never fails: a missing or wrong-typed
key, entry or field reads as unset and costs no other one, because losing a saved read-only mode along with a bad model
could open the next session unrestricted. The same type carries what an agent says it will use where nothing is
chosen (see [Settings](#settings)); those values are never saved or sent.

`startingSettings(for:in:model:)` is the only place defaults become a request, for `newSession(in:engine:)` and for the
new session of `changeEngine`, whose picked model comes first. A session opened from history never gets them, and
`newSession(like:)` and `changeFolder` copy the old session's settings instead, except for the mode (below). An unset
default sends nothing. What the agent no longer offers is left out, so the session still opens:

- **Model:** sent if the engine's catalog lists exactly that id, the same test Settings uses to call it not available,
  or if no models are known yet.
- **Effort:** sent if `effortLevels(forModel:)` has it for the model being sent; with no model, that means every
  current model lists it, and with no catalog it is not sent.
- **Fast mode:** on is left out for a model known not to have it.
- **Permission mode:** always sent, listed or not. Leaving it out would open the session in the agent's configured
  mode, which can be full access; refusing a mode it can't apply is the engine's job.

**The mode of a copied session** (`settingsToCopy`). A saved session can be shown, and open, in a stricter mode than
the agent's config without its request naming one, and a copy with no mode would take the config's, maybe full access.
So the copy's mode is the first there is of: the old session's requested mode, picks still queued included; the mode
in the engine's `resumeSettings` for it, also after it was opened; the engine's default mode in Settings. With none of
them it sends nothing. The mode beneath
it (`previousPermissionMode`) comes from the same place as the mode, since it
belongs to that one: without it a copy of a session in Plan could plan in a looser mode than the old one. The mode the
history replay showed is never used: it can be looser than the config. An answer taken this way is sent and saved like
a pick, the one place where a mode the agent named becomes a setting.

**Without a folder** the mode is decided as in any project: the one in Settings for a new session, the saved one on a
resume, the old session's in a copy or a move. `landed(_:as:)` only empties both folder lists and sets `hasNoFolder`, and
every request the workspace makes a controller with goes through it. `addExtraFolder` does nothing there. Extra folders
the agent reports are shown, since that is what runs, but they never enter the request, so they aren't saved and the next
process starts without them.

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
later list. A task that is never listed, such as a foreground subagent (`isBackground == false`), ends only from its
own `taskUpdated`/`taskFinished` events or when the session ends. Finished rows never change because of a list.

Asking to stop a task changes nothing but `stoppingTaskIDs`: the row stays running until the engine's own task
events (or a list) end it, so a stop the engine accepted but did not carry out never hides a running task.

## Task status precedence

- `.running` never replaces a status that is not running.
- `.ended` (finished, outcome unknown) replaces only `.running`.
- A reported outcome (completed, failed, stopped) replaces anything.
- A rejected change keeps the row's `endedAt` unless it has none yet.
- When a task finishes without an end date, the model uses its own clock (`now`, fixed in tests).
- An event for a task the model has not seen creates a running row of kind `.other`.
- A kind of `.other` can mean the task type was unreadable, so it never replaces a known kind; a known kind replaces
  `.other`. A snapshot without a tool call id or start date does not erase the ones already known.
- `taskProgress` is the exception to "an unseen task creates a row": it changes only a row the model already has
  and never creates one, so progress for work the panel does not list (a foreground command, a subagent's own
  command) adds no row.

## Task rows

A `TaskItem` is one row of the Activity panel. `isBackground` comes from the latest snapshot for the task (a
`taskStarted` or a list entry); rows created from a later event for an unseen id are background. `activity` (a
subagent's current step) and `output` (where its output can be read) come from `taskProgress`, whose nil fields leave
the row's values alone. `outputFile` and `summary` still come from `taskFinished`. A finished or restored row keeps
its last `activity`; views show activity only on running rows. `canStop` also comes from the latest snapshot and is
true unless the engine says it can't stop that task on its own.

An engine lists only background work in `runningTasks`. `isBackground` is display and counting data, not list
protection: a foreground row survives a list only because its id was never listed (see
[Running-tasks list ends only listed rows](#running-tasks-list-ends-only-listed-rows)).

`runningTasks` is every row with status `.running`. `runningWorkCount` is the running rows, plus one for a running
turn unless a running foreground row already stands for that turn (a foreground subagent runs inside the turn that
started it, so it is not counted twice).

`TaskItem` is `Codable` because the workspace saves each session's rows. `restoreTasks(_:)` runs after a history load:
it adds saved rows whose id the model does not have, in their saved order after the rows already there, and turns a
saved `.running` row into `.ended` (its outcome is unknown) without inventing an end date. Rows the model already has
are left exactly as they are.

**Saved format.** One JSON object per row, keyed by the property names: `id`, `kind`, `description`, `status`,
`toolCallID`, `startedAt`, `endedAt`, `outputFile`, `summary`, `isBackground`, `activity`, `output`, `canStop`. `kind` and
`status` are their case names as strings (`"command"`, `"running"`). `output` is `{"log":{"_0":"file:///…"}}` or
`{"transcript":{"_0":"file:///…"}}`. Dates follow the coder's date strategy (the store's choice). Nil optionals are
left out. `ActivityContractTests.taskItemDecodesTheSavedFormat` pins this shape.

Decoding is lenient so a list saved by an older or newer build still loads: only `id` is required. A missing or
unknown `kind` reads as `.other`, a missing or unknown `status` as `.ended`, a missing `description` as empty,
a missing `isBackground` or `canStop` as true, and an unreadable `output` as nil; other missing fields are nil.

## Saved task lists

The workspace keeps each session's Activity rows in `<storage>/tasks/<session id>.json`: a JSON array of `TaskItem`
in the saved format of [Task rows](#task-rows), dates as seconds since 2001-01-01 (`JSONEncoder`'s default). A session
id that is not a plain file name (empty, starting with a dot, or holding anything but letters, digits, `-`, `_` and
`.`) gets no file. The file is read row by row: a row that can't be decoded (no `id`, not an object) is skipped and
the rest load, so the next write loses only that row. A file that is not a JSON array reads as no rows.

**What is kept.** Every running row, then the most recently finished rows (by end, else start; a row with neither
counts as oldest, and the later row in the list wins a tie), up to 200 rows in all, in the model's order. Running rows
are never dropped, even past 200.

**One queue.** `ActivityStore` does every read, write and removal of `usage.json` and the task files in order on one
serial queue, off the main actor. The rows are copied on the main actor when a write is queued, so a later write always
lands last, and a removal queued after a write wins. A read queued after a write sees it.

**When a list is written.**
- `onTasksChanged` fires on every task event, progress included. The first change writes at once and starts a
  one-second timer; changes while it runs only mark the list dirty, and when it ends a dirty list is written and the
  timer starts again. Timer writes come at most once a second, and a quiet list stops after one tick. A forced write
  (below) cancels the timer, so the next change after it writes at once, possibly within the same second.
- Before an idle suspend and before every drop (a finished session reopened from history, an unused history controller
  replaced for another folder or left by the selection, a project removed, a session deleted), a dirty list is written
  and its timer cancelled.
- `terminateAllNow()` stops the idle check, writes every dirty list and waits for the queue, so a quit loses nothing.
- Only the hosted controller writes: `onTasksChanged` from a controller the workspace dropped is ignored, so a late
  close-out never brings back a removed list.

**Restore.** `controller(for:)` reads the file after the history load, in the same task, and passes it to
`model.restoreTasks` (the history's rows first, then saved rows the history lacks, a saved running row as ended).
Until then a change only marks the list dirty, so a send that starts the session during the load cannot overwrite the
saved rows before they are merged; a dirty list is written once the restore is done. A forced write (suspend, drop or
quit) of a list still restoring does not wait: it reads the saved file synchronously (after the writes already queued)
and writes the model's rows followed by the saved rows the model lacks, so neither side is lost. A session
with no file shows only what its history gives. A transcript controller and a read-only controller for a session open
in another project read and write nothing.

**Removal.** A delete removes the file once the engine's delete succeeded; a failed delete keeps it. Forgetting an
unsaved session (`changeFolder`) cancels its timer and removes the file at once.

## Checklist

`checklist` is the agent's own task checklist, replaced whole by each `.checklist` event; the model never edits it.
It is nil until an engine reports one. An empty checklist is still a checklist (the agent cleared it), and the view
hides the section in both cases. `updatedAt` is when the engine last saw it change; the view doesn't show it.
`ToolKind.checklist` marks the tool calls that change it.

`ChecklistRows` holds what the section draws. A row is done only when the agent's status is done. An active step
runs (a turning ring, its `activeTitle`) while the turn or a background task runs; once everything has stopped it is
stalled (a plain still circle, its plain title, since the active wording claims work that has stopped), and a line
under the list counts every step that isn't done, one with an unknown status included, as "not updated". Marks are
12 pt in a 16 pt column as tall as one line of title, so a wrapped title keeps its mark beside the first line.

### Asking for a checklist

Neither agent keeps a list by itself. Of the 24 longer Claude sessions in Shuttle on 2.1.358, all had the CLI's
`TaskCreate` and none used it, and a Codex thread of 114 tool calls (Astra, 0.180.0) made no plan. The Claude app gets
its lists by asking for them, and so does Shuttle. Chris asked for the app's rule on December 31, 2026: every request
that edits files, runs more than one command or reads more than one file gets a list; conversation and a single command
don't. Claude reads the rule in the description of [Shuttle's own tool](#the-checklist-tool), Codex in
`CodexInstructions.checklist`, sent like [the one about files](#telling-the-agent-what-a-reply-can-show).

**Codex** (Astra, Luna) made no plan in 3 of 3 small jobs before, and one in every job that should have one after, for a
few seconds more. The sentence about sub-agents is there because Luna at low effort started the one it was asked for in 2
of 6 runs without it and in 5 of 6 with it, as often as before the instruction. Astra always started it. Part of the
misses came from the test's `--ephemeral`. Luna leaves pictures out of its reply more often once it keeps a plan: 0 of 4
runs showed one, against 2 of 3 (it links to the file instead). Astra still shows them, so
`liveAPictureIsShownInTheReply` runs on Astra. Codex threads get the instruction at their next open.

### The checklist tool

`update_checklist` is one of [Shuttle's tools](#shuttles-tools), in every Claude session, also without a folder. A call
has either `items`, the whole list, or `start`, the number of the step that begins: the steps before it are then done,
and one past the last step completes the list.

- **Not the CLI's own tools.** `TaskCreate` and `TaskUpdate` are deferred. Claude has to look them up first, which
  comes too late for a request it finishes in one message, and it then sends a call per step and per change. Loading
  them means loading every tool, at four to five times the cost of a session's first request (no switch of 2.1.358 loads
  only some). They are off under `-p` unless `CLAUDE_CODE_ENABLE_TODO_TOOLS` is set, and Shuttle no longer sets it.
- **Always loaded.** `_meta` `anthropic/alwaysLoad` on the tool does it; the family's tools stay deferred.
- **The rule is in the description, not in the system prompt.** The CLI keeps a conversation's first system prompt on
  every resume, but reads the tools anew, so older sessions get lists too.
- **`start` and not "next step".** With a call that only moves on by one, Claude did one step per message. A six-step
  skill took 19 to 23 seconds then, 12 to 21 with `start`, about 12 with no list, and 25 with the CLI's own tools.
- **The last step is checked off by Shuttle**, when a turn ends well, nothing runs in the background and no step waits.
  A call only for that would be a message of its own. With steps still waiting nothing is checked off: "Commit" may
  wait for the user. So the description asks to leave out steps that only the reply does, and to mark every step a
  message works on: several can be in progress. Without that, a thread resumed with a request it could do in one
  message ended with a step it had done still open; with it, 19 of 19 runs ended right.

  After a turn that was stopped or failed, the next one doesn't check off what it left. A history has no `result` lines,
  so there a turn ended well when its last line is a reply with `stop_reason` `end_turn`.

**State.** The list comes from the main thread's calls as the CLI prints them, in `ClaudeEventMapper`, live and from
history alike, so it shows before the call is answered. A subagent has the tool too; its call changes nothing and is
turned down. A reopened session starts without a list in memory: a `start` is then answered with the wish for the whole
list. In a history the later of this list and one from [the CLI's own tools](#checklist-store) shows.

**Which models.** Opus made a list for every request that should have one. Haiku and Sonnet leave it out now and then:
Haiku for a skill in 2 of 4 runs of the live test, so that one runs on Sonnet, and both for short jobs, so
`aRequestDoneInOneMessageGetsAChecklist` runs on Opus. Pictures in a reply are as before on every model; with the CLI's
own tools Haiku mostly dropped them.

`readOnlyHint` lets it run beside other calls and in Plan, and the rule for Shuttle's tools keeps it from asking.

## Plan usage

Plan usage belongs to the account, not to a session, so the model ignores `.planUsage`; the controller forwards it
and the workspace keeps one reading per engine. A reading's windows are keyed by `UsageWindow.key`, which stays the
same across readings, while `title` is display text from the engine.

`PlanUsage.merged(onto:)` combines a new reading with the one already kept. A complete reading, or any reading with
nothing to merge onto, is returned unchanged. A partial reading (one that may lack some windows, such as a rate-limit
notice that names only the window it is about) replaces the older windows it has by key, keeps the older windows it
lacks in their order, appends keys the older reading did not have, keeps the older plan name when its own is nil,
takes its own `readAt` unless it has no windows, and is complete only if the older reading was. A partial reading
with no windows (only a plan name) keeps the older `readAt`, so it never makes old windows look fresh. Taking a
partial reading's `readAt` when it has windows makes the kept windows look as fresh as it is; that is accepted because
Claude's partial reading comes at most once per process and a complete one follows each reply.

**Storage.** `Workspace.planUsage` holds one reading per engine. Each `onPlanUsage` from a controller the workspace
made (one being closed included: the reading is the account's) is merged onto the kept one; a result equal to the kept
reading changes nothing, any other is kept and the whole map written to `<storage>/usage.json` on the store's queue
(see [Saved task lists](#saved-task-lists)). The file is read once at init. Entries for engines the workspace does not
have are kept aside and written back with every save, so a build with fewer engines does not erase them. A missing or
unreadable file, or one that is not a JSON object, is ignored and left where it is, so the panel shows no reading until
the next one arrives.

**`usage.json` format.** One JSON object keyed by engine id (`"claude"`), each value a `PlanUsage`: `planName`
(string, left out when nil), `windows` (array of objects with `key`, `title`, `fraction`, `resetsAt` (left out when
nil) and `severity`), `readAt` and `isComplete`. `severity` is the `UsageSeverity` raw value as a bare string
(`"normal"`, `"warning"`, `"critical"`). Dates use `JSONEncoder`'s default, seconds since 2001-01-01 as a number, so
`readAt` round-trips exactly. Reading is lenient so a file from another build loads: unknown keys are ignored, an
unknown or missing `severity` reads as normal, a missing `title` as the key, a missing `isComplete` as false and a
missing `windows` as none; a window without `key` or `fraction` is skipped, and an entry without `readAt` (or not an
object) is skipped.

## Context usage

`ContextUsage` is how full the session's context is: `usedTokens` of `windowTokens`, as the agent last reported it.
Unlike plan usage it belongs to the session, so the model keeps it: `.contextUsage` sets `SessionModel.contextUsage`,
nothing clears it, and `loadHistory` keeps it (a history that carries a reading sets it like a live event).

`fraction` is used over window, kept within 0 to 1 (an agent can report more than its window) and 0 for a window of 0.
`autoCompactTokens` is where the agent compacts on its own, nil when it doesn't or doesn't say. `breakdown` is nil for
an engine that reports totals only. Its categories carry a `kind`, so the view never reads names: `used` counts toward
the total, `deferred` is loaded only when needed, `buffer` is held back for compacting and `free` is what is left. Its
lists name the items behind the numbers (tools, files), titled by the engine.

## Session stats

`SessionStats` counts the main thread only. Each `.turnFinished` adds its tokens and duration. A turn whose token counts
the engine could not read (`TurnUsage.tokensKnown == false`) adds its duration but no tokens, and sets
`stats.tokensKnown` to false for good, so the view can show "—" instead of an undercount. Lines are the sum of every
tool result's file change, counted when a tool row gets its first result; a result replacing an earlier one for the same
call adds nothing, and a result with no tool row counts nothing. [Scratch files](#scratch-files) are left out. Stats are
never saved: a history load replays the same events, so it rebuilds them, and live turns add on top.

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

A user line with `isReplay: true` (the CLI echoing a local command such as `set_model`, or a message Shuttle sent) is
not a user message: it produces nothing and opens no turn. One from another session gives a line, and the turn opens
with Claude's answer (see [Lines about other sessions](#lines-about-other-sessions)).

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
keeps each pending request's `input` and its rebuilt session rules by request id, and drops the entry when the reply
is built or the CLI withdraws the request with `control_cancel_request`. So a reply is built at most once, and an
answer to a withdrawn request writes nothing: `respond` throws `ApprovalNotPending`.

The card's detail is the agent's `description`, unless it only repeats the summary, and then why the CLI asks:
`decision_reason` as sent, or a line about a permission rule when `decision_reason_type` is `rule` and there are no
words. An ordinary prompt in Manual has neither. Of 59 recorded prompts 21 carry a reason, such as a path outside the
working folders or a variable that can't be checked.

The CLI's `permission_suggestions` are never passed back, not even in part: echoing them once wrote
`.claude/settings.local.json` at the git root and switched the session's mode (spike Q1). Shuttle reads three things
from them and builds every reply itself:

- **Session rules.** Each rule of an `addRules` suggestion whose `behavior` is `allow` is rebuilt from its `toolName`
  and, when present, `ruleContent`, and nothing else; it goes back as its own
  `{"type":"addRules","rules":[…],"behavior":"allow","destination":"session"}`. The suggestion's own `destination`
  (usually `localSettings`), deny rules, unknown keys, `addDirectories` and `setMode` suggestions are all dropped.
- **The card's rule text** (`sessionRule`), one entry per rebuilt rule joined by `", "`: a `Bash` rule shows its
  command in backticks, another tool with `ruleContent` shows as `Tool(content)`, and a rule with no `ruleContent`
  (an MCP tool, spike Q12 §8) shows as "every <display name> call". nil when there is no rule, so the card offers no
  "Allow for session".
- **`switchMode`** is not read from them: it is "Allow and switch to Accept edits" (`acceptEdits`) only for the
  file-editing tools (`Edit`, `MultiEdit`, `Write`, `NotebookEdit`, the tools `ClaudeTools` maps to `.edit`), else
  nil. The CLI also suggests `setMode acceptEdits` for Bash commands that write, but the terminal offers "switch to
  auto" there, not accept edits.

A plan's `approvals` are "Approve and use Auto" (`auto`, only when the request carries `auto_mode_offered: true`),
"Approve and accept edits" (`acceptEdits`) and "Approve, ask before edits" (`default`), in that order. The engine
builds every title and mode id (`ModeSwitch`); the cards show the titles and send `.allowAndSetMode(modeID)`.

Which decisions each card sends: a tool card allow, allow for the session, allow and set a mode, or deny; a question
card answers or deny; a plan card allow and set a mode, plain allow, or deny ("keep planning").

Replies:

- Allow: `behavior` `allow` with `updatedInput` set to the input as received.
- Allow for the session: the same, plus `updatedPermissions` holding the rebuilt rules. With no rule, no
  `updatedPermissions` is sent.
- Allow and set a mode: allow, plus exactly one `{"type":"setMode","mode":<mode>,"destination":"session"}`. On a plan
  this approves it into that mode with one `status` line (spike Q12 §6).
- Deny: `behavior` `deny` with a message, which Claude reads as the tool result. With no message or an empty one it
  is "The user denied this action.". A note on a tool or plan card (the plan card's "Keep planning." included) goes
  after `ClaudeApprovals.noteIntroduction` and a line break, which says the call was rejected and the user's words
  follow; given the bare note, Haiku kept to the original path. The CLI sends that back as the result's text, so the
  mapper takes a leading introduction off an error result: it is wording for the model, not something the user said.
  A question card's message goes as it is, because declining to answer is not an instruction. A deny with
  `interrupt` also queues an `interrupt` control right behind the reply, in the same actor step, so it ends the turn
  as the terminal's bare "No" does. Its reply is not waited for: once the deny is written, the card is answered, and
  the turn shows the interrupt's outcome.
- Answers: allow, with `answers` added to the input, mapping each question to its chosen labels joined by `", "`
  (spike Q10). Free text is one element and goes as typed (spike Q12 §7).

**Every request gets an answer.** The CLI waits on a `control_request` for as long as it takes, so one Shuttle has no
card for (another subtype, a `can_use_tool` it can't read) gets an error reply at once, a line in the thread and a
`refused` entry in the drift record.

After a plain plan approval, the CLI reports the new mode in a `system/status` line. The first `init` line's
`permissionMode`, and every `status` line that names one, report the session's mode.

## Who refused

`ToolResult.refusedBy` says who said no to a call, and the row names them: "You denied this" (`user`), "Refused by
<agent>" (`agent`), "Refused by a hook" (`hook`) or just "Declined" (`unknown`). It is on the result, so it survives a
reopen when the agent's records hold it. `<agent>` is the engine's `displayName`, "Claude Code" or "Codex", as
everywhere the user reads it (`AgentNameTests`). Shuttle refuses no tool call by itself, only requests it has no card for.

- **Claude** writes it on the result: `user_reject` is the user, `config` the CLI's own rules, checks and Auto mode,
  `hook` a hook, anything else unknown. Live, a blocked call also gets a line from `system/permission_denied`; a saved
  session has no such line, so the mapper makes it from a saved `config` decision. With an `agent_id` the live line
  names the subagent, by what its task was started for.
- **Codex** says only `declined`. Live, the mapper knows which items the user said no to; one still being asked when
  its turn ended, or answered elsewhere, is unknown; the rest Codex refused itself. History can't tell, so
  there it is "Declined"; a call that Auto-review blocked is missing from it altogether (0.179.0).

A request that was answered no without a card is a line of its own (`NoticeKind.refused`), and Settings lists its name
([Drift record](#drift-record)). The line isn't saved: after a reopen only the list in Settings is left.

## Tool server questions

A tool server can ask the user something through the agent (MCP's `elicitation/create`). `ServerQuestion` turns it into
a card and the answer back, for both engines:

- **A form** is a question card, one tab per field, in the server's order where the agent passes it on (Claude's
  `property_order`), else the required fields first. Fields that aren't required say "Optional" and are left out of the
  answer when blank. A field's default is shown as "Suggested: …" and not filled in. A field with fixed choices takes
  no "Other". Declining a form is an answer to the server and leaves the reply running.
- **A form without fields** is a yes or no, as a tool card. A no stops the reply, as for any tool card.
- **A link** is shown in full, with a button that opens it in the browser. Only `http` and `https` addresses get the
  button. Opening it doesn't answer: some servers check at once whether the user is done, so Allow comes after.
- Anything else, such as Codex's confirmation with this device, is refused with a line.

The card names the server by the name the agent gives it, since the message is the server's own text. Claude's
elicitation carries no note with a no, so the card offers none (`ApprovalRequest.takesNote`).

Claude CLI 2.1.356 asks without being told that Shuttle can answer, and waits without a limit: with no answer it was
still waiting after 48 s. An error reply reaches the server as `cancel`.

## Tool server notices

A server that failed to start, or needs a sign-in, is named once per session (`NoticeKind.toolServer`).

- **Claude** lists every server's state in each `system/init`. All that are new in one of them share a line, so an
  account with several unconnected connectors gets one. The line gives no reason, because `init` has none.
- **Codex** sends `mcpServer/startupStatus/updated`, twice for a server that can't start and again for each thread, so
  the mapper goes by name. It gives a `failureReason` only for a sign-in that has expired. A server nobody has signed in
  to yet is told from one that is broken by its error text, "is not logged in".

A notice about a sign-in (`NoticeKind.serversNeedSignIn`) carries the agent's own names for the servers and shows as a
card (`SignInCard`): it asks, waits, says why it failed and says when the server is connected, always at the same height
so the thread doesn't jump. With several servers it opens the list instead ([Signing in to a tool server](#signing-in-to-a-tool-server)).

Codex starts its servers before the first message. Notices from before a turn wait for the next one, or they would
stand above the message, and a new session's empty view would be gone.

## Tool servers

The user knows them as MCP servers, and the interface calls them so. The design is
`docs/superpowers/specs/2026-12-28-tool-servers-design.md`; everything below was checked with Claude Code 2.1.358 and
Codex 0.180.0.

**Rules and choices.** An engine says for each server whether a new session has it (`ToolServer.startsOn`): connectors
and Artifacts don't, everything else does, and Codex's config decides for its own. Only the user's departures from that
are stored (`ToolServerChoices`), by the agent's own name for the server: per agent for new sessions
(`WorkspaceState.serverDefaults`) and per session (`SessionSettings.toolServers`). So a new server of the user's just
works and a new connector stays off. **nil is not an empty value:** a session from before this, or started in Terminal,
has nil, follows the rules alone and keeps Artifacts (`staysOnUnchosen`), so it doesn't change. Its first choice keeps
that (`startedUnchosen`), whether a list was read by then or not. A fork or sub-session copies its original's; `/clear`
and Change folder start from the defaults, unless the session never had a message.

**Claude.** `ClaudeServerChoices` turns the choices into launch settings, which are saved nowhere, so Terminal isn't
affected:

- A server that is off is in `deniedMcpServers`. The CLI takes one `--settings`, so all of a launch's settings go in it.
- Without a connector on, `ENABLE_CLAUDEAI_MCP_SERVERS=false` keeps the CLI from fetching any.
- With one on, the others must be denied by name, and one the user has just added is in no list yet. So
  `ClaudeEngine.open` waits until the CLI names its connectors, 3 s at most, and when one is there that nobody turned
  on, it closes the process and starts another with it denied, and waits for that one's names too. That happens before
  `open` returns: nothing was sent to the first process. The names come all at once, but not at a fixed time (0.2 s once, later than 0.6 s another time).
- `disableClaudeAiConnectors` in Claude Code's settings wins over all of it. Turn On in Settings takes the key out of
  `~/.claude/settings.json` and changes no other character (`ClaudeConnectorSetting`), after asking, since it also
  changes Terminal and other apps. If the user ticks "Keep them off in Terminal", it first adds
  `export ENABLE_CLAUDEAI_MCP_SERVERS=false` to the end of `~/.zshrc` (`ClaudeTerminalSetting`). That is offered only when
  zsh is the login shell and `~/.zshenv` doesn't move its files elsewhere.

**Codex.** `CodexServers.config` adds `mcp_servers.<name>.enabled` and `features.apps` to the thread's config. Codex
refuses to open a thread that names a server its config doesn't have, or a plugin's, so only names in `config/read` are
sent, at each open. If the config can't be read, the thread opens without the choices. A side question gets the thread's
own config, since its prompt cache depends on it, without a server that has left the user's config since. A subagent's
thread starts servers of its own, so their states don't count for the session's.

**A change in an open session** needs a new process with both agents. `model.waitsToRestart` says that the running one
was opened with other choices than the session has now, and such a session goes the way of an outdated one ([Idle
shutdown](#idle-shutdown)): suspended as soon as nothing runs in it, also right after an open or when a task ends, and
then opened again at once. The wait for a follow-up turn applies too. A process that finishes opening after its choices
changed is replaced before the messages that wait for it go out (`SessionController.replace`), so "new session, switch,
send" reaches the right one. Settings made after such a message still go out after it. Copies are left out of that: closing one early could leave a second copy behind.

**The list.** `Workspace.refreshToolServers` asks the engine for every server a folder could have, the ones that are off
included. It is asked only when the + menu's submenu or the Settings page shows, at most every 10 minutes, and kept in
`tool-servers.json`, which the next run shows at once and reads again, since it has no states and no icons. Claude needs a process of its own for that (`Purpose.servers`: no hooks, no message, nothing saved;
2 to 5 s). An open session answers for the servers it has, again every 500 ms only while one is connecting and the menu
shows. Decoders keep names, states and counts. An address is reduced to the site its icon comes from, and that and the
errors, which are cut to one line without addresses, stay in memory.

**A sign-in** is described under [Signing in to a tool server](#signing-in-to-a-tool-server).

**The estimate** is 0.6 tokens for each character of the tools' full names, plus the server's instructions once a
session has reported them (`mcpInstructions`). Against measured sessions it was off by 0 to 9%. The higher one is kept
while the number of tools stays the same, since a list read without a message doesn't know the instructions. Codex gets
none: all its servers together add about 1,300 tokens.

**Names and icons.** `ToolServer.shownName` takes the name of the app or the server when it is the id written properly,
else tidies the id. An icon (`ToolServerIcon`) is the one the server names, its Mac app's, or that of the site at the
server's own host, without `api.` and the like. No server has an icon or an address written into Shuttle: one without an
icon, such as Gmail, gets the placeholder. Only what is part of the agents themselves has a fixed name and site, Artifacts
and ChatGPT apps. `SiteIcon` asks the site itself, over https, without cookies, 8 s and 1 MB at most, and only when a list
or the thread's sign-in card is shown. `ToolServerIcons`
keeps them as 64-pixel files in `tool-server-icons` for 30 days, named by a hash of the server's id.

**What it costs** (2026-12-28, against commit 003e2de, medians of three runs of `scripts/perf.sh`): idle, streaming into
a long thread, switching sessions and sending are within the runs' own spread, and so is the peak memory (245 MB against
247). A new Claude session in this project starts with 40,656 tokens instead of 48,590, since Artifacts is off, is ready
as fast (1.1 s), and its process takes 214 MB instead of 219.

## Signing in to a tool server

Checked with Claude Code 2.1.358 and Codex 0.180.0 on 2026-12-28, against `scripts/cli/sign_in_server.py`. The agent
gives an address, Shuttle opens it in the browser, and the agent's own process takes the answer on a local port and keeps
the sign-in. The running session has the tools right after, so nothing restarts.

- **Claude:** `mcp_authenticate` answers with `authUrl`. Nothing says how it went: a refusal and a closed tab look the
  same, and only `mcp_status` shows success. So `ClaudeLiveSession.signIn` asks for the servers every second, for 5
  minutes at most, and Cancel is the user's way out. The reply also holds the attempt's one-time code, which the decoder
  drops.
- **A claude.ai connector** has `callbackExpected: false`: its address is on claude.ai, and the CLI hears nothing of the
  answer. Shuttle then sends `mcp_reconnect` every 3 seconds, which is refused without harm until it is signed in. Only
  the request was tested, since every connector of the account was already connected.
- **Codex:** `mcpServer/oauth/login` answers with `authorizationUrl` and a `loginId`, and
  `mcpServer/oauthLogin/completed` says how it went, also after a refusal or its own time limit (`timeoutSecs`).
- **Another try** while one waits is fine with both: each has its own address, and either one signs in.

A sign-in belongs to the agent, not to a session, so `Workspace.signIns` goes by agent and server. It runs in the
session's process, which isn't suspended meanwhile; a session without one is opened first, since only its process knows
the servers of its project. In Settings there is no session: Claude gets a process of its own that stays open until it is
over, since that process holds the local port, and Codex uses the utility connection. Afterwards every other open session
of that agent is told (`LiveSession.reconnect`): `mcp_reconnect`, or `config/mcpServer/reload`. Codex reports the sign-in
before it connects the server, so its session waits for that. A card says connected only by the session's own reading of
its servers (`SessionModel.connectedServers`), and a new notice takes that back.

`Workspace.signIn` opens `https` addresses only. No address is logged, stored or shown.

## Shuttle's tools

`ClaudeShuttleTools` is a tool server that runs in Shuttle. `initialize` names it in `sdkMcpServers`, and the CLI then
talks to it in `mcp_message` control requests: one JSON-RPC message each, answered with `{"mcp_response": …}`. Checked
with CLI 2.1.358:

- The CLI sends the server's `initialize`, `notifications/initialized` and `tools/list` around its own answer to
  Shuttle's `initialize`, and holds the first turn until they are answered. So these answers, and those to calls, go
  straight to stdin and never behind held lines.
- The JSON-RPC id can be 0 and comes back as it was. A notification has none; its answer carries 0.
- The model reads only the names and the server's `instructions` until it looks a tool up, except
  [the checklist](#the-checklist-tool), so the instructions say when
  to use each and the descriptions hold the rules.
- **No card of Claude Code's own.** Without a rule, a call brings up `can_use_tool` in Manual. `--allowedTools
  mcp__shuttle` allows the server's tools in Manual, Auto and Don't ask. The flag adds to the user's rules and can be
  repeated. In Plan the model puts the call in its plan instead.
- **A call can wait for hours.** `MCP_TOOL_TIMEOUT` is about 28 hours by default and stays as the user has it. The CLI
  also gives up on a server inside an app that says nothing for `CLAUDE_CODE_SDK_MCP_TOOL_IDLE_TIMEOUT` ms, checked every
  30 s. The documentation doesn't name that variable, so sessions with the tools set it to 0, which turns it off. Shuttle
  has no timer of its own on a call.
- An interrupt, or a limit, ends a call with `notifications/cancelled`, whose `requestId` is the call's JSON-RPC id. The
  open request is then never answered. `control_cancel_request` is taken the same way. Closing or losing the process
  withdraws every open call.

Every session gets the server and the rule, with the checklist. Only one opened with a `familyRole` gets the family's
tools; a session without a folder never does. The variable goes with them, and with [the Mac's
apps](#mac-apps-for-claude). The short processes that read the catalog or the defaults get nothing. `--replay-user-messages` goes to every session that takes
messages, also without a folder: it is the only way to see another session's message live. It also echoes Shuttle's own
answers to the CLI's requests, whose ids nobody waits for.

The echo of another session's message opens the agent's turn, since that turn can fail before its first reply. It comes
when the CLI takes the message up (checked with 2.1.358): after a running tool call, inside the turn; or after the
`result` of a turn that only writes, and then with a `result` of its own.

A message with `isFromUser` false opens an agent turn. When the CLI starts on it the mapper reports
`startedForAgent`: `started` would tell the controller that the turn answers the user. The turn keeps the
message's id, live and from history.

## Auto mode without its check

Auto mode has a check on each risky call. Where that check can't run, the CLI refuses the call, unless the host sent
`askWhenAutoModeCannotCheck: true` with `initialize`: then the call comes as a prompt with `auto_mode_unchecked`.
Shuttle sends it. The card says why it asks and offers no session rule and no mode, because the CLI drops both from the
answer to such a call. A check that times out or fails is still refused by the CLI, and so is every unchecked call when
the user has custom block rules.

Not verified against the CLI: `initialize` takes any value for the key without a word, and nothing here can make the
check unavailable. The name is the one in the Agent SDK's documentation (0.3.339) and in the CLI itself.

## Approval cards

`ApprovalView` shows one pending request as a tool, question or plan card. The choices and what each sends live in
`ApprovalChoices` and `QuestionDraft`/`QuestionFlow` (pure, tested); the views only draw them. The titles and mode ids
of the choices that switch modes come from the request (`ModeSwitch`), so ShuttleUI holds no mode id.

Every card starts with a small symbol in a thread color and its title in SF Rounded (`CardHeader`): the tool's kind in
orange, a question in teal, a plan in red. Return's choice is a pale row (`returnChoice`) with its key badge filled with
the accent, and a picked answer is gold. The two fills are close in lightness, so nothing but Return's choice gets a
filled badge.

Tool card, numbered in this order (a row is left out when it doesn't apply):

| Choice | Key | Sends |
|--------|-----|-------|
| Allow | 1, Return | `.allow` |
| Allow for this session: `<sessionRule>` | next digit | `.allowForSession` (only when `sessionRule` is set) |
| `switchMode.title` | next digit | `.allowAndSetMode(switchMode.modeID)` (only when `switchMode` is set) |
| Choose a folder…, Choose another folder… | its digit | `.deny(note, interrupt: false)` with the folder (only without a project folder: "Approvals without a folder") |
| Deny | last digit, Esc | `.deny(nil, interrupt: true)` |
| Deny with a note | Tab or the chevron, type, Return | `.deny(note, interrupt: false)`; a blank note is a bare Deny |

Return and the digits answer only once the card has been up for a second, the other keys after 300 ms
(`ApprovalKeyRouter`): with an empty message box they go to the card, and a Return meant for a message, or the "1" of a
numbered list, could allow something nobody had read. A card that comes up within 300 ms of a digit the last card took
gets digits after 300 ms, whether it was waiting already or came just then: the reader is answering cards, and both look
the same. Without that, a digit that comes too early is typed, and a box with text in it keeps every later key from the
card, which would break answering several in a row. A card that has the focus itself waits the same second for Return;
digits there can't be the start of a message.

Esc with the note open still sends a bare Deny and drops the note, as the terminal does. Allow is filled as
Return's choice only while the note is closed; with it open, Return sends the note. The summary is monospaced
for command tools (and when the thread's tool call is not passed); other tools show their full input in a "Full
input" disclosure when the call carries one. The session rule's backticked spans show as inline code. The note
fields read "Tell <agent> what to do differently" and "Tell <agent> what to change", with the agent's display name
passed in (`ApprovalView(agentName:)`), so ShuttleUI never names an agent. Only 1–9 are keys; a choice or option
past the ninth is picked by click.

A command that doesn't fit its block has a line under it with its number of lines, since a scroll bar that hides leaves
nothing to show that the part that matters may be below.

A tool card whose request has a `requester` (a subagent asks) says "Asked by <requester>" above the detail and takes no
note: the session's own agent would get it, not the one that asked. Its Deny row has no chevron and always sends the
bare Deny, and Tab is used up without doing anything, so it types no tab into the message box. A question card says who
asks the same way; a plan card doesn't.

With several questions the title is "Question" with "1 of 2" beside it, and "Your answers" on the last tab; a single one
shows its header. A step comes in 26 pt from its side with a fade. The view stays the same one, so an open "Other" field
keeps the caret, and keys and clicks go to the new step at once.

Question card: one tab per question (its header, else "Question N") with a check once answered, then "Submit".
Digits pick an option; the digit after the last option opens "Other". A single-choice pick moves to the next tab, and
with only one question it answers at once. Multi-select digits toggle, and Return or "Next" moves on. On the Submit
tab, 1 or Return sends `.answer` (question text → picks in option order, then the trimmed Other text), 2 goes back.
A question without options shows its field at once. An optional question (`isOptional`) can be passed over with Return,
a second click takes its pick back, and it is missing from the answer when blank. A secret one (`isSecret`) is typed
hidden and shown as dots on the Submit tab.
Single-choice: a pick clears Other, non-blank Other clears the pick. Esc or "Decline" sends
`.deny("The user declined to answer.", interrupt: true)`. ←/→ move between tabs while the card has focus.

Plan card: the plan as markdown (scrolls past 360 pt), which starts open and folds to the title with the chevron, then
one row per `approvals` entry, each its title and `.allowAndSetMode(modeID)`. The feedback field with "Keep planning"
sends `.deny(note, interrupt: false)`; "Keep planning" with a blank note sends "Keep planning." instead. Typed feedback
is never dropped for an approval: Return and Esc send it wherever the focus is, and a digit while the field holds text
but not the caret focuses the field instead of approving. Return with a blank note in the field does nothing; Esc with a
blank note sends "Keep planning.".

Keys reach a card while it has focus (a click on it) through `onKeyPress` (key-down only, no repeats), and from the
message box through `ApprovalKeyRouter.handle(_:isRepeat:)`: the box forwards digits, Return, Esc and Tab while it
is empty and uses the key only if `handle` returns true. A repeat is swallowed while a card is on screen, so a held
Return can't answer the requests queued behind the first one. While a card is too new for a key (counted from when its
owner attaches; the waits are above) `handle` returns false, so a late Return stays an empty send and a digit that starts
a message is typed; the clock is injectable for tests. A card answers once; a second press or click before
it is removed does nothing. Return or Esc in a card's text field can arrive twice (the field's submit and the card's
key handler), so each card handles a given key event once (`KeyEventGate`).

**One Escape does one thing** (`EscapeOrder`): it closes the command list, else goes back one step in the right panel,
else answers the approval. Denying stops the agent's work, so with a detail open it takes a second press. The message
box and the cards ask before they use the key, through `panelBack` from the environment, which goes back and says
whether there was anything to go back from. It is a closure over `PanelDetails` and not a flag, because the router keeps
a card's handler from the moment the card appeared and would keep that moment's flag with it. A card asks after
`KeyEventGate`, or an event that arrives twice would go back and then deny.

With neither of them focused, or a focused view that has no use for Escape, the key reaches the detail's Back button by
its `.cancelAction` shortcut. Open menus, the search window and sheets take the key before the window sees it.

A held Escape counts once. Its repeats come by three ways: the box passes the flag on, a card's text field runs its exit
command again for each one, and a focused card leaves them to the Back button. So the cards and the button read the flag
from the app's current event (`EscapeOrder.isHeldKey`).

A card's text field keeps the caret it is given. AppKit hands the caret to a clicked field before SwiftUI's focus
state reports it, so the card's own click and key handlers look at the window's first responder (`CardAnchor`):
while a field editor inside the card holds the caret, a click never moves focus to the card and the card's key
handler ignores every key, so typed digits stay text and Return and Esc reach the field's own submit and exit. The
field's submit answers as the field: the plan's typed feedback, the Deny note, the Other text. A field opened by a
key (Tab, the Other digit) asks for focus again when it appears, since a focus request made in the same update that
adds the field can miss it.

Heights: the plan text shows at its natural height up to 360 pt, a question with its options up to 360 pt, a tool's
summary block up to 8 code lines and its full input up to 200 pt, each scrolling beyond (`ApprovalScrollBlock`, whose
layout asks the scroll view for its content's height in the same pass; measured a step later, a new card had three
heights before it stood still). When the card is offered less, these blocks give way first, but never below a floor (100
pt of plan or question, 4 code lines, 60 pt of input, or the content's own height when smaller), so the choices stay on
screen and opening the Deny note adds its field without shrinking anything above it. A stack gives each of two flexible
children half its height before the rest, so with the thread and the composer column as plain siblings a long plan stays
near its floor in windows under about 1,000 pt; `.layoutPriority(1)` on the composer column lets the card take its full
height (measured: 584 pt card at 900 pt, 520 pt at 650 pt).

### Cards that rise and sink

`ApprovalStage` holds the place above the message box. A new card has its full height at once and is drawn 26 pt lower
and clear, then rises with `move`, cut off at the message box's top edge. It takes clicks from the first moment, where it
will stand; keys keep their waits.

- **Answered or withdrawn, the card itself sinks**, for the 0.32 s of the move. A still picture is too slow (see [Panel
  moves](#panel-moves)). The thread gets the room back at once, and the card is drawn over it (`StageLayout`). It is out
  of reach: disabled, hidden from VoiceOver, and detached from the key router as it starts to sink (`isCardLeaving`), or
  it would swallow the keys typed next.
- **Every visit is a new card**, also with the same request id: an agent that turns an answer down asks again with it,
  often while the answered card still sinks. The router knows a card by an id of its own, for the same reason.
- **The next waiting card** stands where the last one stood, with no trip down and up; what is in it fades in
  (`replacesACard`).
- **The thread moves with a rising card.** `EndRide` scrolls a reader who is at the end there with the same curve. See
  [Following the thread](#following-the-thread).
- With Reduce Motion only the fades stay.

Built from the terminal capture (`docs/spikes/2026-12-claude-terminal-prompts.md`), not the Claude desktop app,
which could not be driven. Guesses about the desktop app's cards, for Chris to check:

- Button wording ("Allow", "Deny", "Approve …", "Keep planning", "Decline", "Other", "Plan" as the plan card's
  title) and the row-list layout with digit badges.
- The Deny note opened by a chevron beside Deny; the terminal has no chevron, only Tab. No note on Allow (the terminal
  has "Yes, and tell Claude what to do next").
- "Allow and switch to Accept edits" on a file prompt answers on its digit; the terminal binds it to Shift+Tab.
- Plan Esc keeps planning (with the typed feedback, if any) without ending the turn; the terminal's Esc rejects the
  plan and ends the turn.
- No "approve with this feedback" (the terminal's Shift+Tab on the plan note) and no plan-file name or editor link.
- Question Return on an unanswered single-choice tab does nothing (the terminal has a highlighted row to pick).
- "Cancel" on the Submit tab goes back a tab; the terminal's Cancel was never pressed.
- A bare Deny always ends the turn, also for a subagent's prompt, where the terminal did not end the main turn.
- File prompts show the path only: the request carries no content or diff, where the terminal shows both.

### The sub-session card

`SubSessionCard` shows the title, the model when the user named one, and the brief as a plan shows. "Start" (1, Return)
sends `.allow`. "Not now" (2, Esc) sends `.deny(note, interrupt: false)`, with a nil message without a note: the agent
goes on either way. Tab or the chevron opens the note, and once it is open Return and Esc both send it.

## Edit cards

An edit's card shows the change in place of the path. The engine puts it in `ApprovalRequest.changes`, one
`ProposedChange` per file, and the card draws them (`ProposedChangeRows`, `ProposedChangesView`), with the file's name
pinned while its lines scroll. A request without changes shows its summary, as before.

There are no line numbers: Claude sends only the old and the new text, not where it is.

- **Claude** (`ClaudeProposedChange`) reads the tool's input. The old and the new text are compared line by line, up to
  2,000 lines in all, beyond which every old line counts as removed. `Write` sends only the new content, so the engine
  looks whether the file is there (`FileLookup`): "New file" if not, else "Writes the whole file", also for a path it
  can't look up. A
  notebook edit names its cell's fate and shows the new source, since the old one isn't sent.
- **Codex** sends a diff with the `fileChange` item that starts before the request. A diff that can't be read is shown
  as sent. Codex 0.180.0 calls it `add`, or a move, also when a file is already there, and writes over it: the card
  looks and says so. A missing line break at the end of a file has a line of its own, since the lines around it can be
  the same.
- **Without a folder** the paths are the full ones, as in the summary.

## Approvals without a folder

`SessionController` applies `NoFolderApprovals` when its request has `hasNoFolder`, to each request before the model
sees it: it adds where a save goes, and full paths. A session with a folder is never touched. The engines say what a
request is (`toolKind`) and which files it touches (`files`). Which requests come at all is up to the permission mode,
as in a project (see [No folder](#no-folder)).

| Request | Card, in order |
|---------|----------------|
| Change to files that all exist | Allow, Deny |
| New file elsewhere, or a command | Allow, Choose another folder…, Deny |
| New file in Shuttle's own folder | "No folder chosen yet", then Choose a folder…, Allow, Deny |
| Anything else | Allow, Deny |
| Any of these from a subagent whose engine names it | The same without the folder choice, since no note reaches it |

A detail that only repeats the card's summary is left out, both compared trimmed: Claude's description of a Write can
be the file's absolute path.

"Allow for this session" and a switch to another mode are there too, between Allow and Deny, when the agent offers them. A
plan's card is the same as in a project.

A file that is there has its place already, also in Shuttle's own folder, where it is only because a save there was
allowed. A request counts as such when every file it names is there as it comes in, so a move to a new path keeps the
folder choice.

A file card's summary is every full path, one per line, "." and ".." taken out and links left as they are. A request that
touches several files counts as Shuttle's own folder when one of them does. That is decided on real paths
(`FilePath.leads`): a relative path starts at the own folder ("~name/…" too; Claude's "~/…" is the home folder), every
link is followed, also a parent's and one whose target doesn't exist yet, and case counts only where the volume says so.
".." is tried both before and after following links, because tools differ in that, and either one landing in the own
folder is enough. An edit whose files the engine can't name counts as elsewhere. A command isn't judged at all: Shuttle
can't tell reliably where it writes.

The chosen folder is a Deny with a note (`NoFolderApprovals.save(in:)`), and the agent asks again with the new path.
The note doesn't tell it to ask, since a mode that showed the card asks again anyway. With "Ask again before you write there." in
it, the agent first asked in words after every refused save (Claude 4 of 4, Codex 4 of 4), so the user answered twice.
Without it Claude never did (0 of 4), and Codex sometimes (2 of 9). Codex gets the note as text, so a reopened Codex
session shows it as a message.

While the folder panel is open the card takes no answer, whatever the key comes through, and it says every key was used so
that none ends up in the message box. The panel opens only after the key that asked for it is up (`HeldKey`): the repeats of
a held Return would go to the panel and press its default button. A key that isn't up after 3 seconds opens no panel and
the card takes answers again. The wait and the panel run in the card's own `.task`, so they are cancelled with the card:
the panel closes when the request is withdrawn or another session is shown, and nothing chosen after that is used.
`SessionController.respond` also drops an answer to a request that isn't pending, so none reaches a session that ended.

## Opening a session

`ClaudeEngine.open` launches the CLI with `--allow-dangerously-skip-permissions`, so "Bypass permissions" can be chosen
in place later (without it `set_permission_mode bypassPermissions` is refused); the flag alone changes nothing the
agent does.
Each extra folder goes out as `--add-dir` (see [Extra folders](#extra-folders)).

The first stdin line is `{"type":"control_request","request_id":"shuttle-initialize","request":{"subtype":"initialize"}}`,
queued in `ClaudeLiveSession.init` before the session is returned, so nothing can be written ahead of it. Nothing
waits for its reply: messages and controls written after it go out at once, and the CLI answers them in order (spike
Q12 §2). Its id is outside the `shuttle-<n>` counter. The pump routes its reply by that id:

- success: its `current_permission_mode` becomes `.permissionModeChanged` (the wire's `default` stays `default`), the
  models and commands `.catalog` (see [Catalog from initialize](#catalog-from-initialize)) and its `fast_mode_state` a
  `.fastModeChanged`; then `get_settings` goes out (see
  [Starting from the user's settings](#starting-from-the-users-settings)), then `get_usage` and its plan name (see
  [Plan usage from the CLI](#plan-usage-from-the-cli));
- an error: nothing is emitted, and the catalog stays the bundled one;
- no reply at all, or a failed write: nothing is emitted, and the session goes on as before.

When the request asks for fast mode, `apply_flag_settings {"fastMode":true}` (`shuttle-1`) is written right after
`initialize`, in the same `init`, so it reaches the CLI before the first message and before any later fast mode
control (the CLI answers in order). It has no waiter, so its reply is ignored. The order was checked against the fake
CLI only, not live. When the request leaves fast mode unset, the user's settings decide (see
[Fast mode](#fast-mode)).

The reply also holds `account` and `stored_login_organization_uuid`. Shuttle decodes only `models`, `commands`, the
fast mode keys, `current_permission_mode` and `account.subscriptionType`, and logs nothing from it.

Tests that build `ClaudeLiveSession` directly don't send `initialize`; `ClaudeEngine.open` always does.

## A session that can't open

macOS reports a missing working folder and a missing program alike (`NSCocoaErrorDomain` 4 with a path). So once an open
has failed without words of the agent's own (a `LocalizedError`, such as a missing CLI), `SessionController` looks for the
folder itself and says that it can't be found, for every agent. A session with history can't change its folder, so the
text doesn't offer that; the start page has "Change folder" beside it. The next message tries again, so a folder that is
back works.

Errors of the system show their `localizedDescription`: described as Swift does, they read "Error Domain=…".

## Catalog from initialize

`initialize.models` (spike Q12 §9) becomes `EngineCatalog`: entries without `overflow: true` (the CLI's own split,
Q14 §9) are `current`, the rest `more`, in the CLI's order. The `default` entry is dropped: it is the same model as one
of the aliases, and keeping it would make "Default (recommended)" the name the picker shows for `claude-opus-5-5`
(`model(matching:)` finds the first entry with that resolved id). The first current entry whose `resolvedModel` equals
`default`'s is marked recommended. A `null` flag counts as false. No model gets a `defaultEffort`: the CLI reports
none per model, only the session's effort (`get_settings`). A reply with no model gives no catalog.

`initialize.commands` become `SlashCommand`s with their description, argument hint (empty counts as none) and aliases,
all available. Each gets a `group`: `builtin: true` is `.command`, `source: "synced"` (a skill synced from claude.ai) is
`.skill` even with a qualified name, any other qualified `<plugin>:<name>` is `.plugin`, anything else `.skill`. The
reply does not list `help`, `status`, `permissions`, `memory` or `add-dir`, so the bundled entries for them (marked
unavailable) are added after the reported ones, unless the reply lists that name itself.

A `system` line with subtype `commands_changed` carries the session's whole command list in the same shape (plus
`source`, `plugin` and description hints Shuttle ignores). The CLI sends it unprompted when a skill file appears in
the project, even with no message sent; neither `/reload-skills` nor `/reload-plugins` was seen to produce it on its
own (`/reload-plugins` gives only an `init` line with names; capture, CLI 2.1.353,
`.superpowers/spikes/runs/p6t3-reload/capture/`). The mapper builds the commands as from
`initialize`, keeps the models, and emits `.catalog` when the list changed. So a session's commands follow its own
folder while it runs.

The commands Shuttle acts on itself carry an `action`, set by name wherever the engine builds a command (bundled,
`initialize`, a new name from `init`; never a qualified `<plugin>:<name>`): `model` `.chooseModel`, `fast`
`.toggleFast`, `permissions` `.openPermissionModes`, `help` `.openCommandList`, `add-dir` `.addFolder`, `clear`
`.newSession`. `add-dir` is bundled as unavailable so that it routes; it is not in the reply and never autocompletes.
Each `init` line lists command names only (`slash_commands`), and some synced skills appear there qualified
(`<plugin>:<name>`) where `initialize` gives them bare. So the names of every `init` are laid over the catalog's
commands: a known name keeps its entry, a qualified name that is no entry of its own takes the bare entry's summary and
hint, a name not in the list is dropped unless Shuttle marks it unavailable, and a new name gets an entry with an empty
summary (group `.plugin` when qualified, else none: a bare name alone does not say). An updated `.catalog` is emitted
only when the list changed. Before `initialize` answers, the bundled catalog is the base.

An entry that `init` qualifies takes the group `.plugin`, unless it is a synced one, which would otherwise move from
"Skills" to "Plugins" after the first message: the CLI gives most synced skills bare in `initialize` (Q15 §5).
`SlashCommand` has no source, so the mapper keeps the synced names from the last `initialize` or `commands_changed`.

`ClaudeBundledCatalog` has no models: until a session reports, the picker offers the last catalog the CLI reported
(saved by the workspace), or nothing. Its commands are the ones Shuttle must know before any report: `help`, `status`,
`permissions`, `memory` and `add-dir`, marked unavailable (they answer "isn't available in this environment" under
`-p`, Q12 §3), and the three that map to Shuttle's own actions, `model`, `fast` and `clear`. Those three back up a
session's catalog that an `init` line thinned out, so `/clear` never reaches the CLI (see [Composer](#composer)); its
`clear` carries the aliases `initialize` reports for it (`reset`, `new`), so they route to a new session in a folder
no session has reported for yet.

`ClaudeEngine.catalog(in:)` launches the CLI in the folder as `open` does (no resume, a fresh session id) for the
purpose `.catalog`: only `initialize` is written, no `get_settings`, `get_usage`, `get_context_usage` or fast opt-in. It
waits at most 30 s for the reply, less when its task is cancelled, closes the session on every path, and throws
`catalogUnavailable` when the reply failed, listed no model, or the CLI ended first. No message is sent, so the CLI
saves no session.

## Fast mode

There is no flag and no `set_fast_mode` control. `apply_flag_settings {"fastMode":true|false}` turns it on or off for
this session only (spike Q12 §4). The state comes from `fast_mode_state` and `fast_mode_disabled_reason`, which the
`initialize` reply, every `init` line and every `result` line carry:

- no reason: on when the state is `on`;
- `extra_usage_disabled`: off, with "Fast mode needs extra usage turned on for this account.";
- any other reason (`sdk_opt_in_required` means only that it was never turned on): off, with no text.

The mapper emits `.fastModeChanged` only when that pair changes. A successful `.setFastMode` control yields nothing:
the CLI accepts the flag even when the account can't use fast mode (Q12 §4), so the state shown is only ever the one
the CLI reports next.

Under `-p` the CLI never turns fast mode on by itself, even when the user's settings say `fastMode: true`
(`initialize` says off, `sdk_opt_in_required`; Q14 §8). So when the request leaves fast mode unset (nil) and the first
`get_settings` reply says `effective.fastMode: true`, the session sends the same opt-in as at open, once, as an
unwaited control (Chris: a new Claude session follows the user's `fastMode`). A request that says `false` sends
nothing; one that says `true` already sent it at open; a `.setFastMode` control performed before the reply arrives
wins, and the settings' preference is then ignored. The re-read after a model change never sends it.

A session opened by a send writes its message right after `initialize`, before `get_settings` even goes out, so the
first turn would start without the opt-in. So while the request leaves fast mode unset and the open-time
`get_settings` reply is outstanding, `ClaudeLiveSession` holds user lines in order (`send` returns at once, without
waiting for the write). A control or approval reply made after a held line is held behind it, so the send order
stays as made; one made with nothing held goes out at once, as before. The held lines go out on the settings reply
(after the opt-in when it is sent) and once the servers are connected (see [The first message waits for the
tools](#the-first-message-waits-for-the-tools)), on an `initialize` failure, at close or the session's end, or 3 s after
the first was held. The CLI answers `get_settings` within milliseconds of `initialize` (Q14 §2), so for the settings a
held message normally waits about the 0.14 to 0.38 s the two replies take.

## The first message waits for the tools

The CLI connects its MCP servers after it has started, and a message that comes first starts its turn without their
tools. In a resumed session that also costs tokens: the CLI tells the model that the tools it knew are gone, and with
the next message lists them again with their servers' instructions. Both stay in the conversation. With five servers,
which take 1.1 to 1.4 s (CLI 2.1.356), a message sent right after `initialize` added 1,500 to 5,000 tokens over the
first two messages after a resume; one sent once they were connected added about 80. The rest of the conversation comes
from the prompt cache either way, for an hour, so closing an idle process costs no tokens by itself.

Only a session whose request sets fast mode sends that early. In the others the message waits for the settings and then
in the CLI's own queue behind `get_usage` and `get_context_usage`, which take about as long as the servers, so they lost
0 to 260 tokens. That was luck, not design.

So `ClaudeLiveSession` holds the first user line of a process, behind the wait for the settings, until `mcp_status`
names no server as `pending`. It asks only once a line is held, again 100 ms after an answer that names one, and never
after the first line went out: servers that connect while the user still types cost one quick question. A failed server
or one that needs a sign-in is not waited for. An error answer releases the line, and so does the 3 s limit, so a server
that never connects delays a process's first message and no other. The reply holds each server's configuration, which
can name secrets; `NarrowServersReply` keeps the `status` alone.

## Starting from the user's settings

A session launched without the user's choices passes no `--model`, `--effort` or `--permission-mode` (Chris: defaults
come from the user's own config) and learns its starting values from the CLI, which has already merged every settings
source for the folder (spike Q14):

- **Mode:** `initialize.current_permission_mode`. `get_settings`'s `effective.permissions.defaultMode` is not the live
  mode (it ignores a refused project bypass), so it is not read.
- **Model and effort:** `initialize` has neither. Right after a successful `initialize` reply the session writes
  `{"type":"control_request","request_id":"shuttle-settings-<n>","request":{"subtype":"get_settings"}}`, unwaited and
  off the `shuttle-<n>` counter and the control waiters, as `get_usage` is. Its reply's `applied.model` (a resolved id)
  becomes `.modelChanged` and `applied.effort` `.effortChanged`. A failed or missing reply emits nothing.
- **After a model change:** the CLI moves effort with the model and says nothing (`set_model` answers `{model}` only,
  Q14 §3), so every successful `set_model` reply is followed by another `get_settings`, whose `applied.effort` becomes
  `.effortChanged` (its model is not re-emitted: the `set_model` reply already named it, and in plan mode the setting
  can differ from the model a turn really uses, Q14 §5).

The reply holds the user's whole merged settings (hooks, env, rules, file paths). `WireControlResponse` decodes a
`shuttle-settings-` reply with `NarrowSettingsReply`, which keeps only `applied.model`, `applied.effort` and
`effective.fastMode`; nothing else is stored, emitted or logged. Until the replies arrive (0.14 to 0.38 s after spawn)
the session has reported no model, effort or mode. A value the user picked still goes out as a launch flag, and the CLI's
answer confirms it.

**Without a session.** `ClaudeEngine.defaultsInEffect(model:)`, which Settings shows, asks the same two questions of a
CLI launched in the home folder for the purpose `.defaults`, with `--model` when a model is given. It takes the mode
from `initialize`, and model, effort and fast mode from `get_settings`; a missing `effective.fastMode` is off. The
values are what the CLI says it will use, not what the settings file says: the file can name an effort the CLI replaces
for the model. It writes those two requests and nothing else, no usage, context or fast opt-in, sends no message, so
nothing is saved, waits as `catalog(in:)` does and closes the process on every path. An error to either request, an
early exit or no answer gives nil.

## The mode of a saved Claude session

`--resume` restores a session's model, but takes the mode from the settings again (spike Q14 §6), with one exception
found on 2.1.358: a session left in Plan comes back in Plan. The history alone can't tell. Its last message can say
"plan" though the plan was approved in that very turn, and then the settings decide; a mode changed after the last
message isn't in it at all, and Plan comes back. A copy (`--fork-session`) never gets Plan back.

So `ClaudeEngine.modeInEffect(of:in:)` asks the CLI. A launch with `--strict-mcp-config`, `--settings
{"disableAllHooks":true}` and `--no-session-persistence` (`Purpose.mode`) runs no hook, starts no server and writes
nothing. It reads `current_permission_mode` from the `initialize` reply, sends nothing else and closes.

- **The user's last message was in Plan** (`ClaudeLastMode`): asked with `--resume` about that session, about 0.6 s.
- **Any other:** asked about the folder, 0.1 to 0.5 s. `ClaudeFolderModes` keeps the answer for a minute: going through
  a folder's sessions asks once, and a changed setting shows soon. A failed reading isn't kept, and a new CLI version
  forgets them all.

**Never looser than shown.** The settings can change between that answer, or an idle shutdown, and the next message. So
a resume that names no mode passes the one the user saw (`SessionRequest.shownPermissionMode`) as `--permission-mode` if
it is a strict one: Plan, Manual or Don't ask. The others are left to the settings, which may have become stricter. It
stays out of the request, so it isn't saved as a pick.

A new session needs none of this: its process opens with it and reports the mode.

## Extra folders

Extra folders go out as `--add-dir <path>` at launch and, in place, as
`apply_flag_settings {"permissions":{"additionalDirectories":[…]}}` with the **whole** list, because each call
replaces the list rather than adding to it, and `[]` clears it (spike Q12 §5). The `add_directory` control is for
cloud sessions only. The CLI forgets folders added in place when it resumes, so the list lives in Shuttle's request
and goes out as `--add-dir` on every launch. A successful control yields `.extraFoldersChanged` with the list sent;
each `init` line's `additional_directories` confirms what is in force, emitted only when it differs.

The control can't take away a folder the process got as `--add-dir`: the CLI answers success, `get_settings` shows the
shorter list, and the folder stays open (Q15 §3). So the session keeps the folders it was launched with, and a list
that lacks one makes `perform` throw `RequiresReopen` before anything is written; the controller then reopens the
session without the folder (see [Controls before the first message](#controls-before-the-first-message)). A folder both
launched with and sent live counts as launched. Paths are compared with symlinks resolved, and the session's own folder
never counts, because the list never names it. `--add-dir` stays at launch because only it loads a folder's own skills.

## Worktrees

Shuttle follows git worktrees and never makes, merges or removes one: the agent or the user does. A session's
`request.folder` stays its project's folder, which its history is filed by. Where the agent works is
`SessionController.workFolder`: the folder chip and its menu, Run, links to files, the paths in the thread and the
approval cards use it.

**A Claude session that moves.** Claude has tools for it (`EnterWorktree`, `ExitWorktree`), and their results name the
new folder (`worktreePath`, `restoredCwd`), so Shuttle follows in mid-turn. Every turn's `init` line also has the `cwd`,
which covers a resume, a worktree entered with `git worktree add` and `cd`, and a worktree that is gone. A `cd` into a
subfolder changes the `cwd` too, so a place counts only when `GitCheckout` finds it in another worktree of the project's
own repository. It looks for `.git` going up from there: a folder in the main checkout, a file with `gitdir:` in a
worktree (and in a submodule, which is passed over). No git process runs, and the disk is read only when the CLI names
another place than last time. A saved session is where the last line with a `cwd` says, subagents' lines left out. A
fork starts in the project's folder, as the CLI does (tried with 2.1.358).

`SessionModel.folders` keeps where the agent works now, then where it worked before. A link without a full path opens the
first of them that has the file, so an older reply's link still works after a move; when several have it, the current one
wins. Edits in any of them count, also when a worktree is among temporary files. `CommandRuns` tells runs apart by
folder, so the same command in a worktree is a run of its own.

**A worktree as a project.** This is the way for Codex, which has no tool to move a thread. `Project.mainFolder` is the
repository's main folder, set only when the project is the worktree itself: a folder inside one can be missing just
because another branch is checked out. It is found when the project is added and once per launch, off the main actor, and saved, since
it can't be found any more when the worktree is gone. The sidebar, search and the chip show "Shuttle · fix-login".

**A worktree that is gone.** Claude goes on in the project's folder by itself when a session it had moved is resumed. A
session whose project is the deleted worktree is opened in `mainFolder` (`SessionRequest.standInFolder`): Claude's process
starts there, and Codex gets it as `cwd` in `thread/resume`, without which the thread would come back in the missing
folder. The permission mode shown before it opens is read there too, since each folder can have settings of its own. Both keep the session filed under the old folder, so it stays in its place in the sidebar. A new session or a
copy gets no stand-in and says that the folder can't be found: it would be filed under the main folder and disappear
from the project it was started in.

## Folders nobody trusted yet

In a terminal, Claude Code asks "Do you trust the files in this folder?" before it uses a folder's own settings. Under
`-p`, which is how Shuttle starts it, that question is skipped and the settings are used at once: with Claude Code
2.1.358 a `SessionStart` hook in `.claude/settings.json` and a server in `.mcp.json` both ran in a folder nobody had
trusted, before any message was sent. A cloned repository could so run commands by being opened. Shuttle starts Claude
there for more than sessions (the catalog at launch, modes, the list of servers), so every launch is covered.

- **What counts as trusted** (`ClaudeFolderTrust`): the folder or one above it has `hasTrustDialogAccepted` in the
  `projects` of `~/.claude.json`, where Claude Code's own dialog writes its answer (a folder under a trusted one is
  never asked about there either), or the user said yes in Shuttle. Shuttle's answers are in
  `trusted-folders.json` in its own folder: `~/.claude.json` is Claude Code's and is rewritten all the time, so Shuttle
  only reads it. The home folder is never recorded there, so it counts as trusted only through Shuttle's answer.
- **Until then** every launch in the folder gets `--setting-sources user`: the user's own settings load, the
  project's and the local ones don't, and neither do `.mcp.json` or the folder's own commands and skills (tried with
  2.1.358; the catalog lists neither). Its `CLAUDE.md` is still read. Sessions without a folder always get the flag.
- **The question** (`Workspace.considerTrust`, `FolderTrustAlert`) comes when a session in the folder is selected, and
  only if the folder has a `.claude` folder or `.mcp.json`, so a folder with nothing to lose never asks. It names the
  whole path, since a yes covers the folders inside it too, and "Don't Trust" is the default button. Both answers are
  kept and neither is asked for again. A no can be turned into a yes by running `claude` in the folder once and
  accepting its question. A session that was already open when the answer came keeps what it started with until it
  opens again; the mode a folder's sessions start in is read again at once (`ClaudeFolderModes.forget`).
- **Tests** that run the real CLI in a scratch project give the engine a state file that trusts every folder
  (`everythingTrusted`), since their project's skill, command, mode and servers are what they check.
- **Codex** needs nothing from Shuttle: it loads a project's `.codex` config, hooks and exec policies only for a
  project marked trusted in `~/.codex/config.toml`, also under the app server (read in its source, not tried).

## No folder

`SessionRequest.hasNoFolder` opens a session that belongs to no project; `folder` is then only where the process runs.
Extra and removed folders are left out, and a live session throws for a list with a folder in it before anything is
written. An empty folder list does nothing.

**The permission mode is the user's own**, as in a project. Until 2027-01-01 such a session could only run in Manual or
Plan (Claude) and Read only or Plan (Codex), whatever Settings said, and no card offered "Allow for this session". That
made sure no file was saved without asking where, at the price of a card for nearly every command. Chris: "it's time to
reverse it--it's unusable". Now only the instruction asks where a new file goes, so in a mode that doesn't ask, an agent
that ignores it can save a file unasked. Sessions from before the change have the old forced mode saved like a pick, so
they keep it until another is picked.

**Claude** (`ClaudeNoFolder`) is launched with `--settings` that always allow `WebSearch` and `WebFetch`, and the
instruction to ask where to save in `--append-system-prompt`, at every launch, resumes included. Without the setting
Manual asked before every search. The setting also holds for a subagent: the main session may have no `WebFetch` of its
own and hand a page to a `web-fetch` subagent. Both tools are checked live, without a card. `apply_flag_settings` for the
effort or fast mode adds to those settings and doesn't replace them.

**Codex** (`CodexNoFolder`) gets its instruction as `developerInstructions`, on `thread/start` and `thread/resume`. The
thread keeps it while the mode can change, so it speaks of the sandbox only for when that is in the way.

Only a new file needs a place, and both instructions say so. They used to ask "before you create or change any file".
Codex on Luna then asked where before it changed a file whose path it had been given (3 of 4, and 0 of 4 with today's
words), and once before it ran plain commands. Chris on 2026-12-27: "I only want to get a 'specify a folder' when the
agent needs to create/store something not edit something existing or run commands".

Claude gets its instruction at every launch. A Codex thread keeps the one it started with: its record held only the old
words after a resume that sent the new ones, and Luna followed them. So a change reaches new Codex sessions only.

Both instructions are the tested ones, word for word. Two things did not work and shouldn't be tried again:

- Codex told only to ask where. Once given a folder it refused to write, because the sandbox is read-only. It has to be
  told to request escalated permissions.
- A Deny note sent to Claude as bare text. Haiku couldn't tell that the user wrote it and kept to the original path.

Claude's instruction also keeps it out of temporary folders, and it can hold that against the user's own choice: asked in
its first message to save in a named folder under `/private/var/folders`, Haiku refused twice and asked for another. In
two other sessions it saved in such a folder.

## Attachments on the wire

A message without attachments goes out with `content` as a plain string, as in every Q12 capture, slash commands
included. With attachments, `content` is an array (spike Q12 §1): one `image` block per image and one `document` block
per PDF, each `{"type":"base64","media_type":…,"data":…}`, then the text block **last** (left out when empty, which the
API refuses). Any other file is an `@"<absolute path>"` line appended to the text: the CLI reads it once with no tool
call and no prompt, even outside the working folders, and the history keeps the mention.

The CLI expands `@` mentions only in the last block of the array: with an image after the text, a mention is ignored
and Claude sees only the path. The path is always quoted, because an unquoted mention ends at the first space
(`@/abs/b c.txt` was not expanded; `@"/abs/b c.txt"` was).

Bytes come from the attachment's `data`, else are read from its file when the line is built. An image or PDF that
can't be read, or a mentioned file with no path or that isn't readable, throws `writeFailed("<name> could not be
read")` before anything is written or any turn opens.

## Attachment intake

`AttachmentIntake` (ShuttleCore) turns what the message box receives into attachments. A folder becomes an extra
folder, or text in a session without one (see [Main window](#main-window)). A file's kind comes from its type, with a
symlink followed for the check while the attachment keeps the standardized path as given: a PDF is a `.document`; an
image ImageIO can decode is an `.image`; anything else readable is a `.file`, an image ImageIO can't decode (SVG)
included. A PDF over 30,000,000 bytes is refused with "<name> is larger than 30 MB.". PNG, JPEG, GIF and WebP go as
they are, their media type taken from the bytes rather than the extension; any other image (HEIC, TIFF, BMP) is decoded
with its orientation applied and stored as PNG. Pasted bytes are always stored as `<uuid>.png` and named "Pasted
image.png". A missing or unreadable file is refused at intake with "<name> can't be read."

`prepareForSend` runs just before a send. Every attachment with a file must still exist, else the send stops with
"<name> is no longer there." before anything goes out. A `.file` keeps only its path (the engine sends a mention);
images and documents get `data`, so the engine reads nothing more. An image whose longest edge is over 2000 px or
whose bytes exceed 1,500,000 is re-encoded as JPEG at quality 0.85, at most 2000 px, transparency flattened onto
white, and stored as `<uuid>.jpg`: the CLI's history keeps every image in full (spike Q12). An attachment keeps its
id, name and order through both steps.

`removeStoredFiles(olderThan:)` deletes the regular files directly in the store whose modification date is earlier
than the given date. Folders, anything inside them and files elsewhere stay, and a missing store does nothing. A sweep
at launch with the launch date removes files from earlier runs and keeps this run's, and those a saved draft still has
(`keeping:`, see [Saved drafts](#saved-drafts)).

## Composer

`MessageBox` is generic over its + button and the bar below it. `ComposerBar` takes the folder chip, mode label,
context meter and model chip as views; its string init shows plain chips until the menus fill them. Drafts live in
`ComposerDrafts`, keyed by whatever the caller passes (a session id), and are saved (see [Saved drafts](#saved-drafts)); anything outside the box (the +
menu, ⌘U, Edit > Paste) changes the same `ComposerDraft`. Intake and `prepareForSend` run off the main actor and
write back to the draft they started from, so switching sessions mid-intake never lands an attachment elsewhere.

Send: the text is trimmed and routed first. `.send` with no attachments clears the draft and sends at once; with
attachments Send waits for `prepareForSend`, then clears only what went (text typed meanwhile stays), or keeps the
draft and shows the problem for 4 s. If the controller can no longer send once the prepare is done (switching away
from an unstarted history session closes its controller), nothing is sent and the draft stays, under its session's
key. Send stays disabled while an intake or a prepare runs, so sends keep their order; a drop counts as an intake from
the moment it lands, while its items are still loading. A composer the window disables (a session that ended, or one
open in another project) takes no typing, focus or Return: the text view follows SwiftUI's `isEnabled`, and Send
checks `canSend` itself.
Any other route clears the text and leaves the attachments for the caller's action. `CommandRouting` looks the name
up in the catalog's commands, then the engine's bundled ones (by name, then alias, available or not), and maps the
command's `action`; a command with no action, or no command, is sent. The bundled commands back up the session's
catalog, which an `init` line can thin out (a name it doesn't list is dropped, and `<plugin>:clear` takes the bare
entry's place). `.chooseModel` takes an argument (a model to set); `.toggleFast` with an
argument is sent, since the agent answers it; every other action routes on the name alone. In Claude's catalog that
is `/clear`, which must never reach the CLI (it would reset the conversation under the thread); `/help`,
`/permissions` and `/add-dir` are unavailable there, so they route but never autocomplete.

Keys: Return sends, Shift-Return inserts a newline at the selection, Esc closes the completion or goes back in the right
panel (see [Approval cards](#approval-cards); it never interrupts a turn by itself), and ⌘. stops a running turn (Stop's
shortcut, and the text view's `cancelOperation:` with ⌘). While the completion shows, ↑/↓ move, and Tab, Return, a click
and → at the end of the text complete; before the end → moves the cursor. Completing never submits, whatever the
command: with the list open Return only picks, also a name typed in full, and the next Return sends. A name typed in
full is highlighted first. Esc closes the list for that word. ↑/↓ run through every match in the shown order, across
sections, and wrap. With no text and no attachments, digits, Return and Tab go to `ApprovalKeyRouter` first, and so does
Esc once no detail is open. With a draft Esc still goes back in the panel but never reaches a card.

**The command list opens for the "/word" that ends at the cursor** (`SlashToken`), at the start of the text or after a
space or line break. At the start it lists everything, later only skills and plugin commands
(`SlashCommand.isMentionable`), the ones that work there, and only by the start of their name or of the part after a
":". Matching inside a name would let Return turn "check /api" into "check /claude-api". A word nothing matches shows no
list, so Return sends a message with a path in it. `ComposerDraft.openToken` decides, by three more rules:

- Only typing opens it: a change the text view reports, not one made to the draft (the + menu, a cleared box), even when
  that leaves the text as it was. A cursor that merely moves closes it, or ↑ through a message with a skill in it
  would stop at that word, and Return there would pick instead of send. A pick closes it as well, and so does a text
  view that starts to show the draft, after a switch of sessions.
- It is open only while the text view has the focus: losing it closes the list, and a change made without it (undo)
  opens none. So an Escape elsewhere never finds an open list. A click on a row doesn't take the focus.
- Esc closes it for one word, kept by where its "/" is. An edit elsewhere moves that place along (`TextEdit.moved`),
  and deleting the "/" or typing over it forgets it. What was typed over is known from the selection before
  (`TextEdit(typingOver:from:to:)`), since the texts alone make "/re" to "/" look like two letters deleted.

Completing replaces the text from the "/" to the cursor and nothing else. A space follows the name when a letter would
touch it, and at the end of the text: the next word typed would otherwise join a skill's name, and the agent would not
be told of the skill.
The + menu puts a skill or plugin command at the
cursor, in place of a selection or of a word there that the list would have completed to it; any other command goes in
front. `insert(text:)` is the same for any text. `insert(folder:)` puts a folder's absolute path at the cursor,
unquoted, but never in place of a selection: it goes after it, since a drop or a paste elsewhere in the window would
delete text nobody was looking at. It also asks for the focus (`focusRequests`), which a folder panel or such a paste
may have taken.

The completion list hangs from a zero-height anchor at the box's top edge (`opensAbove(gap:)`) at its ideal height,
so it grows upward from the box and never covers it. `SlashListLayout` makes it 420 pt wide with its leading edge at the
"/", moved left as far as the box's trailing edge needs. The text view reports where the "/" is, from `firstRect`, which
unlike `layoutManager` doesn't switch it to TextKit 1.

**Text and cursor** live in the draft, in UTF-16 offsets. The text view reports both after every change
(`typed(_:selection:)`), except while an input method has marked text. Setting `text` from anywhere else puts the cursor
at the end, and the draft's own insertions put it after what they added. The text view applies such a change as an edit
of the part that differs, so undo takes a pick back to what was typed; setting its string would leave undo with ranges
of a text that is gone. That also means ⌘Z after a send brings the text back. The first text of a new text view isn't
an edit.

**Known skill names are colored** with the link color (see [Colors](#colors)), as a foreground attribute on the text
storage. `SkillMentions.find` says what a name is, the same function that picks what is sent as a skill. The color is
set after each change and left alone while text is marked. The view stays a plain-text one: its typing attributes don't
follow the character before the cursor, so what is typed after a name isn't colored, and a copy carries no color. The
draft never sees it.

`SlashSections` groups commands by the engine's `group` ("Commands", also for a command without one, then "Skills",
then "Plugins"); a single section gets no header. `SlashCompletion.matches` returns every match in that order, prefix
matches first inside each section, so an index into it is a row of the list. The row picked before any arrow key is the
name typed in full, else the first prefix match, wherever its section is: "/co" picks a skill "commit" over a command
"recount".
`movedSelection` is nil until an arrow key moves, so a changed text or catalog falls back to that row.

About 100 commands match "/". The list is a plain stack, since a lazy one guesses the heights of rows it hasn't built
and `scrollTo` then lands a row or two off after a long jump. Rows have fixed heights (`SlashListRow`), so the list
knows its own up to 320 pt, and they compare equal without their action, so an arrow key redraws two rows; the action
goes through `LatestPick`, because a row that skipped its redraw would otherwise keep the previous session's.

**Tabs** (`SlashTabs`) sit at the top of both lists: All, then each section with its count, none with a single section.
`SlashTabs.shown` is what the views draw and what the keys count in, so the tab is state of the list's owner
(`MessageBox`, `PlusMenu`), never of the list. A tab with nothing left falls back to All; a change of the text, another
draft or a closed menu goes back to All too. The rows keep All's height on every tab, or the card would shrink and the
tabs move away from the pointer. The box's list is 320 pt high at most and never higher than the thread above the box
(`SlashListLayout.height`): in the smallest window a long draft would otherwise push the tabs over the toolbar and out
of the window. No key changes the tab: in the box the arrows and Tab are taken, in the + menu left
closes the submenu.

**The heading of the section on top stays in view** (`PinnedHeading`), placed by the rows' fixed heights, since only a
lazy stack can pin its headers. The headings lie over the rows inside the scrolling content, each with a visual effect
that moves it down as far as its section goes. Laid over the scroll view instead, the wheel did nothing on them. One
covers the top 24 pt of the rows, so the keyboard's row scrolls to a frame that starts that much higher.

A section's header belongs to its first row, so selecting that row shows both. The keyboard's row scrolls only when it
is out of view, and hovering never moves it. The shadow sits on the background shape: on the whole view it darkens the
inside of the scrolling part.

⌘V reads file URLs first (a file copied in Finder also carries its icon as an image), then pastes plain text if there
is any, and only then takes image data as a pasted image: a copy from Excel, Word or a web page carries an image of
the selection beside its text, while a screenshot carries only the image. The one exception: when the plain text,
trimmed, is a single `http`, `https` or `file` URL with no whitespace, the image wins, since a browser's "Copy Image"
writes PNG and TIFF data, `public.url` and the same URL as plain text (seen in the Plan 5 window run, where it pasted
the URL). `ComposerPasteboard.content(of:for:)` makes this choice for ⌘V in the text view, Edit > Paste through the
fallback and drops alike. A drop keeps image before text, since a dragged web image also carries its URL as text. The
text view takes file and image drops itself, since an `NSTextView` otherwise inserts a dropped file's path, and it
enables Paste for an image-only pasteboard, which a plain-text view would refuse. The text view is rebuilt for each
draft key, so typing never lands in the previous session's draft and undo stays per session. Its height is measured with
TextKit at the proposed width, from 1 to 8 lines.


## Saved drafts

What is in the message box survives a quit, for every session and both agents. `ComposerDrafts` reads
`<storage>/drafts.json` when the app delegate makes it and writes it through `DraftStore`: 2 s after the first change
that isn't saved yet, so steady typing saves every 2 s and a keystroke costs a flag, and once more in
`applicationWillTerminate`, which waits for the disk. A change is one of the text or the attachments; the cursor, the
notice and the focus don't count. Encoding and writing run off the main actor. An edit of an earlier message has a
draft of its own (`MessageEdit`) and isn't saved.

**Attachments** are saved as paths. One that came with its bytes and no file (a forked message's image) gets a file in
the attachment store first (`AttachmentIntake.storedFile`), named by its id so that later saves find it. The launch
sweep spares every file a restored draft has. A file that is gone by then still shows, and Send says so.

**A session whose agent never got a message** is gone after a quit, so its id leads nowhere. That includes one whose
first message still waits because the agent couldn't open. Whether a draft is in one is
settled when it is saved (`Workspace.startPlace(ofSession:)`), since at launch the agents haven't listed anything yet.
A fork or copy counts until the agent has its first message, so what filled its box comes back too, without the copied
conversation. Such a draft is saved with its project and agent. At launch only the one changed last is kept, and the first start page
opens there (`openStart(at:)`) and takes it. No folder stays No folder, and one that still waited for a folder asks
again, also when there is a project by then; a project or agent that is gone falls back to where a start page opens by itself. A session opened from a
notification comes first: the draft then waits for the next start page and stays in the file until then.

**A draft goes** when it is sent or emptied, when its session is deleted (`Workspace.onDeleted`), or when it hasn't
changed for 30 days at a launch, which covers sessions deleted elsewhere. `onDeleted` runs only after a delete that
worked. Removing a project closes its sessions, and what was typed in one its agent never got a message of goes with
it. `forgetUnsaved` must not discard drafts: a change of folder or agent calls it before the window moves the draft
to the new session. A file that can't be decoded is set aside as `drafts.json.unreadable`.

## Composer menus

The + menu, the mode label, the folder chip, the context meter and the model chip each open a menu in a borderless child
panel of the window, not a SwiftUI `.popover`: a popover can't hide its arrow or show a submenu as a second card beside the first,
as the mockup does. One `ComposerMenu?` value, owned by the window, says which menu is open (`.plus(side)`,
`.permissionModes`, `.model`, `.folder`, `.context`), so `CommandRoute`s can open them too and only one shows at a time. The panel
sits above its chip (the + menu above the whole message box, which names its coordinate space for this), flush with the
chip's leading edge (the model picker and the context popover with their trailing edge), and flips below when there is
no room. A menu that grows while open would flip off the screen's bottom, so it reads `menuRoom` from the environment,
the height above its chip (or below, when that is under 240 pt and there is more there), and scrolls beyond it; its
bottom edge then stays where it opened. The panel becomes key so
its rows hover and click at once, and hands key back to the window when it closes, so typing returns to the box.
While a menu is open, local event monitors close it on any click outside it (a click on its own chip only closes it),
on Esc, when the app deactivates, and when the window resizes or closes; the + menu, the mode menu and the model picker
also take the arrow keys and Return, and the picker 1–9, with no Command, Option or Control. Keys use a monitor rather
than `.onKeyPress`, which fires only for a focused view.

**Look.** The choice in effect (`MenuRowStyle.isCurrent`), the model, the effort or the mode, has the pale row of the
approval cards (`returnChoice`), a shade deeper under the pointer or the keys. The sidebar's gold was tried and was too
heavy here. Rows that do something never have it. The check stays, so color isn't the only sign, and everything on the
row takes the main text color. `MenuTitle`, in
SF Rounded, names an agent or a menu; `MenuSectionHeader`, small capitals as in the Activity panel, names a group of
rows (Recent, the kinds of commands). The keys 1–9 have the approval cards' font (`Font.key`).

A panel fades in and rises 5 pt in `Motion.quick`; closing is instant. Its frame is final from the start and it takes
clicks and keys at once: only its layer moves. A menu that grows, or opens a submenu, doesn't come in again. With
Reduce Motion it only fades. The list that "/" opens in the box isn't a panel and shows at once.

**Submenus open on hover** (`SubmenuHover`, the same for both menus). A row opens its submenu after 80 ms; with one
open, resting 200 ms on another row switches to that row's submenu, or closes it when the row has none. Both delays are
defaults of `SubmenuHover.init`. The way to a submenu often crosses other rows, so a move toward it starts the 200 ms
again: a move counts as toward when the new point lies in the triangle from the last point to the two corners of the
submenu's near edge, whichever side it is on (the + menu's is on the right, the picker's on the left). Points are
measured in the menu's own card, which stays put on screen while the panel grows around it, and a submenu on its way out
still reports its frame, so `MenuWithSubmenu` keeps one frame per submenu. Moves under one point are added up rather than
judged one by one: a resting hand trembles, and SwiftUI reports the pointer again, up to half a point off, after a
layout. Leaving the menu, on any side, or reaching the submenu keeps what is open.

A click on a row opens its submenu and never closes it: hover has usually opened it already, so a click that toggled
would close it under the pointer. After a click, a key or a command (`/help` opens the command list) the pointer has no
say until it moves, or a pointer that happens to rest on another row would close what was just opened. The window's
`.plus(side)` and `hover.side` follow each other; when both change in one update the window's wins, and each side
compares with the other's value of that moment, or the two would swap for good. Closing the menu resets the hover, so a
late timer can't reopen it.

**Arrow keys** (`MenuKeys`): up and down wrap, right opens a row's submenu and moves in, also where it is drawn on the
left, left closes it and returns to its row, and Return picks (on a row with a submenu it does what right does). The rows
come from `PlusMenuItem.rows` and `ModelPickerItem.rows`, which leaves out disabled and hidden ones; a submenu's row is
an index into what it shows, which for the command list is `SlashTabs.shown`, not the catalog's order. The keys'
row and the pointer's never show or count at once: keys turn off the pointer's highlight, and moving the pointer forgets
the keys' row, so Return can't pick a row that no longer looks selected.

The first key acts on the row that looks selected. `MenuPointer` keeps the pointer's place, a row of the menu or of its
submenu, and the keys start there; between a submenu's rows they start at its first or last. With the pointer elsewhere
they start at the row whose submenu is open, and with nothing open at the menu's first or last row. A submenu that a
command opened has the keys inside it from the start, wherever the pointer rests, so Down after `/help` goes to the first
command. SwiftUI may report a row entered before the last one is left, so leaving only clears the place it names.

In the mode menu the pointer counts, and marks a row, only once it has moved (`PermissionModeKeys`). "/permissions" and
Return open that menu, perhaps with the pointer resting where "Bypass permissions" appears, and a second Return must not
pick it.

A held Return counts once. In a menu it would open "Slash commands" and pick the first one; after a pick the menu is
gone and the repeats reach the message box, where they would send the draft, so `MessageBox.handle` drops them too.
A held digit counts once as well, and the text view types a repeated digit only when that key's press began in it
and no card used it.

Where the data comes from, all passed in as values and closures (the window wires them; see [Main window](#main-window)):

- **+ menu:** "Slash commands" lists the catalog's available commands, in the completion's sections. Its row's icon is a
  plain "/" set in text, since the SF Symbol draws the slash in a box. "Add files or photos" and "Add folder" only close
  the menu and call their closures, which open the panels (`FolderActions.chooseFiles`, `chooseFolder`).
- **The Mac's apps:** the switch in the + menu and the chip of the same name beside the mode, which shows while it is on and
  opens that menu ([Mac apps for Claude](#mac-apps-for-claude)). Space and Return toggle it and leave the menu open.
- **Mode label:** the only place for the permission mode; the + menu had it too until 2026-12-26. The session catalog's
  `modes(fallback:)` with the engine descriptor's `permissionModes` as the fallback (name, one-line summary; an entry
  the agent made up itself is shown like any other), and the session's `permissionMode`. With no mode reported yet, no
  row is checked and the label is its shield icon alone. A current mode the list lacks, such as one read back from the
  agent's config before the session opened, is added at its end by `SessionController.permissionModes(in:)` under the
  name the engine gives it (`AgentEngine.modeOption(for:)`); one the engine doesn't know either reads "Other mode" with
  its id as the summary. This only names the mode: what is sent is unchanged.
- **Model picker:** `ModelMenuItems` from one `ModelGroup` per registered engine, in registration order: its id, its
  display name (the section title) and its catalog's `current` and `more` models. An engine with no `current` models
  gets no section (its CLI is missing, or it has reported nothing yet), except the session's own, which always shows.
  Keys 1–9 run across the sections in row order; "More models" lists every group's `more`. A row carries its engine, so
  a click, a number key or a "More models" pick of another engine's model switches the session's agent (see [Main
  window](#main-window)). A locked session lists only its own engine. The current model is the reported id matched with
  `EngineCatalog.model(matching:)` in the session's own engine only (two engines may use the same id); with nothing
  reported no row is checked and the chip says "Model", never a recommended model the agent might not be using. An id
  the catalog doesn't know checks no row and the chip shows the id. Effort lists the current model's `effortLevels`,
  named by `levelName` (`xhigh` reads "Extra high"), with a "Default" tag on its `defaultEffort` when the engine reports
  one (the check stays on the session's effort); the Fast row shows only when the current model `supportsFast`, disabled
  with `fastUnavailableReason` as its subtitle when the engine gives one.
- **Folder menu:** the folder's name stands above its path, with its thread (`Workspace.thread(of:)`), and each recent
  folder has its own. One that isn't in the sidebar has none, and its name lines up with the rest.
  `FolderMenuItems.rows` decides the rows from the session's `Place` and `isUnsent` (no saved history).
  In a folder: the folder (home shown as `~`) and `extraFolders`, the rows for them, and while unsent "No folder" and
  Recent. Without one: "Choose folder…" and Recent while unsent, then "Insert folder path…" and "Change folder…"; the
  chip says "No folder", and neither it nor the menu shows, copies or opens the folder Shuttle runs the session in, so
  ⌥⌘C does nothing there. Recent is the workspace's `recentFolders` without the current one (at most 5). "Copy path" puts the
  standardized absolute path, with no trailing slash, on the general pasteboard as plain text; ⌥⌘C does the same from
  the chip while the window is key. "Open in Terminal" opens the
  folder with the app that opens `.command` files (`com.apple.terminal.shell-script`, Terminal's own type), falling back
  to Terminal; `public.shell-script` is avoided because editors claim it. "Show in Finder" selects the folder in its
  parent. A cancelled folder panel changes nothing. An extra folder's ✕ always shows, in the
  muted color, since nothing else says the folder can be removed. Removing one closes the menu like any other choice, so
  a notice at the message box isn't covered.

## Context meter

`ContextMeter` is the chip: a ring filled by `ContextUsage.fraction` and the whole-number percent, "Context" with an
empty ring before the first reading. A session that isn't running gets one too ([Context of a saved
session](#context-of-a-saved-session)). The arc is the accent below 70%, the warning color from 70% and the error color
from 90%, by the fraction and not the rounded text (89.9% reads "90%" and is still a warning). Digits are monospaced,
so the chip keeps its width between readings with as many digits.

`ContextPopover` never reads a name or an id. Rows are chosen by `kind`: `used` ones largest first, then free space
and the buffer in grey, and the sum of the `deferred` ones apart as "Loaded on demand", since they are not in the
total. Titles, names and the order of the lists are the engine's. Empty categories and lists are left out. Shares have
one decimal, because in a window of 1M most rows round to 0%; a smaller one reads "<0.1%". Without a breakdown only the
title line and the bar show, and the bar then has the chip's color.

A category's swatch comes from its place among the used categories in the engine's order, not from its size, so colors
don't swap as the messages grow. There are eight, each at 3:1 or more on the menu's surface in both modes; a ninth
category is grey. Any two can meet in the bar, since it is sorted by size, and no eight hues all stay apart, so its
parts have a thin gap and the names sit beside the swatches. The eighth is a slate, which stays clear of the other
seven: with eight categories it falls to the messages, usually the longest part. None is red, which would read as the
error level.

In the lists a name or detail that starts with `/` or `~/` keeps its last three parts, with the full text as the
tooltip. An open list scrolls beyond 320 pt, and the whole popover beyond the room above its chip. Which lists are open
is forgotten when the popover closes.

## Settings

A sidebar of 208 pt and one open pane: Appearance, Notifications, [MCP servers](#tool-servers), then one per agent. The
spec is
`docs/superpowers/specs/2026-12-27-settings-redesign-design.md`. `SettingsView` takes one `AgentSettings` per agent
(choices, logo, advisory, [update](#update-notice), the line about its CLI, a closure that stores a change) and names no
agent, model or mode itself. An agent that isn't installed or signed in has only a "Set up" row and the one step it needs
(`AgentSetupPane`), and without any agent that works there is no MCP servers pane; see
[Agent states and setup](#agent-states-and-setup). `SettingsPaneRow.all` makes the sidebar's rows and their signs from the same values, so a
notice shows there whichever pane is open. The app holds the open pane until it quits; one whose agent is gone shows
Appearance.

The arrow keys move from the pane stored at that moment, not the one the sidebar was last drawn with: two quick
presses come before the next drawing, and the second would be lost. The open row is a paler gold while the sidebar
doesn't have the focus, when the arrows don't move it.

A choice (`ChoiceMenu`) is a menu around an inline picker, because a picker's own label can't shorten in the middle or
turn quiet while nothing is chosen. No test opens one: a real menu's event loop can go on under the tests after it.
`SegmentedChoice` is drawn in the palette; VoiceOver gets a real segmented picker in its place. `ThemePicture` draws a
small window in a theme's own colors by setting `colorScheme` for each half.

**Logos.** Each engine module holds its agent's logo as SVG text (`ClaudeLogo`, `CodexLogo`) and gives it in
`EngineDescriptor.logo`, so the interface names no agent. The shapes come from the vendors' own apps. `AgentLogo` reads
one with `NSImage` when it is first drawn and keeps it as a template image, which takes the color of the text around it.
An agent without a logo, or with one that can't be read, gets the `terminal` symbol.

`AgentDefaultsItems` decides what each picker lists. The first row is always the nil value, so choosing it stores
nothing. It names the value in effect, "Default (Opus 5.6)", by the model's name in the catalog or its id, or reads
"Default" while that value isn't known. The other rows follow what a new session would be sent,
so the page never offers a choice that would be dropped:

- **Effort** lists the chosen model's levels, by `effortLevels(forModel:)`. With no model chosen, or one the catalog
  doesn't list (it isn't sent either), it lists the levels every current model shares. Choosing a model, or going back
  to the first row, clears a saved effort that isn't in the resulting list.
- **Fast mode** shows when the agent has it, except when the chosen model is known not to. Its saved value is kept
  while hidden.
- **A saved value that isn't listed** gets a row of its own, because a picker whose selection matches no row draws
  blank. It reads "<id> (not available)" only when the catalog has models. Before that nothing is known to be missing,
  so the saved value stands plain, and choosing a model clears nothing. The mode list follows the same test: until the
  agent answers it is the engine's built-in one, which lacks the user's own modes.
- **A model saved by the id the agent reports** selects the listed model it matches, as in the model picker.

**Values in effect.** `Workspace.defaultsInEffect` holds what each agent says a new session in the home folder would
use. They are the general values: a project's own settings can differ, which the line under the group says.
`SettingsRoot` asks again each time its window comes to the front, not at launch, because each reading starts a CLI
process; until it arrives the page shows the last one. With a default model chosen, the engine is asked twice, without
a model and with it. Model, mode and speed come from the first answer, and effort from the second, because "Effort"
stands under the chosen model. A saved model that new sessions wouldn't be sent (see
[Session defaults](#session-defaults)) is not asked about. Changing the model clears the effort at once, since it was
the old model's, and reads again.

An agent has one reading at a time: a later one cancels it, which ends its process, and what it still answers is
dropped. The reading is a task of its own, so leaving Settings, which cancels the window's task, neither loses the
answer nor leaves a process behind. A reading that fails removes the values, so no row names one that may be old.
`modeOption(for:engine:)` names the mode from the catalog, else from the engine, because the mode in effect can be one
the page doesn't offer (`isReportedOnly`).

`AgentSettings.all(in:)` builds the page's agents from the workspace, without the modes marked `isReportedOnly`; the
window calls it in its body, so a catalog, an advisory or a stored default changes the page at once, and each pick is
saved by `setDefaults` as it is made. "Show tool activity" is the same stored value as the View menu's.
The notification switches are stored under `NoticeStorage`'s keys; unset means on.

**Window.** `SettingsRoot` is a `Settings` scene (⌘, or the sidebar's row), titled "Settings" and always 800 × 628 pt,
or as high as its screen has room for; then the pane scrolls. 628 fits an agent with an advisory, an update and
unrecognized messages. The sidebar reaches up behind the window's buttons. Tried on macOS 27.3, that takes all of these:
the full-size content style, a transparent title bar, a title removed from the toolbar (SwiftUI shows it again when only
the window hides it), and a hidden toolbar background, without which a dark band covers the title area. The page ignores
the safe area inside a fixed frame that is a title bar lower than the window; with a frame of the full height the window
came out 32 pt too high.

**In tests.** `ScratchDefaults` names its suite by a path in the temporary folder. A plain name puts a file in
`~/Library/Preferences` that can't be cleaned up from the test: the system writes a deleted one back seconds later.

## Local command output

Its id is the line's `uuid`, which is also the saved line's, and not the message's `id`, so a search finds it in a session
that is still open.

A local command (`/context`, `/model`, `/config`, an unavailable command) answers with an `assistant` line whose
`message.model` is `<synthetic>` and which carries `local_command_source` (spike Q12 §3). It becomes
`.commandOutput(id: <message id>, text:)`, never `.assistantText`, with `<local-command-stdout>` tags removed. A
custom command or skill runs as an ordinary model turn and stays assistant text. `/compact`'s replayed
`<local-command-stdout>Compacted </local-command-stdout>` user line is marked `isReplay` and is skipped like every
replayed line.

## CLI feature variables

`ClaudeEngine.open` sets these in the CLI's environment. `CLAUDE_CODE_BASH_EDIT_DIFF=1` makes every Bash result say what
the command changed (see [Changes made by commands](#changes-made-by-commands)); without it, in 2.1.357, Opus got the report
and Haiku and Sonnet didn't. It adds 10 to 70 ms to a command. `CLAUDE_CODE_ARTIFACT=1` turns on artifacts (see
[Publishing pages](#publishing-pages)). `extraEnvironment` still wins over them.

## Publishing pages

Both agents can put a page on the web from Shuttle. Both start it private, and its address goes in Outputs.

**Claude: artifacts.** Off by default under `-p`, whatever the plan or the settings say, until `CLAUDE_CODE_ARTIFACT=1`
is set. Claude's documentation doesn't list the variable; the CLI's own text names it (2.1.358).

- It brings the `Artifact` tool and a tool server, `claude-artifacts`, which publishes: Claude is told to use the
  server. Publishing asks first in the modes that ask, and the card names the file and says that it uploads to
  claude.ai.
- It also adds commands (`/design`, `/slides`, `/whiteboard`), which only a session that has it lists. The launches that
  read the command list, the defaults or a mode never set it.
- A session has them only while Artifacts is on in its [MCP servers](#tool-servers), which it isn't at first: they add
  about 7,900 tokens to the start of a session. Leaving the server out by name costs more still, since Claude then gets
  a longer tool in its place, so off means the variable isn't set.
- No tool can make a page public. The user does that with Share on the page.
- A user who doesn't want it sets `"enableArtifact": false` in Claude's settings.
- `CLAUDE_CODE_ENTRYPOINT=claude-desktop` hides the server: the desktop app brings one of its own. A Shuttle opened from
  a shell of that app inherits it, so `ClaudeEngine.launchEnvironment` drops it.

**Codex: Sites.** On without anything from Shuttle: the Sites plugin is installed by default, and `codex app-server`
offers its tools through the `codex_apps` server, although OpenAI's documentation says to publish from ChatGPT. A site
is up once a deployment says `succeeded`; `CodexItems.publishedSite` reads its `url` and `title` then, live and from
saved history. `get_deployment_status` counts too, since a deployment can finish after the call that started it.
Looking a site up (`get_site`, `list_sites`) hands nothing over. In Workspace, Codex asks before it commits, because
the sandbox protects `.git`.

## Progress updates

Claude's newer models write what they tell the user between tool calls as `thinking` blocks, not as text: the API calls
them progress updates. Until December 2026 Shuttle folded them away with the reasoning, so an answer to a message sent
mid-turn was never seen. The mapper turns them into `.assistantText`, so they show wherever a reply does.

- **Live**, the `assistant` line names them: `narration_block_indexes` holds their places in that line's `content` (one
  block per line, so `[0]`), not the API's block indexes.
- **Saved lines** don't have that field. `staysIfReplyIsCut` stands on updates only (1,805 of 1,805 in Chris's
  sessions, none on reasoning; written since about 2.1.331). With `thinkingDisplay: "updates"` every thinking block with
  text is one, as the API documents. Older `summarized` lines can't be told apart and stay thinking.
- **Streaming.** Nothing in the deltas says that a block is an update, so it streams as thinking until its final line, 1
  or 2 ms later. The mapper then blanks that thinking row, which never shows, and sends the text under the same block id.
- The text is the API's summary of what the model wrote, so small talk in it can be lost. A line in the system prompt
  that asks for a plain answer to messages sent mid-turn made no difference in eight tries, so there is none.

Codex sends such notes as ordinary `agentMessage` items (phase `commentary`), which have always shown.

## Send now

A message sent mid-turn reaches Claude only when the running tool returns, however long that takes. "Send now" under
the waiting message (`EngineCapabilities.canSendNow`, `SessionControl.sendNow`) moves what the turn waits for to the
background with `background_tasks`, the terminal's Ctrl+B: the tool returns at once, the message is read, the turn goes
on and the command runs to its end, listed as a background task.

- The CLI also has `interrupt` with `send_now: true`. Under `-p` it answered `stopped` in every try: the command was
  killed and Claude dropped its task. Stop already does that.
- The CLI can move a command only once it has reported it with `task_started`, about 3 seconds after it starts; before
  that the request succeeds and does nothing. So the session remembers the request and repeats it at each foreground
  `task_started`, until a message is reported `started` or the turn ends. A repeat never sets the flag again.
- It speeds up nothing while Claude writes text or thinks: the message is read at the next tool call.

Codex has no button, since its server has no request to end a wait. `turn/steer` hands it the message at once, and while
a command runs it usually stops waiting for the command and answers within 1 to 4 s
(`liveSteeringIsReadDuringACommand`). Not always: a message sent while Codex still decided on the command waited for all
of it in 4 of 8 tries. `/compact`, `/review` and what follows them wait too (see [Codex sessions](#codex-sessions)),
until the turn ends.

## Turns in the model

`SessionModel` keeps one `TurnRecord` per `.turnStarted`, with ids `turn-1`, `turn-2`, … in order. The model tracks
the open turn itself rather than reading it from the records. Every item the reducer appends while a turn is open
joins that turn's `itemIDs`, notices included: a permission denial, the compaction notice, and the "Stopped" notice an
interrupted turn's `.turnFinished` adds, which is appended before the turn closes. An item replaced in place (same
row id) stays where it is and is not listed twice. User items never join a turn; the turn points at its message
through `userMessageID` instead. Items appended while no turn is open belong to none.

`userMessageID` is set by the first `.userMessage(id, .started)` of a turn the user started. A message that joins a
turn the agent started (after a background task, say) leaves it nil, since the turn didn't begin with
that message.

A turn's `outcome` and `durationMs` are nil while it runs. When the session ends, or a history load finishes, with a
turn still open, that turn stops being open but keeps `outcome == nil`; nothing runs any more (`isTurnRunning` is
false), so views must read "running" from `isTurnRunning` together with the turn being the last one, not from a nil
outcome alone.

## Loading history into the model

`loadHistory(_:)` runs on a fresh model before any live event. It records each user message without clearing
`lastError` and applies each event through the same reducer as live events, so history and live threads build the
same items and turns. Afterwards the model is at rest: no turn is open or running, the session is neither live nor
ended, pending approvals, queued messages and stopping ids are cleared, and `stats` keeps what the replay added (see
[Session stats](#session-stats)). A task still running is set to `.ended` without an end date, since when it ended
is unknown.
`sessionID` keeps the value the caller seeded, even if the entries carried a `sessionStarted`.

**Item index.** A long session has tens of thousands of items, and every tool result, streamed text and permission
notice looks its row up by id. The model keeps a dictionary from row id to index in `items`, filled on every append
(the first item with an id keeps it, as a front-to-back search would). Items are only appended or replaced in place,
never removed or reordered, and `items` is `private(set)`, so the indexes stay valid. `items(of:)` maps a turn's
`itemIDs` through it, so `changedFiles(of:)` costs the turn's size, not the thread's. Loading
18,200 rows (6,000 tool calls with results) took 34.7 s in a debug build with linear searches and takes about 35 ms
with the index (`SessionModelTests.longHistoryLoadsQuickly`).

## Matching a reported model

An engine reports the model it runs under its own id (`claude-opus-5-5`), while the picker lists the values it sends
(`opus`). `EngineCatalog.model(matching:)` searches `current` then `more`: first an option whose `id` equals the
reported id, then one whose `resolvedID` does, then the option with the longest `resolvedID` that the reported id
extends with a suffix such as `[1m]`, so `claude-sonnet-5-5[1m]` finds `sonnet`. The suffix must start with a character
that is not a letter, a digit or `-`: model ids grow by `-<number>`, so `claude-opus-5` never claims
`claude-opus-5-5`, and a reported id never matches an option whose `resolvedID` is longer than it.

## Pictures in tool results

`ToolResult.images` holds what a tool gave back as a picture. Before it, Claude's were dropped and a Codex tool
server's stood in the row as base64 text.

- **Where the bytes are.** A thread that used the screen can hold hundreds of screenshots, so `ResultImage.stored`
  writes each to `Shuttle Images` in the temp folder and the model keeps only the path. The file is named by the SHA-256
  of its content, so the same picture is written once, also when a session is read again. When the file can't be written
  the bytes stay in memory. macOS clears temp files that nobody opened for days; reopening the session writes them again.
- **Its id** comes from that hash (or from the path, for a file the agent already saved), so thumbnails stay cached
  over a reload. A result that holds the same picture twice shows it once.
- **Claude** sends `image` blocks inside `tool_result`, live and in saved sessions; both go through `ClaudeEventMapper`.
- **Codex** has three sources. `imageGeneration` is a picture it made: `savedPath` when that file exists, else the
  base64 `result`; one that finished but has neither isn't called a failure. `imageView` is a file it looked at, shown as a read. `mcpToolCall` can hold `image` content, which is
  taken out of the text the row shows.
- **In the thread.** A picture the agent made (`ToolKind.image`) stands in the thread at up to 680 by 520 points, in every
  density: it is the answer, not work. Its size is read from the file's header, so the row has its height before the
  picture is decoded. Until then the row says it is being made, and afterwards why there is none. Any other tool's
  pictures are thumbnails in its row, also while the row is closed; nearly all are screenshots.

A picture linked from a reply is in [Files in a reply](#files-in-a-reply).

## Files in a reply

Both agents hand over files as Markdown links to a path. Codex writes `![Play it](/path/a.wav)` for something to look at
or hear and `[Watch it](/path/a.mp4)` for a video; Claude mostly cites source, often with a line (`foo.swift:12`).

- **Links.** `LocalFile.isReference` tells a path from an address. `foo.swift:12` parses as a URL with the scheme
  `foo.swift`, so a "scheme" with a dot before a number is a file. A link is looked up when it is clicked, media and
  Outputs when they are shown: as written, then decoded, then without its line, and relative to the session's folder
  (`opensLocalFiles(in:)`, around the whole session view, so panels and cards get it too). Shuttle opens the file at its
  top: there is no common way to pass a line. Links with any other scheme are still dropped.
- **What a click may do.** The link is the agent's text, and what it says can come from a web page the agent read. So
  only types known to be harmless open in their app: pictures, sound, video, text and documents. Scripts, programs,
  installers, disk images, archives, internet shortcuts, profiles, files marked executable and unknown types are shown
  in Finder. A symbolic link counts as what it points to, and a Finder alias is only shown.
- **Remote pictures** (`![x](https://…)`) become links and are never loaded: the address alone could carry something
  from the thread to a server. A playlist (`.m3u8`) gets no player for the same reason: it would fetch what it lists.
- **In the thread.** `MarkdownBlock.media` is a line that holds one embedded file, or one link to a video, and no other
  words; emoji, bold and `#` don't count. List items stay text. `LocalMediaView` looks the file up; for one
  that isn't there see below. Sound has a fixed height and a video's box is always 16:9, so nothing moves once they load.
- **Playing.** Nothing is loaded before Play except the length and a video's still. One plays at a time, also when a
  video is resumed from its own controls, which is why `MediaPlayback` follows its player's rate. A player pauses when
  its row goes: when the session is left, and in a thread of over 400 rows also when it scrolls far away. Leaving it to
  the player's release doesn't do, since the app still held the file seconds later. A wheel over a video scrolls the
  thread: the player's own subviews take the event, so the view isn't there for a wheel's hit test.
- **A file written again** under the same name is a new picture: `ResultImage.onDisk` takes the date into its id.
- **A picture that is gone** is shown from [a copy](#copies-of-shown-pictures). Without one the thread says that it is
  no longer available. Sound and video fall back to their link.

### Copies of shown pictures

A reply holds only a picture's path, and agents like to draw in `/tmp`, which macOS empties at every start and clears of
files unused for three days. All 24 pictures that the saved Claude threads of December 2026 showed from temporary
folders were gone by December 30. Asking the agents to save elsewhere was turned down: nothing would ever clear those.

- **Shuttle's own copy** (`ShownPictures`) is `<storage>/Shown Pictures/<session id>/<hash of the path>/<file name>`.
  It is made when a turn ends, from that turn's replies, and when a saved thread is loaded, from all of them, whether
  anyone looks at the thread or not. Only pictures, linked or embedded, and only those in a temporary folder
  (`ChangedFiles.isScratch`). On APFS a copy takes no space while the original is there.
- **One queue** does the copying and removing in order, off the main actor. A file with the same date and size isn't
  copied again; one drawn again replaces its copy, as the thread shows the newest too. A copy takes its place by a
  rename, so a half-written one is never shown.
- **What the agent saw** stands in when there is no own copy, as in threads from before this. `SessionModel` remembers
  the picture of the last read of each path (19 of those 24 had one). It can be older than the file was, and larger
  pictures are scaled down by the CLI. Codex gives only the path of what it looks at, so it has no such copy.
- **A fork** shows the original's copies until the agent has saved it, and then takes the ones its own replies show:
  Claude at the first turn, Codex as the fork opens (`savesCopiesAtOpen`). Before that it may never be saved, and what
  was said after the point it was forked at is not its.
- **`PictureFinder`** asks both, and only once the file isn't there. It isn't observed, or every streamed word would
  redraw the rows that ask. The thread, a click on a link and Outputs use it.
- **Removal.** Deleting a thread, or forgetting one that was never saved, removes its folder. Nothing reports a thread
  that was deleted outside Shuttle, so at launch the folders of threads that nobody opened for 180 days go.
- **Not covered:** pictures in side chats and subagents' transcripts, and a picture that was gone before Shuttle first
  loaded the thread and that the agent never looked at. Also a path that a second thread uses for another picture:
  loading the first one again then copies the new picture over the old. Of 28 such paths in the saved threads, none was
  used by two.

### No hand over links

Over a link in a reply the pointer stays the text cursor. SwiftUI shows that over all of a text that can be selected, and
`pointerStyle` doesn't change it (macOS 27.3). A clear AppKit view over each link that takes only pointer movement works,
but Chris turned that down as a hack (December 30, 2026). Try `pointerStyle` again with a new macOS.

### Telling the agent what a reply can show

Neither agent embeds a picture reliably by itself. Claude opened one in Preview, imitated it in a code block, and a turn
later removed the scratch folder with the picture in it (Pilcrow, December 23, 2026); Codex wrote a plain link in a
sentence, which stays a link. `AgentInstructions.shownFiles` says at every launch how to embed a file, and that it has to
stay where it is, since the thread keeps only the path. The [copies](#copies-of-shown-pictures) don't replace that: they
are only for temporary folders.

- **Claude** gets it in `--append-system-prompt`, after the no-folder instruction if there is one. The CLI records a
  conversation's system prompt at its first request and sends that record on every resume until the conversation is
  compacted (`--system-prompt-snapshot`), so sessions from before this change don't have it.
- **Codex** gets it as `developerInstructions`, which replaces the config's `developer_instructions`. So those are read
  with `config/read` and sent along, first. A side question sends the same text as its session, for the prompt cache.

### Searching the whole disk

macOS holds Shuttle responsible for what its agents open, so an agent's `find /` brings up a row of prompts in Shuttle's
name: Desktop, Downloads, Apple Music, network volumes, OneDrive. Claude ran one for `playwright-core` on December 29,
2026, as the second half of a command whose first half had already found it. `AgentInstructions.fileSearches` asks both
agents not to, and is sent like [the one about files](#telling-the-agent-what-a-reply-can-show), so older sessions
don't have it.

Asked to find a copy of `playwright-core` somewhere on the Mac, with every tool call refused, Claude started with a search
of the home folder in 5 of 6 runs without the instruction and in none of 6 with it (Opus and Sonnet, 2.1.358). Codex, asked
only for the commands it would run, named `find /` in 4 of 4 runs without it and in none of 4 with it (0.180.0). Test it that
way: a search that really runs brings the prompts up again.

An agent can still ignore it. A rule that refuses the command was left out: it matches only the spellings it names, and
it would also refuse a search the user asked for. What Shuttle may open is up to System Settings › Privacy & Security ›
Files & Folders.

To see who caused such a prompt, read the log. `accessing` is the program that opened the file and `responsible` the app
the prompt names:
`log show --last 1h --predicate 'subsystem == "com.apple.TCC" AND eventMessage CONTAINS "com.siolon.Shuttle"'`

### Sessions in the cloud

Claude Code has a tool of its own that reads the user's cloud sessions, `mcp__claude-code-remote__list_events`. It needs
the session's ID, and nothing the CLI offers under `-p` lists them all: `ListAgents` shows only this Mac's sessions,
`RemoteTrigger` only the runs of scheduled tasks, and the picker of `claude --teleport` needs a terminal and shows no IDs.
A commit made in the cloud ends in a `Claude-Session` link, though. `ClaudeInstructions.cloudSessions` says where to look,
and is sent like [the one about files](#telling-the-agent-what-a-reply-can-show), so older sessions don't have it. A
session that left no commit and was no scheduled run can't be found; Claude then asks for its link.

Asked about a cloud session that the commits don't describe, or for a list of them, Claude answered in 4 of 4 runs with
the instruction and in 2 of 4 without it, where Sonnet gave up at once both times. When a commit does describe the work, it
finds the session either way (Opus and Sonnet, 2.1.358). The instruction goes to everyone who uses Shuttle, so it assumes
neither cloud sessions nor the tool nor a git repository.

The tool is missing under `--strict-mcp-config`, and in a CLI started from a session of the desktop app, whose environment
variables hide it. `mcp_status` doesn't list it and `mcp_call` can't reach it, so only Claude can use it, not Shuttle; the
free check finds it in `get_context_usage`.

**Codex** gets no such instruction. Its cloud sessions show only in its terminal screens (`codex resume --cloud`):
`app-server` answers `thread/read` for one with "thread not loaded", and `codex exec --cloud` would send it a message
(0.180.0). Look again when `app-server` can read them.

## Drawings

The Claude app gives its sessions a tool that draws in the conversation: `mcp__visualize__show_widget`, with `title` and
`widget_code`, a piece of HTML or SVG. The CLI doesn't offer it, so drawings come only from the app's sessions that
Shuttle opens (18 in the saved sessions of December 2026). `ClaudeTools` goes by the tool's own name, whatever the
server is called, and gives the drawing along as `ToolOutput.drawing`. One that failed is an ordinary tool row.

`DrawingView` is a card in the thread, never folded into the work. It has no preview: that takes a web view, and
Shuttle has none on purpose. "Open in Browser" writes the page to the temporary folder and opens it in the browser that
takes web addresses, not in the app that takes `.html` files, which can be an editor. The page's own scripts run, but
its policy (`DrawingPage.policy`) lets it load only pictures and a few script libraries, and a script can make no
requests of its own and send no form. A picture's address can still carry something out. The agent wrote the page, and
it opens from a file on the Mac.

The code is only the inside of a page and counts on names that the app defines: colors, sizes, a few classes and an icon
font. `DrawingPage` puts them around it, in light and dark. The names are from the app's guide for the tool; the values
are close to the app's, not copies of them. The icon font (Tabler, by a fixed version) is loaded from the web, and only when
an icon is used. `openLink` works; `sendPrompt`, which puts text in the app's message box, says that it can't.

## Outputs

The Activity panel's Outputs section lists what the agent handed over, each once: the newest reply or tool first, and in
the order it named them, since the finished thing usually comes first. It is there only when the thread has some.

- **Files:** those a reply links to, generated images, new documents an edit tool wrote, and `ToolResult.outputs`.
  Source, settings, folders and links with a line are left out, or the list would be every file Claude cites: of 2,800
  file links in the saved sessions of December 2026, two thirds were source or had a line. A new file counts only when
  it is a document (`LocalFile.isDocument`). A text file, web pages included, that a reply links to counts only if this
  thread changed it, or it was created between the thread's first message and the one after the reply: real threads link
  to `CLAUDE.md` and `README.md` to cite them. A file that isn't there is left out, unless it is a picture with
  [a copy](#copies-of-shown-pictures).
- **Links:** web addresses in replies, not in code. One that a tool also gave is listed only as that page. The words
  an agent links are not its name, since they are often from the middle of a sentence ("not Claude Code") and nothing
  tells those from a real one. They are in the hover text.
- **A link's title** is what a web search of this thread called the page (`ToolResult.pageTitles`, from both agents),
  else the words in the last part of its address (`PageTitle.inAddress`: three or more, without numbers and ids at the
  ends), else, when the address ends in a random id, the words the agent linked (`PageTitle.endsInRandomID`): such an
  address says nothing, and of 54 such links in the saved threads nearly all had a real name. Paths on GitHub and the
  like are names and stay as they are. Either way the site is under it, since a title is the page's own claim. Without
  a title the site comes first and the path under it, cut at the front: its end says the most. Of 521 links in the
  saved Claude threads of December 2026, 31% had a search title and 8% words in the address. Shuttle never loads the
  page to ask: a private one answers with its sign-in page, and the address alone could carry something out.
- **`ToolResult.outputs`** is how an engine names what a tool handed over. Claude fills it for a published artifact
  (`Artifact`, and the artifact server's publish tools) and for `SendUserFile`, which `-p` doesn't offer: those come
  from sessions of the Claude app that Shuttle opens. Codex fills it for a published site (see
  [Publishing pages](#publishing-pages)).
- **Sent files** (`ToolKind.sentFiles`, `SentFilesView`) stand in the thread like a generated image. The Claude app
  sends them from a temporary folder that is emptied within a day, and the session keeps only the path. Claude usually
  reads a picture before it sends it, so `ClaudeEventMapper` keeps its last look at each path and gives it along as the
  output's `SavedCopy`: 72 of 166 sent pictures in the saved sessions have one. The session records the file's size at
  the look and at the sending; when they differ (12 of 79) the picture was drawn again in between, and the thread says
  it is an earlier version. A file with no copy is named as no longer available, in the thread and in Outputs, since
  leaving it out made the section disappear. In Outputs a copy counts as the file it was sent as, so one sent again is
  listed once. Not handled, since it has never been seen: a copy that is only in memory because the temp folder can't be
  written shows in the thread and not in Outputs.
- **Drawings** are not listed: they have no address or file until one is opened.
- **Cost.** `OutputsCollector` keeps what it read of each reply until a turn starts or ends, since a later edit can turn
  a cited file into an output. It leaves out the reply still being written: reading a long one with many links took 10
  ms, for each streamed word.

A file that only a command made, and no reply mentions, isn't listed.

Not handled, since none has been seen: a generated image that Codex names only by `fileId` (the schema allows it, and
`thread/images/read` would fetch it), and links inside a `~~~` block, which are listed.

## Thread rows

`ThreadRows.build` turns the model into rows in one pass: it maps item ids to turns once, decides per item whether it
shows, folds or hides, then walks `items` in order, so a user message shows where it is, also between a turn's items.
Thinking or assistant text that is empty or only whitespace never shows in any density, not even inside a `.work` row.
Notices always show. In Full every other item shows as itself.

**Summary folds only tool work and thinking.** Every reply shows, whether or not tools followed it: until December 2026
only a turn's last text did, and what the agent said on the way was lost in the row. Items that fold with nothing shown
between them share one `.work` row (`work-<turn id>-<first item id>`), so a turn has one for each stretch of work. Its
line begins with the agent's own title for the work when there is one ([Codex work titles](#codex-work-titles)).
Anything shown ends a stretch, a queued user message too; what never shows doesn't. In a running turn a stretch runs
while nothing has followed it, or while one of its tools still waits for its result, as when a message was sent
meanwhile; else the footer says the turn still works. The model knows a turn's time and not a stretch's, so "Worked 1m
59s" stands only on a row that holds all of its turn's work.

**Answers only** shows a turn's last assistant text and hides the rest; while the turn runs (the last turn,
`isTurnRunning`, no outcome) it is that text only when nothing but notices followed it. In both densities, failed or
denied tools, question and plan tools, generated images, sent files and drawings always show: they are conversation, not work.

A work row's `WorkSummary` counts only its own items, so `failures` is zero there. A turn whose items carry file changes
ends with `.changedFiles` after its last item, in every density and also while it runs. The `.work` row carries the
turn's `startedAt` and the card whether the turn ran a `.command` tool, so views need no lookups in the model. While a
turn runs, the work line names the tool still waiting for its result, else the last one; a tool whose summary is its
`filePath` shows that path relative to the session folder (`FilePaths.display`, as the changed-files card does).

Checklist tool calls (`ToolKind.checklist`) never show in any density, not even when they failed or were denied: the
Activity panel's Checklist section is where the checklist shows. They join no `.work` row and `WorkSummary` counts them
nowhere, failures included, so a turn whose only tools are checklist calls has no work row (and a running one shows the
footer's working line instead). A turn with running background tasks gets a `.taskChips` row (`tasks-<turn id>`) after
its last item and before its card; see [Task chips](#task-chips).

While a turn runs without a work row, the thread's footer is a pill that says "Working", in every density: a model may
send nothing to show for a long time, as when its thinking arrives whole at the end of a block. It counts from the same
`startedAt` of the turn as a work row's pill, so the time doesn't jump when the work row takes over. See [The working
pill](#the-working-pill).

A user row is a bubble at the right (`UserMessageView`), and everything else keeps the full column.
`TrailingBubbleLayout` offers the bubble 80% of the column and lets it be narrower, so a short message hugs its text.
Attachments sit above it, each line of them at the right edge. The 20 pt under it are always there: "Queued" while the
message waits, and on hover the time it was sent and its buttons (fork, edit, copy; see [Forking and going
back](#forking-and-going-back)), with "Queued" kept at the edge so it doesn't move.
`sentAt` is the controller's clock for a message sent here and the CLI's own time for one from history; without one only
the buttons show. The bubble is one accessibility element that starts "You said", with an action for each button, since
they exist only on hover: a label set on selectable text itself never reaches VoiceOver. A message with attachments
only has no bubble, so their group is labeled "You attached". The time is the bubble's
accessibility value. Known skill names are colored as in the message box; the window passes them in from its catalog,
since a session from history has none of its own before it starts.

Local command output is its own `.commandOutput` row and shows in every density, as conversation. A user row carries
`isCommand` and its attachments as `ThreadAttachment` (id, kind, name, media type, file URL) without their bytes, so
comparing rows never compares image data. The bytes the message carries are what the agent got, so the thumbnail
and the viewer read them from the model's message when it has them (a history image, or one sent from a file that may
have changed since), and the file only when it has none. They are read only when the thumbnail isn't cached
(`ThumbnailCache`, an `NSCache` by attachment id, decoded off the main actor) or when the image viewer opens;
"Open in Preview" writes them to a temporary file first.

On the largest real session measured (1,231 items), building the rows takes a median of about 0.6 ms per streamed
update in a release build and parsing the markdown 0.5 ms. That is well inside a frame, so the rows are rebuilt on
every update with no cache.

### Session lines

A `.session` row (`SessionLineView`) is one quiet line about another session. Its words are in `SessionLineText`, which
keeps the name apart so that it can be a link: brighter and underlined under the pointer when `Workspace.session(for:near:)`
finds the session, plain secondary text when it doesn't. It looks by the agent's id first, then by the title within the
family; two sessions with that title give no link, since a wrong one is worse than none.

The arrow, or the words beside the name, opens the text in place behind a rule, in the secondary color and never in a
bubble, so it can't pass for the user's own. A failure has a warning sign; why a message wasn't delivered is inside, and
what to do about one on hold shows at once. A brief starts open when it is the "New" row and at most 600 characters and
10 lines. The last `.paused` line offers "Continue" until it is pressed or the user writes below it.

### New in the thread

A `.new` row (`NewDivider`) sits above the row of `SessionModel.newItemID`. "New" is in the text color and only the wave
in the folder's thread color, since gold is faint on the light window. The wave is a shape: nothing here means that an
agent works.

`WorkspaceNews` counts a **look**: from the moment the selected session is in front of the user (`Workspace.viewed`)
until it no longer is. The end of a look goes into `seenAt`, unless its thread never showed, as when the user goes on to
another session while the history still loads. The start remembers what was seen until then: the latest of
Shuttle's `seenAt`, the companion's, and `newSince`, the first run of a version that knows about it. The first incoming
line after that and before the look began is new. So a line that arrives in front of the user never is.

- A look can begin before the history is loaded, or before the window is in front, as at launch. The mark is set once
  both are there: `threadShown`, which the window calls just before it shows a thread, and `noteLook` each try.
- The mark goes when the user sends (`onSend`, which Shuttle's own messages don't call), and when the session is opened
  again. It isn't cleared on leaving: the old thread stays on screen while the next one loads, and would jump.
- Coming back from another app starts a new look, but a mark that still shows stays where it is.
- A line without a time counts as seen in history. Live ones get their time on arrival, in `SessionController.apply`.
- The companion's records can arrive after a thread was opened; `companionRecordsChanged` moves the mark down or away.
  A time later than the start of the look doesn't count.

### Changes made by commands

`ToolResult.commandChanges` holds what a command changed in the repository. `ChangedFiles.shown` merges it with the
agent's own edits for the card; `ChangedFiles.collect` takes the edits alone, for the work line's "Edited". A row only
commands touched has a terminal icon and `isFromCommand`. A file made and deleted within the turn is left out, and so
are [scratch files](#scratch-files). Deleted files come after the others. Of more than four files the card shows three
and "Show N more"; the header has the lines of all of them.

**No undo.** Shuttle had one until December 28, 2026, on the card and in the editor of an earlier message. It went
through the agents: Claude's file checkpoints and Codex's patches reversed, which know only what the edit tools changed.
In Chris's Claude sessions of the two weeks before, that was 8% of the changed files. To take a change back, ask the
agent or use git. A `workspace.json` from before may hold an `undone` list, which is ignored and goes with the next
save.

Claude reports the changes in `tool_use_result.bashEditDiff`, saved with the session: `files` has the diffs of at most
five files, `changedFiles` every path, and `changedLines` (when it is there, parallel to `changedFiles`) the counts. A
file without a diff shows its counts, or none when they are unknown, and says "No preview of this change". For Codex see
[Codex command changes](#codex-command-changes).

### Scratch files

`ChangedFiles.isScratch` is true for a file in a temporary folder (`/tmp`, `/var/tmp`, `/var/folders`, with or without
`/private`) that is not under the session's own folder. Agents write trial programs and scripts there, Claude in a
scratchpad per session, and they are no part of the project. They get no row in the changed-files card, no card of their
own, and don't count in the work line's "Edited" or the Activity panel's Lines. The step that wrote one still shows in
the work details.

Other files outside the session's folder still show: another project, the Desktop, the agent's memory.

### Git in the work line

The line under a stretch of work ends with what its commands did to the repository's history: "Committed" or "2
commits", "Merged side", "Pushed to main". A tool's own row says it too, since a failed call has no such line: a
subagent can commit and then be stopped. `ToolResult.gitActions` holds it. Both engines get it from
`GitActions.find`, which reads the command and what it printed, so it also works for saved sessions.

Claude has two reports of its own, and neither is enough (2.1.358): `toolUseResult.gitOperation` is read from what git
printed, so a `-q` command has none, and `system:vcs_state_changed` comes for no quiet commit but for a push that found
nothing to push. Codex reports nothing.

- **What git printed decides**: `[main 3bc99e8] …`, `Fast-forward`, `a..b  main -> main`. A command that isn't quiet and
  shows none of these did nothing.
- **A quiet command** (`-q`, or piped, where `tail` may cut the line off) counts when the whole line succeeded and a
  failure of the command would have failed it. Otherwise (`git commit -q …; git log`) it counts when git printed no
  failure, since git says why even with `-q`, and when what stands before its `&&` seldom fails (`steady`).
- **It may not have run**: after `||`, or inside an `if`, a loop or a `case`, only git's own words count.
- `ShellCommand` splits the line, so words in quotes, heredocs, comments and `$(…)` are no commands. A branch given as
  a variable isn't named.
- **Subagents** count under the call that started them (`.gitActions`, kept in `ToolCall.subagentGitActions`), also
  when they finish after the turn. Claude's lines name that call in `parent_tool_use_id`; a saved session keeps each
  subagent's transcript in `<session>/subagents`, with the call in its `.meta.json`. Only lines that can matter are
  decoded, so the largest of Chris's sessions (118 MB of transcripts) takes under 0.1 s. A subagent's own subagent
  counts for the first one. Codex reports a subagent's commands under its thread, and a saved thread's subagents are
  read with one more request each; what Codex doesn't hand out is left out. A Codex subagent's own subagent isn't seen,
  since nothing says who started it.
- **Not seen**: git run by a script or an alias, `gh pr merge`, a rebase, and a command in the background.

Checked in December 2026 on Chris's saved Claude sessions, by time, against the repositories' own logs: 883 commits
matched, and 26 were missed for a step before `&&` that can fail. Another 56 had no commit at that time in a log; those
looked at were in scratch or deleted repositories, or rewritten since. For pushes, all 404 that Claude's own report
named were found, and 165 more, which had nothing to be compared with.

## Following the thread

`ThreadView` follows the end of the thread while the reader is there, and only the reader's own actions change
that. `ScrollFollow` (a pure type) decides from intent, not from geometry alone:

- **Reader scrolls.** `ReaderScrollObserver` sits behind the thread's content and listens to the `NSScrollView` around
  it, since AppKit posts `didLiveScroll` for every movement the reader makes (wheel, trackpad, scroller drag, Page
  Up/Down) and for none that Shuttle or a layout makes (checked with real events in a hosted window). SwiftUI's scroll
  phase can't tell them apart: a `scrollTo` ends the phase while the reader's scroll goes on, so a click up just
  before Shuttle's own scroll moved the thread in no phase, and the reader was pulled back. Any upward move by the
  reader that ends more than 1 pt above the end stops following at once, however small (Plan 3 ruling T89e). A
  downward move by the reader that ends within 120 pt of the end follows again, and so does a reader's scroll that
  ends with the end in view, unless they last turned the wheel up. A move back from beyond the end (a bounce) changes
  nothing.
- **A wheel or trackpad event up** stops following before anything moves, because SwiftUI's scroll view drops a click
  now and then when the main thread is held up for 100 ms or more right after it (a bare `ScrollView` does too, a
  plain `NSScrollView` doesn't). A local event monitor sees it. It doesn't count when it is mostly sideways or when
  the thread is at its top. Two resting fingers send no distance, or drift by 1 pt or less at a time, and that stops
  nothing by itself. A thread that fits its window can't move up either, also while it bounces
  under the fingers. Up or down, an event over a long output inside the thread that can still scroll that way itself
  isn't the thread's. A dropped click's movement may still come with the next one, so until the scroll ends only
  movement the way the wheel was last turned counts. Page Up and Down post no end of scroll, so a direction left over
  would hide them: only an event that is the thread's own sets one, and a key that scrolls, a send or a toggled row
  clears it. A wheel
  turned down with the end in view follows at once: nothing can move then (a collapse or a clamp left the end there),
  and by the end of the scroll a reply may have grown past it. In a thread that nothing has scrolled yet, the initial
  anchor below still holds the end after a dropped click; the next click works.
- **Everything else** (content growth, a viewport resize from the message box, its attachment strip or an approval
  card, Shuttle's own `scrollTo`, the scroll view clamping after a `LazyVStack` corrects its estimated height) never
  changes the flag, and while following any such change that leaves the end out of view requests a scroll to the end.
  The old rule read every offset-only change as the reader's and re-decided by distance; the hosted runs show
  offset-only changes Shuttle makes itself (its own scroll landing in two steps, clamps after height corrections), so
  one landing while the end was 120 pt or more away (a taller bottom area) could switch following off.
- **Sending** (a new user message in the model, which only a send records after history loads) follows and scrolls to
  the end, together with the message that flies there (see [The message flies](#the-message-flies)).
- **Expanding or collapsing a row** (work summary, tool, thinking, changed files) is reported by the row through `RowToggleRelay`
  before it toggles, with its direction, and never scrolls the thread. An expand stops following at once; 350 ms
  after the last toggle following comes back only if it was on and the end of the thread is still in view (the
  expanded row ends at the bottom). A collapse while following (or while an expand that was following settles, as in a
  double click) keeps following, so a clamp left by the shrinking content is scrolled back. A collapse while not
  following follows again if the end is in view once it settles. An expand also sets the scroll position to the
  current point: until something scrolls the thread, `defaultScrollAnchor(.bottom, for: .initialOffset)` keeps
  pinning the end on size changes and animated the expanded row's top out of view (hosted probe); a point position
  stops that, an edge position or `isPositionedByUser` does not. A `ScrollPosition` point is the content offset plus
  the top inset (the toolbar's), so `ScrollMetrics.offset` is measured that way.

- **A card that rises** takes a reader at the end along (`EndRide`) instead of jumping. SwiftUI didn't animate `scrollTo`
  here, whether asked in the geometry callback or a turn later, so a display link steps the clip view, the way a wheel does, 60 times a second. Requests to scroll wait until it is over, then one goes
  for what came meanwhile. Whatever the reader scrolls with ends it, also downward, or its next step would pull them back.
- **The working pill when it opens** moves the thread too, with the same ride, also for a reader who scrolled up a
  little. It ends the thread, so its steps, which open below the label, would be out of view if it held its place like
  any other row. The ride goes to the end but never moves the label out of view (`keepingInView`). When all the steps
  fit, the thread follows; when they don't, it stops with the label at the top, so the steps read from the first one down,
  and doesn't follow. Which of the two is known only when the ride ends, so until then the thread doesn't follow: a wheel
  or an approval in that third of a second took the reader past the first steps. With Reduce Motion it is there at once. The pill reports this on its own (`onOpenPill`), with its
  place in the thread; closing it is a collapse like any other.

**Following a reply** moves AppKit's clip view (`EndRide.goToEnd`), not the scroll position: that is state, and each change
built the whole thread again, a quarter of the work while a reply streams into a new thread and 40% with 200 rows. It goes by the distance SwiftUI
reports, because AppKit gets the new sizes only after that. SwiftUI's own scroll stays for:

- the first one in a thread, which ends SwiftUI's hold on the end (see `defaultScrollAnchor` above);
- a window area that changes, as under an approval card, where a jump would come before the ride;
- a lazy thread, whose end only SwiftUI finds;
- a thread that is still short of its end 50 ms later, as after an animated resize or when another thread took its place
  (`checkTheEndSoon`).

Holding the end with a bottom anchor for size changes while text streams saves another 10%, but then a taller message box
leaves the thread short by its growth.

**Row heights.** A thread of up to 400 rows is a plain `VStack`, so every row has its real height from the start. A
`LazyVStack` guesses the rows it hasn't drawn: in real sessions, with their long replies, the thread grew from 4,000 to
9,900 pt while the reader scrolled up, the scroller shrank, the text jumped, and drawing the rows held the main thread
for about 40 ms at a time. Laid out whole, the height never changes, no such hold passed 28 ms, and opening took 60 to
170 ms more (up to 80 rows; 0.2 s in all at 168, and at 327 once every reply had a row). AppKit's hit test for each scroll event grows with the rows, so a
longer thread stays lazy, and `ReaderScrollObserver` does its own only once per trackpad gesture. `ThreadStackChoice`
settles it when the session is shown, since a switch would rebuild every row.

Text that changes on its own, without the model, sits in an overlay over a fixed space, and only that overlay reads
the state behind it: the footer's elapsed time, which redraws each second, and the line under a sent message, which
changes on hover (`MessageHover`). Laid out in the row, or with the row's own body reading the state, a change makes the
`LazyVStack` lay out again and estimate the rows out of view, even when the row keeps its height; the document's height
then moved by up to 130 pt under a reader who had scrolled up (hosted probe). A running work row's time is in an overlay
too (see [The working pill](#the-working-pill)).

A docked panel narrows the thread, so its replies wrap again. A reader at the end stays there. For one who scrolled up,
SwiftUI may shift the text by a few lines, as the rows above them grow or shrink; Shuttle doesn't correct that, since a
correction that misses moves them further than the shift does. A panel over the thread leaves its width alone and moves
nothing.

`ScrollTrigger` changes with the row count, the last row, the item count, the running turn's tool results (a second file
in an existing card, a result in Full) and its total text length (text streaming above a changed-files card), the
running state, the error and the end. While following, each change and each scroll request above goes through
`ScrollThrottle`: it scrolls at once, in the pass that laid out the change, unless a scroll went in the last 50 ms; then
it goes when those have passed, together with any others, and is dropped if following stopped meanwhile. A key that
scrolls starts such a wait too, because AppKit reports the key's first movement a moment later and a scroll to the end
before it would pull the reader back (`pageUpWhileAReplyStreamsStaysUp`). The anchors are explicit: bottom for the
initial offset, top for alignment (a short thread starts at the top) and top for size changes, so content growing below
never moves a reader who scrolled up. Only the running turn's last item streams (`RunningTurn.streamingItemID`) when it
is text or thinking; earlier text renders settled.

## Rows out of reach

SwiftUI looks for what is under the pointer by asking every row that is laid out, and it does so for each scroll event and
after each redraw under a resting pointer. In a thread of 200 rows that was 42% of the work of scrolling. `RowReach` keeps
rows more than a window's height out of view from being asked (`allowsHitTesting`): scrolling takes 25% less work, with 25
long frames in 10 s instead of 100, and a reply that streams into such a thread 20% less.

- Rows are in groups of 12, each with a flag of its own that only its rows read. So a scroll touches a few rows now and
  then, and never `ThreadView`.
- Only the first row of a group says where it is, in the thread's own space, which a scroll doesn't change. It says so in
  a background, so a row keeps its identity, and with it whether it is open, when its number changes.
- What is near is worked out with each scroll and with each new place, since a long row that closes brings others into view
  without a scroll. A lazy thread keeps every row in reach: it doesn't say where the rows it hasn't laid out are.
- A group without a place counts as near. `show(rows:)` drops the groups past the last row: a place left over from a longer
  thread would say that the last rows end above the window, and they couldn't be clicked.
- 200 rows take about 7 MB more.

## Jump to latest

`JumpToLatest` shows over the end of the thread while the reader left it (`ScrollFollow.isAway`: not following, more
than 120 pt from the end), and a click does what a send does: follow again and scroll to the
end. Its dot means the agent added something since (`ScrollTrigger.hasNews`; a change of density doesn't count, the end of a reply does, as its last text can
come with it) and goes near the end. `ThreadEnd` holds both and only the button reads it, so scrolling never rebuilds the thread.
Where the panel lies over the thread, the button and the new session's start keep to the part left free
(`widthUnderPanel`), and the start is left out below 260 pt.

## Opening at a message

`Workspace.open(_:at:)` leaves a `ThreadTarget`, which anything else opened clears. `ThreadJump` takes the thread there.
The row is the item's own, the work row it is folded into, or for an item that "Answers only" hides the next row of its
turn, else the one before.

`scrollTo(id:)` alone lands exactly in a thread that is laid out whole, and in a lazy one up to 1,600 rows. From 2,400
rows it does nothing for some places (hosted probe, 2026-12-27). So when the row isn't laid out after 30 ms, the thread
goes near it, to the part of its height that the row's number says and then around that (`ThreadJump.guess`), and asks
again. The row then reports where it starts (`FoundRow`), and the thread goes 24 pt above that, or to its end.

It stops following first. Whatever the reader does with the thread ends a jump on its way: a scroll, a send, a row
opened, "Jump to latest". The thread tells the workspace once it has taken the target, so a window that opens again
doesn't go there again.

**Cost.** Only the goal row has a view for all this, and it is built anew when it becomes the goal, which closes a row
the reader had opened. The first version gave every row a background and `onAppear`, and each row read the jump, which
SwiftUI tracks: a streamed reply took 9% more instructions and a sent message 10%, with 200 rows. Now it is 3% and 2%, CPU
time as before, and nothing for scrolling (`scripts/perf.sh`, 2026-12-27). `ThreadView` reads the jump once for all rows.

The mark stays 2 s: an outline behind the row, or the edge of a message's bubble.

## What a streamed word costs

While a reply streams, everything on screen is SwiftUI's to update, and nearly all of the cost is there: decoding a line
takes about 10 µs, building the rows under 1 ms, but one redraw of a long thread tens of ms on the main thread. What
keeps it down, each found with `sample` and checked by counting instructions (CPU time misleads: a lighter load runs at
a lower clock):

- **Fewer redraws.** The coalescer hands text on every 150 ms, and the thread scrolls in the same pass, without
  SwiftUI's scroll position (see [Following the thread](#following-the-thread)).
- **Only what changed.** `ThreadRowView` and `RenderGroupView` are `Equatable`, so an update builds the row and the
  paragraph that grew. The actions a row gets are left out of the comparison: they are the same for one thread. A view
  that only asks whether there is a message reads `SessionModel.hasItems`, which changes once, not `items`.
- **`PlainBox`** around each row and around the whole thread. A stack asks its children for alignment guides, and each
  passes the question down through everything in it, in every row, on every update. `PlainBox` answers that there are
  none. With `fills` it also takes the size it is offered, so dividing the window's height between the thread and the
  composer doesn't measure the thread at several sizes.
- **No `ViewThatFits` for a table of up to four columns.** It lays out both of its candidates again on every update
  around it, also when the table is finished, and four columns fit wherever a reply shows.
- **Highlighted code is cached** (`SyntaxHighlighter`), and neighboring tokens of a kind share a run.

What is left is mostly SwiftUI moving a long thread: each row stays laid out (see **Row heights** under [Following the
thread](#following-the-thread)), and selectable text has a view of its own.

## Streaming markdown

A streaming reply is parsed again with every redraw, but only from its last settled point: `StreamingMarkdownParser`
keeps the groups before it. A point is settled at the start of a complete line when no code fence is open and the block
before it ends its group (a heading, list item, code block, table or rule): text added later can't change what comes
before. Paragraphs and quotes don't settle, because the ones that follow join their group. The line after the point has
to be complete since a table is only known by its second line. The result is the same as a parse of the whole text at
every step (`aStreamedReplyGetsTheSameGroupsAsItsWholeText`). A text that doesn't begin with the one before starts over.

`MarkdownView` is one view whether the text streams or not. When the reply ends it takes the groups of a whole parse,
which equal the ones on screen, so nothing is laid out again; two views would build the whole reply twice.

## Animations that run while an agent works

The threads that weave in the working pill and in the sidebar (`WeaveView`), and the spinner of a running task or step,
are Core Animation layers (`LoopingLayerView`), not SwiftUI animations. SwiftUI computes every frame in the app: three
small rings kept the main thread at 14% of a core for as long as an agent ran, with nothing else happening. Layers are
animated by WindowServer, whose own work grows with the frame rate, so the threads weave at 15 frames a second and the
spinner turns at 20. A layer loses its animations when its view leaves the window, so they start again when it comes
back.

Movement that repeats means an agent is working, and nothing else. When it waits for the user, the pill's threads lie
flat and the sidebar shows a shield or a question mark instead of threads.

- **One thread** is a sine line drawn a period (24 pt) longer than the view at both ends, which slides by exactly one
  period, so the loop has no seam. Neighbors slide opposite ways, one in 2.6 s and the next in 3.2 s. Each loop starts at
  a multiple of its time, so every weave on screen is in step, and a row's pill goes on where the footer's was.
- **Going to rest** bends the lines flat in 0.5 s from where they are: the slide seen last is kept, or they would jump
  first. Both paths have the same points, or Core Animation couldn't bend one into the other.
- **The pill's ends** fade through a gradient mask on the view's own layer.
- **With Reduce Motion** the threads stand still, woven while the agent works and flat while it waits. They change at
  once.

## The working pill

Every running work row and the "Working" line at the end of the thread look like a pill. `PillRow` draws one around its
content and adds the time; without `isPill` it shows the content alone. A work row is the same view while it runs and
after: the steps opened inside it stay open when the turn ends. `StepsLayout` puts the steps below the label, in
the pill and in the finished line (above it in the pill at first; Chris on 2026-12-27: "expanding it goes from the bottom
up not top down like I would expect").

- **The label** (`StepLabel`) keeps a step for at least 0.6 s and then takes the newest, so fast tools don't flicker.
  "Waiting for you" doesn't wait. `ThreadRowView` gets `isWaiting`, part of its `==`: without it, a row whose items
  don't change would go on weaving under an approval card.
- **A new step's words** come in 55 ms apart, drawn by a `TextRenderer`, so the label stays one text that can be cut in
  the middle. `WordMotion` splits a step in at most seven groups: all are in before the next step may show. With Reduce
  Motion they fade in together. The first label is there at once, so opening a session in mid-turn moves nothing.
- **A long thread is mostly finished rows**, so without a pill `PillRow` and `StepsLayout` do next to nothing: a line
  alone is measured once. Measured three times, 50 of them made a switch 45 ms longer.
- **The width** moves only in what is drawn. The row has its final width at once, and `PillShape` and what keeps to the
  pill's end (the chevron and the time) follow it with `move`.
- **The time** is in an overlay, so a tick lays out no row; see [Following the thread](#following-the-thread). The pill
  leaves 72 pt free for it.
- **VoiceOver** reads the footer as one line ("Working · 12s"), and a work row as a button ("Working · swift test") with
  the time after it.

## Reading the CLI's session history

The CLI writes each session to `<projectsRoot>/<directory>/<session id>.jsonl` (spike Q11). `ClaudeEngine` takes
`projectsRoot` (default `~/.claude/projects`) so tests use temp folders and never the real one.

**Which directories belong to a folder.** The CLI names the directory after the folder's path; the spike saw `/`,
`.` and spaces become `-` and one name with a `.<suffix>`. Shuttle's candidate name is a guess beyond that: every
UTF-16 unit of the NFC path that is not an ASCII letter or digit becomes `-` (`/tmp/a b.c` → `-tmp-a-b-c`), as a
JavaScript `[^a-zA-Z0-9]` replace would do. The name is lossy (`/tmp/a/b/c` gives the same name), so a name only
nominates. Each `.jsonl` records its folder as the `cwd` of its first line that has one (read from its first 100
lines). A directory counts when at least one of its files records the folder, whatever its name. That finds folders
whose name the CLI formed differently from the guess (other characters, a shortened long path), and sessions that
moved: when a session changes folders, as with Claude's `EnterWorktree`, the CLI moves its file to the new folder's
directory, and moves it back when the session returns. The first `cwd` stays the folder it began in, so a moved session
stays with the project it began in, and the CLI resumes it from there by its id. Two folders can share a directory, so
within a counted directory only the files that record the folder are its sessions. A file with no `cwd` yet (its first
lines still being written) counts for every folder that counts the directory as its own: one named `<candidate>` or
`<candidate>.<suffix>`, or any counted one when none is. A file's `cwd` is cached by its modification date and size,
and a directory's set of `cwd`s by the directory's modification date (a new session file changes it); neither is cached
while a file has no `cwd`, so it is looked at again. Several directories may count, and their sessions merge; a session id found in more than one is
listed once, from its newest file. History and delete look an id up among the same files, so one folder can never
load or delete another folder's session.

**Listing.** Only top-level `<uuid>.jsonl` files are sessions (subagent transcripts live in `<id>/subagents/`).
`updatedAt` is the time of the last line that is part of the conversation: a user message, a tool result, an
interruption, a message from another session or a real assistant line. The file's modification date is not used, because
the CLI and the desktop app append bookkeeping lines (`mode`, `cost-state`) to old sessions, often many at once. A local
command (`/context`) does not count either; a prompt command counts through its reply. The desktop app dates its threads
the same way, except for activity it keeps only in its own files. The line is looked for from the end, in steps of 64 KB
to 1 MB (more inside one longer line) that are let go as soon as they are read; a session of only commands has its last
command's time, and one with no message at all its modification date. The title is the last `custom-title` line's
`customTitle` (set by `rename_session`), else the last `ai-title`'s `aiTitle`, else the first line of the first user
message the thread would show (80 characters), else "New session". `hasTitle` is true for the first two. Titles come
from the first 400 lines and the last 64 KB only (a line over 16 KB holds output or an image, never a title), and are
cached with `updatedAt` by the file's modification date and size.

**What a listing costs.** A listing runs at launch, after each reply and every 2 s while an agent writes, over every
session of every project, so its cost is Shuttle's idle cost. The files are read with system calls, since `FileHandle`
hands out autoreleased data that piled up to 1 GB over a project of 89 long sessions, and side by side. The root's
directories are read once per listing, with their names, and kept by the root's modification date: `URL` works out
`lastPathComponent` anew on every call, and sorting 328 directories by it was four fifths of a listing. `BytePattern`
(`memmem`) stands in for `Data.range(of:)`, and `JSONLines.forEachLine(in:)` for `Data.split`, for the same reason.
Every directory is asked which folders it holds, from a cache checked by its modification date. Measured 2026-12-27,
optimized, 1,881 files in 465 directories and four folders: 85 ms for the first look, 3 ms for a repeat.

An untitled session whose first message was removed by a [rewind](#rewound-messages) is named after the first message
still there, as far as those 400 lines show the rewind.

**Asking for a title.** `makeTitle(for:)` sends `generate_session_title` with the message as `description` and
`persist` true: Claude Code writes the name and saves it itself as an `ai-title` line, so it comes back with the
listing. It is a control request like any other (see [Control requests](#control-requests)): it is taken during a
reply, and its answer yields no event. `title: null` means there was nothing to name.

**Loading.** Each line is decoded on its own; one that does not parse (a last line still being written, an unknown
shape) is skipped. Lines marked `isSidechain` or `isMeta` are skipped, except a peer message (below): that covers a
local command's `<local-command-caveat>`, a prompt command's expanded prompt (a skill's starts `Base directory for this
skill:`) and the `[Image: source: …]` line after an image (spike Q12 §1, §3). A user line's text is its string content,
or its text blocks joined (Shuttle sends text blocks, and the CLI may record them that way). Then:

- `<system-reminder>` blocks in front of the text come off, and the rest is the message: the desktop app puts them
  before what Chris typed. A line that is only reminders is skipped, unless one is about another session.
- `isCompactSummary`, and text starting `<local-command-` or `<artifact-`: skipped. The live thread shows none of them
  either.
- Text starting `[Request interrupted by user`: not a message; it marks the open turn interrupted, so the turn ends
  with outcome interrupted and the model adds the "Stopped" notice, as live does.
- `<task-notification>…`: opens an agent turn (the CLI's own follow-up).
- `turnOrigin` `peer` on a main-thread line, meta or not: a message from another session, such as a background
  subagent's handback (`Another Claude session sent a message: <agent-message …>`, written `isMeta`). It opens an agent
  turn, and shows a line only when a session sent it (`<cross-session-message`), since the CLI answers it in a turn of its own; read as meta, the reply would join the turn
  before and that turn's span would cover the idle wait. The other meta user lines around it (`<system-reminder>` with
  `<tools-used-before-summary>`, `turnOrigin` absent) stay skipped and open nothing.
- `<command-name>/x</command-name>` with optional `<command-args>`, in either tag order and indented or not (a local
  command's tags come name first and indented, a custom command's or skill's `<command-message>` first): a user
  message `/x args` with `isCommand` true.
- Anything else: `.turnStarted(.user)`, the user message with the line's `uuid` as its id (the id Shuttle sent) and
  its `timestamp` as `sentAt` (nil without one; commands have it too), and
  `.userMessage(id, .started)`, so the turn records its message as a live one does. An unknown command
  (`/nosuchcommand`) is an ordinary line and so an ordinary message, as live, where Claude answers it.
- Attachments, in any block order: each `image` or `document` block with a `source.data` becomes an attachment, named
  "Image 1", "Document 1"… by kind within the message, with `data` from the base64 (nil when it does not decode; a
  `source.type` of `text` is the text's UTF-8) and no `fileURL`. A line with blocks and no text is a message with empty
  text. Attachment ids are the message's id with the last bytes stepped by position, so a reload gives equal entries.
- File mentions: Shuttle sends each file as a line `@"<standardized path>"` at the end of the text, after a `\n`, and
  the CLI writes an `attachment` line of type `file` (its `filename` the path) after the user line. Such a line adds a
  `.file` attachment (`fileURL` its `filename`, `name` the last path component) to the user message before it, while
  that message is still its turn's last row, and only when the text's trailing lines, each exactly `@"<path>"` or
  `@<path>` with an absolute path, include one for the same standardized path. That line is removed, so the text is
  what Chris typed, as live shows it, and a files-only message ends with empty text. A mention typed inside the text
  (`@/abs/note.txt What is…`) stays as written with no chip, as live shows it.
  An `attachment` of type `queued_command` is a message sent while a turn ran, which has no user line: it shows in
  that turn, under its `source_uuid`, and starts none. Only `commandMode: "prompt"` from a person counts (origin kind
  `human`, or no origin); task notices and relays are saved the same way. Another session's message (origin kind `peer`)
  gives a line in that turn, a subagent's report nothing. Other `attachment` types are skipped.
  The title drops trailing mention lines too, so a session is never titled `@"…"`.
- `system/compact_boundary`: `.compacted`, held until it has a place. The CLI writes the boundary before the
  `/compact` command line, so the notice is emitted as soon as the next turn has started (after its user message,
  which is where live puts it), before the next row of the open turn if one comes first (a compaction during a
  turn), or at the end of the file. Live, the mapper maps the same line to `.compacted` inside the `/compact` turn,
  after the sent message. System lines never reach the mapper in history, so the notice comes once.
- `system/local_command` whose content starts with `/`: an unavailable command (`/help`, `/status`…), which has no
  caveat and no tags. It starts a user turn with a user message of that text, `isCommand` true, id the line's `uuid`.
- `system/local_command` with `<local-command-stdout>`: `.commandOutput(id: <line uuid>, text:)`, the text through
  `LocalCommandText.stripped` as live; empty output (`/clear`) gives no row. `/compact`'s output is a user line
  (`Compacted`), which is not shown, because live skips its replay and the `.compacted` notice says it.
- Assistant lines and tool-result user lines go through a `ClaudeEventMapper`, so history and live give the same rows,
  ids, tool calls and file changes. The history file names two fields differently, `toolUseResult` and
  `thinkingDurationMs`, and the wire decoder reads both names.
- A call shows "You denied this" only when its decision is `reject` from `user_reject`, and only on a line with a
  single result; a rule's or hook's decision is a plain error. Live, the decision is in the line's `tool_result_meta`,
  under the call's id. The saved line has no such list: the decision is the line's own `permissionDecision`.

History has no `result` lines, so the reader owns turns: it keeps only the mapper's row events (text, thinking, tool
call, tool result) and drops its turn events. A turn ends at the next turn start or at the end of the file with
`.turnFinished`: the turn's tokens (see [Stats from history](#stats-from-history)), outcome completed (interrupted
when marked), and a duration from the turn's first line's `timestamp` to the last line of its own conversation
before the next turn: an assistant line, a tool result, an interruption marker or a command's output
(`system/local_command`, `<local-command-stdout>`). Meta, sidechain, compaction, title and other bookkeeping lines
never count: the CLI writes some of them seconds after the turn. Lines are not always written in time order, so a
negative duration becomes zero. A row arriving with no turn open opens an agent turn. The reader never emits
`.sessionStarted`, so loading history never clears `lastError`.

The entries end with `.modelChanged` for the last main-thread assistant line's `message.model` (sidechain lines and
the CLI's `<synthetic>` stand-in don't count), so a session opened from history shows the model it ran, matched
through the catalog, rather than the recommended one. The request is untouched: `showRequestedSettings` still lets a
model the request sets win, and a resume launches with the session's own settings.

**Checklist at load.** After `.modelChanged` comes `.checklist`, last, when the session has one. `ClaudeEngine` reads
the CLI's store for the session id under its `tasksRoot` ([Checklist store](#checklist-store)) and hands it to the
reader, which then uses it as is, unless [the checklist tool](#the-checklist-tool) left a later list. Without a store the reader rebuilds the list from the history's own main-thread
`TaskCreate`, `TaskUpdate` and `TaskList` calls (spike Q13 §8–§9), matching each result line to its call by
`tool_use_id`, since parallel results arrive in any order:

- `TaskCreate`: a pending step with the id from the result's `task.id` and the subject and `activeForm` from the call's
  input (the result has no `activeForm`).
- `TaskUpdate`: nothing unless the result says `success: true`. `statusChange.to` sets the status, and `deleted`
  removes the step. Every other name in `updatedFields` takes its value from the call's input: `subject`,
  `activeForm`, `owner`, and `blockedBy` appends the input's `addBlockedBy`; `blocks` appends this id to the
  `blockedBy` of each task in `addBlocks`. An id the list doesn't have changes nothing.
- `TaskList`: its `tasks`, in their order, become the list, so a step a subagent created (whose own calls have no
  results, §10) appears with the next listing. A listing omits `activeForm` and blockers that are already done, so a
  step keeps the `activeTitle` and `blockedBy` ids it had; the replay of the captured session then equals its store.

A result line holding more than one tool result changes nothing, since its `toolUseResult` can't be matched.
`updatedAt` is the `timestamp` of the last result line that changed the list. A history with no such call gives no
`.checklist`; one whose calls leave nothing gives an empty list. Sidechain lines never reach the replay.

Head reads (`JSONLines.forEachLine`) stay linear in the bytes read: real history files have lines of several MB
within their first 400 lines. Each chunk is searched only from where the last search stopped, and read lines are
dropped from the buffer only once they fill half of it.

## Rewound messages

Going back to an earlier message (`/rewind` in the terminal, editing a message in the desktop app,
`rewind_conversation`, `--resume-session-at`) removes nothing from the session's file. The next line just names an
older line as its `parentUuid`. `ClaudeRewinds` finds what was left behind and the reader skips it, so the thread, the
changed-files cards, the stats and a rebuilt checklist cover only what Claude still knows.

**The rule.** A line that starts a branch and names a parent that already has a line after it removes that line and all
that follows from it, compactions included (a boundary names the line before it only in `logicalParentUuid`). One with
`parentUuid` null, after a rewind to the very first message, removes everything before it. An absent `parentUuid` says
nothing. `rewind_conversation` and the desktop app also write a `last-prompt` line with `rewound` and the first removed
line as `cutUuid`, at once. It counts too, since the session can be closed before another message. The terminal writes
none, so a branch is what usually tells.

**What starts a branch.** A user line, meta or not (after a rewind, `/exit` begins with its hidden caveat), or a
`system/local_command` (`/context`). Not these, which share a parent without a rewind:

- Tool results: calls made together each answer their own call, and with two CLIs on one session a late answer can come
  after newer messages.
- The `/compact` line beside its own compaction boundary, which is newer than the line. Going back to where an older
  compaction happened does remove it. The summary after a boundary starts nothing either. "Summarize from here" and "up to here" in
  the rewind menu are saved like any compaction and remove nothing.
- An interruption marker, which can stand beside an `api_error`.

**Two CLIs.** A second CLI can go back while the first still runs a command. What the first saves then follows a removed
line: a result or a note is removed with it, but a reply brings the whole removed part back. In a recording Claude
remembered that reply's branch and not the newer message, so hiding it would hide what Claude knows. Both are shown.

**Not used.** Following parents back from the last line drops the results of parallel calls, over 10,000 in this Mac's
sessions, and whatever another CLI wrote at the same time. Session ids don't matter: a fork by an older CLI holds the
first session's lines under their own id.

**The sidebar's time** is still that of the last message in the file, removed or not: that is when the session was last
used, and leaving removed ones out would take reading every file whole at each listing.

Checked 2026-12-27 on 1,785 saved sessions with Claude Code 2.1.358: only the two with a real rewind changed.

## Lines about other sessions

`ClaudePeers` and `ClaudeReminders` turn what the CLI and the desktop app write about other sessions into
`SessionLine`s, for the live mapper and the history reader alike. A line that begins a turn comes before its
`turnStarted`, one that arrives during a turn joins it.

| Form | Line |
|---|---|
| Live: `isReplay` user line with `origin.kind` `peer`; saved: `turnOrigin` `peer`, or a `queued_command` attachment with that origin | received |
| `origin.members` (several messages the CLI joined) | one received each |
| `system/peer_message_hold` with `state` `held` | held |
| `SendMessage` to another session, once its result says `success` true or false | sent, in place of the tool row |
| `start_session` of Shuttle or the desktop app, once its result begins `Started ` | started, in place of the tool row |
| Reminder: "The user started your proposal task_…" | started, with the brief of the call that proposed it |
| Reminder: "The session "…" you started (local_…) finished a turn" | finished |
| The same with "ended its turn with an error", "was stopped before its turn finished", "did not finish its turn" | failed |
| Shuttle's own envelopes (`SessionEnvelope`) | finished, failed, brief |
| Text beginning `Background (from the session that started this one):` or `Task (from …):` | brief |

- **Session or subagent.** Both arrive as "Another Claude session sent a message". The tag that opens the text decides,
  since a subagent's report can quote the other one. For `SendMessage` the address (`local_…`, `uds:…`) or a
  `recipient_kind` of `session` decides, then the result: `pin` and `resumedAgentId` are a subagent's. A failed send to
  a name no subagent of this thread has is taken as meant for a session.
- **Whose session.** `local_…` is the desktop app's id and goes through the injected lookup; its "finished" notes name
  the CLI's id themselves. A socket is looked up in the CLI's `sessions/<pid>.json`, live only and only while that
  record names the same socket, since a process id says nothing about a saved message.
- **Not the user's.** `turnOrigin: "host_synthetic"`, and text beginning `<side-sessions-event>` (older versions mark it
  `sdk`), begin an agent turn and show no message. A desktop brief doesn't say who wrote it, so `entries(from:)` takes
  `startedBy`; without it the line says "another session".
- The failed forms come from the desktop app's code; no saved session here holds one.

## Session records of the desktop app

`ClaudeDesktopSessions` reads `~/Library/Application Support/Claude/claude-code-sessions/*/*/local_<id>.json`, one file
for each session, named by the desktop app's own id. `cliSessionId` is the id Shuttle knows, `spawnedFrom.sessionId` the
parent's own id, `spawnedFrom.btw` a side chat, `lastFocusedAt` (milliseconds) when the user last had it in front. The
files are private to that app, so anything missing gives no record and no error. A file that isn't whole keeps what it
said before until its date or size changes again.

A file is 300 KB on average, nearly all of it tool settings, and those use the same field names. `JSONFields` therefore
walks the whole object, skips what is nested and decodes four fields. Looking only at a file's start and end would be
faster and depends on the order of the fields.

Measured 2026-12-25, optimized, 1,188 files (354 MB) already in the file cache: 0.20 to 0.23 s for the first reading,
0.8 s at background priority, against 1.9 s for decoding them whole; 2.1 ms for a repeat with nothing changed, against
1.8 ms for `FileManager` listing the folder with dates and sizes; 4 MB more memory. `sessionID(forLocal:)` reads only the
file it is asked for.

`DesktopFilesTests` compares the links with a full decoding of this Mac's files. `scripts/check-clis.sh` prints the result
as a warning, never as a failure.

**Kept between launches.** `desktop-sessions.json` in Shuttle's storage holds the fields read from each file with its date
and size, so a launch reads only the files that changed: it was all of them, 354 MB. It is written when 20 or more
were read at once, so a working session doesn't rewrite it, and only its user can read it, since it holds titles. A
session's file that couldn't be read isn't in it, so the next launch tries again. A cache that can't be read counts as none. `records()` lets one caller read at a time; the others then find everything there.

## Stats from history

History has no `result` lines, so each turn's `.turnFinished` carries the sum of `message.usage` (`input_tokens`,
`output_tokens`, `cache_creation_input_tokens`, `cache_read_input_tokens`) over the turn's main-thread assistant
lines. The CLI writes one API message as several assistant lines that repeat the same final usage, so each
`message.id` counts once in the whole file (even if a turn starts between its lines), in the turn of the first of
its lines with readable usage. Readable means `input_tokens` and `output_tokens` are numbers; a missing cache count
is 0, as live. A message none of whose lines in the turn is readable, or a line with neither usage nor id, makes the
turn `tokensKnown: false`. The CLI's `<synthetic>` stand-in replies (an API error, an empty answer) come from no API
call and are not counted either way. A turn with no assistant line (an unanswered message, `/clear`) has zero
tokens and stays known. Usage on an assistant line that arrives with no turn open and gives no row is not counted.

Spike Q13 §7 found these sums equal to live `result.usage` in every turn, and `HistoryStatsTests` checks it against
two captured pairs, one of them with file edits and a foreground subagent. Subagents are left out on both sides:
their lines are sidechain lines (in their own files), and `result.usage` excludes them, which is what Chris chose for
Tokens. Active is the reader's turn duration, which came 8–25 ms short of `result.duration_ms` per turn; Lines are
the same tool-result file changes live counts. A background subagent's handback starts its own turn (see `peer`
above): the window run's session read 44 s Active from history against 24 s live until it did
(`claude-p5-history-peer-handback.jsonl`, the session up to the relaunch, now 24.2 s).

## Subagent transcripts

`ClaudeEngine.transcript(.transcript(url))` reads a subagent's `agent-<id>.jsonl` with the history reader in
transcript mode: every line is a sidechain line, so those are kept (meta lines still are not), and only `user` and
`assistant` lines are read, so there is no compaction notice, file chip or checklist. Tool calls, results and texts
follow as in a session (spike Q13 §3). What the user never wrote doesn't look as if they had:

- **The prompt**, the first user line, is a `.brief` line from "the main conversation" and opens an agent turn.
- **The report** is often the `message` of a `SubagentHandback` call (six of seven saved transcripts, 88 of the 153
  from `sdk-cli`, December 2026), mostly with no text before it. As a call it would fold into the work line, so the
  reader makes it a reply and drops its result. It ends its turn: some subagents add a line such as "I sent the
  report", and in Answers only the turn's last text would hide the report. An empty one stays a call.
- **A later message** from the agent that started it is a meta line whose `origin.kind` is `coordinator`. It is a
  `.received` line and begins a turn, so the time between isn't counted as work. The CLI's first line and its closing
  "Address this before completing your current task." are left out. Other meta lines are the CLI's own reminders.

Codex's `thread/turns/list` gives a subagent's thread without its prompt, and its report is an `agentMessage`.

The URL may be a raw `output_file` path when that was not a link; a file that can't be read
throws `transcriptUnreadable` with its name, and a `.log` output throws `noTranscript`, since a log is plain text
Shuttle tails itself.

## Deleting a session

`deleteSession` moves the `<id>/` folder beside the session's `<id>.jsonl`, if there is one, and then the `.jsonl`
to the Trash (`FileManager.trashItem`; tests inject a move into a temp folder). Folder first: if a move fails, the
session is either whole or only its folder is gone, never a session file deleted with its folder left behind; a
failure on the folder leaves the session fully listed. Nothing else in the directory is touched. The id
must parse as a UUID before any path is built, so it can't name another file; an id with no file throws
`sessionNotFound`. If the id has a file in more than one of the folder's directories, each is trashed.

## Opening a session in the companion app

An engine can name another app that continues its sessions (`EngineDescriptor.companionApp`: a name and the start of a
link, which the session id completes). For Claude that is the desktop app, with `claude://resume?session=<id>`: it
adds the session to its own list, or unarchives and shows it when it has it already. The link was read from version
19.39161.7 of the app and is not documented, so an update may change it. `/desktop` can't be used: the CLI has it only in
its terminal interface.

The app refuses a session that is running elsewhere, and two processes must not write one file, so
`releaseForCompanion` first suspends the session's process (see [Idle shutdown](#idle-shutdown)) and throws
`SessionIsRunning` when one is left. It then drops the session's controller and deselects the session, so choosing it
again loads what the other app added. A controller with an unsent message is kept. The menu item shows only when the
engine has listed the session (`hasSavedHistory` also counts messages not saved yet) and an installed app takes the
link.

## Workspace

`Workspace` owns the projects, the sidebar's session list, title overrides, the selection, and every controller the
app has made. `<storage>/workspace.json` holds the projects, title overrides by session id, by session
id the session's settings (see [Session
settings](#session-settings)), the recent folders, the agent-assigned ids (`aliases`, see [Agent-assigned session
ids](#agent-assigned-session-ids)), the last-used engine (`lastUsedEngine`, see [One agent per
session](#one-agent-per-session)), the project a message was last sent in (`lastUsedProject`), the defaults (see [Session defaults](#session-defaults)) and the generated titles
with the sessions that got none (see [Session titles](#session-titles)) and the marks (see [Session
status](#session-status)), written atomically after each change. A file
that cannot be read or decoded is renamed `workspace.json.unreadable` (replacing an older
one) and the workspace starts empty; a missing file just starts empty. An `aliases` or `lastUsedEngine` or `defaults`
or title entry of another type reads as empty and costs nothing else. The selection is not saved (see [The start
page](#the-start-page)); an older file's `selection` is ignored. Removing a project clears a selection in it.

**No folder.** `noFolder` is a built-in section with a fixed id (`Project.noFolderID`), for sessions without a project
folder. `sections` is it among the projects, in the user's order (see [Folder order](#folder-order)); every lookup by
project id and every loop over what is listed, watched or shown goes through `sections`, so what these notes say of a
project holds for it too. `projects`, removing and saving leave it out. Its folder is `<storage>/No Folder`, kept as its
real path, because the agents file a session under the real path of the folder it ran in and the storage may be reached
through a link. `addProject` returns the section for that folder, whatever path leads to it, and `noteFolderUsed`
ignores it. A project saved at that folder, which an older Shuttle could add, and a recent folder that is it are left
out on load: the project would otherwise take over the section's sessions, in its own mode. Loading compares as text, without case, with the folder's real path and the storage's own
path to it: resolving every saved folder could wait for a hung network volume at each launch. A project saved through a
link elsewhere is therefore missed there; `addProject` resolves the folder just picked and does catch it. The folder is
made just before a process starts in it, by the controller's open (first or later, whatever asked for it) and by a
catalog reading, so deleting it breaks nothing and it doesn't exist until it is used; one that can't be made fails the
open. A project's folder is never made. What such a session opens with is under [Session defaults](#session-defaults).

**Listing.** `refresh()` asks every engine once for all sections' folders, all engines at the same time, and keeps the
answers by project and engine (`summaries`). Each engine's rows show as soon as it answers; `refresh()` returns when all
have. A listing that throws changes nothing: the engine's earlier rows stay, and a project it never listed stays "not
listed yet", which is not the same as listed with no sessions. Everything that asks whether a session or a project is
listed asks about the ref's own engine. A summary belongs to the project whose folder has the same `FolderPath.key`, so
a trailing slash makes no difference, and a project added through a symlink works because an engine answers with the
folder it was given. The list is rebuilt from that cache, the overrides and the live controllers, so `newSession`,
`rename` and `removeProject` show at once without a refresh. A session's title is its override, else the next name in
[Session titles](#session-titles); renaming to an empty or blank title removes the override. A controller the workspace
started whose session the engine does not list yet appears as "New session" (or its typed or generated name), dated when
it was created; once the engine lists it, the engine's entry replaces it. Each project's list is newest first. When any
hosted controller's turn stops running (`onTurnEnded`), the workspace asks that session's engine again, so a session
that finished in the background gets its saved title and time. The other engine is left alone: asking Codex starts a
server. Projects are matched by standardized path without a trailing slash (`FolderPath.key`), so adding a folder twice,
whether picked or dropped, returns the first project. A row's id is its whole `SessionRef`, not the session id: a
session file with no recorded folder in a shared directory is listed under two projects, and a bare session id would
give two rows of one `List` the same id.

**Saved history.** `hasSavedHistory` is false for a session the engine's last listing lacks and whose controller holds
no message yet (a new session before its first send), so the delete confirmation says "It has no saved history."
instead of "Its history moves to the Trash." A session with a message is treated as saved even before a refresh
lists it, since the delete asks the engine afresh.

**Controllers.** Keyed by engine and session id, not by project: a session file with no recorded folder in a shared
directory can be listed under two projects, and one session must never run in two processes. A controller still runs
only in the folder of the project it was made for. When the ref asks for another project's folder, an unused history
controller (idle, nothing unsent) is closed and replaced by one for that folder; a controller that started, or holds
unsent messages, stays, and the other project gets a closed, read-only controller with the history and "This session is
open in <project>. Continue it there." Delete and busy checks stay by session id. `newSession` passes a fresh lowercase
UUID as `newSessionID` (history matches ids by exact string) and the engine's defaults (see [Session
defaults](#session-defaults)), and starts the controller synchronously. `controller(for:)` returns the existing
controller, after its history load if one is in flight, or makes one with `resumeSessionID` and loads its history;
nothing starts until a send (or an edit), or the first typed character where the engine allows it (see [Opening while
the user types](#opening-while-the-user-types)). A history controller that never started is closed and dropped when the
selection moves away from it or its project is removed, so a view still holding it cannot start a process the workspace
does not know; selecting it again loads it again. A suspended history controller is idle and unused again, so it is
dropped the same way once its task list is written (see [Saved task lists](#saved-task-lists)). One whose open failed
while it holds unsent messages is kept (it is not unused): the messages and the error stay until a send delivers them or
the session is deleted. An open failure with nothing unsent (an edit's) is not kept; the editor showed it. A started
controller stays, and `terminateAllNow()` reaches it, until its session has ended and the engine lists the session: then
`controller(for:)` closes it and returns a fresh history controller, so the thread can be resumed instead of answering
"The session has ended." A session that ended before anything was saved keeps its ended controller. A ref whose project
or engine is gone gets a controller whose open, history and delete fail with "This session's project or agent is not
available."

**Running.** `isRunning` (the sidebar's dot) is true while the controller's model has a running turn or a running
task; `isActive` also while a tool, plan or question card waits, its turn over or not (see [Session
lists](#session-lists)).
A controller is busy while it is running, an approval waits, the CLI holds a queued message, an edit
is going back, or a message it sent is still unanswered. A message is unanswered from `send` (also while the session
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
any project, is busy, or if a delete of that id is already in progress. A session started in this launch that has no
message and that no listing has ever shown is forgotten without asking its engine: the engine has nothing of it, and a
missing CLI would otherwise make the row undeletable. For any other session the engine is asked whether it lists
the session (afresh, not from the cache; a session that never saved a message has no files, and the engine would report
it missing). If that listing throws, so does the delete, and nothing has changed, the running process included: a
failed listing can't say that there is nothing to delete, and forgetting the title and settings of a session that still
exists could reopen it in another mode. A ref whose project or engine is gone fails the same way. The
delete is refused if the session is busy once the answer is in. If the engine does not list the session, it is also
refused when the thread grew meanwhile, even with the reply finished: the answer may be older than that message. A
session the engine does list is deleted with whatever was added to it.

Then the session's controllers are dropped and closed, and the delete waits for those closes, so a session started in
this launch and now idle can be deleted. While a delete runs, its session id is marked across the workspace:
`controller(for:)` makes no controller that is kept, so a send to a new one opens nothing (it shows "No live session
to send to."), and the delete checks again for a process (see [Session controller
lifecycle](#session-controller-lifecycle)) just before the engine call, which names the session by its agent id. Only
after the engine removed it, or did not list it, are its override, title entries, settings and a selection naming it
cleared. Its row leaves the cached listings in the same step, because the refresh that follows may fail and would then
keep it. If the
engine's delete throws, the list is rebuilt, the override and selection stay, and the error is rethrown; the session
can be loaded again from history.

**Folders.** `recentFolders` (newest first, at most eight, no two with the same standardized path) is saved in
`workspace.json`. `noteFolderUsed` is called on a session's first send and by `changeFolder`. `changeFolder(of:to:)`
adds a project for the folder if none matches, then starts a new session there with the old session's settings
(including any still queued while it opens), minus the new folder from its extra folders, and selects it;
`newSession(like:)` copies settings the same way, the mode included (see [Session
defaults](#session-defaults)). A project it adds is listed at once, so its earlier sessions show
without waiting for a history change. Both switches return a `SessionSwitch`: the new ref, or `.refused` with a
sentence for the user. A folder that is already the session's project is refused. The old session leaves the sidebar,
its process is closed and its title and settings are forgotten, when the workspace started it in this launch, it has
no saved history (see **Saved history**) and it is not busy: a new session starts its process at once, so "no messages
yet" is the test, not "no process". A session from history, or one with messages, stays where it is.

**Activity.** The workspace keeps `planUsage` (see [Plan usage](#plan-usage)) and each session's task list (see
[Saved task lists](#saved-task-lists)). `runningWorkCount` sums `model.runningWorkCount` over every hosted
controller, for the quit confirmation and the title-bar count. `onNotice` passes each hosted controller's notices on as
a `SessionNoticeEvent` with the ref, the session's sidebar title (else its typed or generated name, else "New
session") and the
engine's display name; a dropped controller's notices are ignored. `transcriptController(for:of:)` asks the ref's
engine for a transcript and returns a read-only controller in the ref's project folder, or nil when the engine
throws; it is not hosted, so nothing counts, saves or suspends it. The idle check is described under
[Idle shutdown](#idle-shutdown).

**Refresh order.** Each fetch takes a generation number per project and engine; an answer that arrives after a later
fetch of the same project and engine started is dropped, so an older listing never brings back a session a newer one (or
a delete) no longer has, and one engine's refresh never drops another's answer.

## Search

Spec: `docs/superpowers/specs/2026-12-27-session-search-design.md`. `SessionSearch` holds what the search window shows
and does nothing while that is closed. `SearchIndex` keeps the text of every session in `search.sqlite` beside
`workspace.json`, in SQLite's full-text search (FTS5), which comes with macOS.

**What is searched** is what the thread shows as conversation in every density: `SearchPassage.all(in:)` takes the
user's messages, replies, answers to slash commands (`.commandOutput`), lines about other sessions with their text, and
questions and plans. Claude keeps a question's and a plan's text in the call's result, Codex in its input, so both are
read. It goes by the entries of `AgentEngine.history(of:in:)`, so rewound messages are out without a rule of their own,
and names each passage by its `ThreadItem`'s id, not the event's.

**One rule for titles and messages.** `SearchWords` cuts what was typed at white space, and each word at its signs:
`session.ts` is `session` followed by a word that starts with `ts`. It makes the FTS query from that, each part quoted,
so nothing typed is query syntax. It also finds the words in titles and snippets, for the marks. Its idea of a letter
follows FTS5's `unicode61` closely enough. The words go into the query as typed, not folded, since Foundation makes
"ss" of ß and takes the accent off ή, and FTS5 doesn't; text without spaces, such as Japanese, is one word there and is found from its
start only.

**The database.** A passage's row number is its session's number times 2²⁴ plus its place, so that a session's passages are
one range, which is how they are deleted: FTS5 has no index on its other columns. `ORDER BY rank, rowid DESC` then gives
the best message first and of equals the newest. The snippets come from one more reading for all sessions together: one
query for each took 210 ms for a single letter over 119 sessions, together they take 11 ms. The file is checked when it opens (`quick_check`, about 10 ms); one that is
damaged or has another `user_version` is deleted and filled again. It is made with mode 0600 before SQLite sees it, and
SQLite gives its journal the same.

**Keeping it current** happens as the window opens. A session is read again when `updatedAt` isn't what was stored,
whole, four at a time (measured: 203 Claude sessions take 10.5 s one by one, 2.9 s by fours). The stamp is left out when
the reading began less than 2 s after `updatedAt`, since Codex gives whole seconds and the agent may still be writing. A
session is dropped only when its agent has listed every section and it isn't there (`listedForSearch`). An agent that
hasn't answered yet, as right after launch, is asked for again every 0.5 s while the window is open. Closing cancels
what hasn't begun; what is in hand is stored. The database is closed with the window.

**The chosen result** goes back to the top with each new query, and stays the same session when readings bring more
results. Return waits for the results of what was typed last.

## Search window

`SearchPanel` puts the search in a panel of its own, as the menus are, and not in an overlay: an approval card or the
message box takes the focus in its window when it appears, and what was typed next would go there. The dimming is an
overlay in the main window, so the toolbar isn't dimmed; a click anywhere in that window closes the search and does
nothing else. An open menu closes first: its key monitor sees every key of the app. The panel is a child window, so it moves and hides with its parent, and stays when another app comes to
the front. `SearchField` gets the arrows, Return and Escape as commands (`doCommandBy`), which AppKit doesn't send while
an input method is composing. The menu's ⌘F goes to `SessionSearch` itself and not through a focused scene value, which
the panel would hide; without a window it opens one first. ⌘F while it is open gives it the keys back and selects its
text.

## Session titles

`Workspace.name(of:listedAs:)` picks a session's name: the one typed in Shuttle (`titles`), else the agent's own (a
listing with `hasTitle`), else the generated one (`generatedTitles`), else the listing's first words, else "New
session".

**When.** `TitleAttempts` holds the rule: ask when the first reply starts, and after a failure once more, when the
failure and that reply's end have both happened, in either order. A session with a typed or generated name, or in
`titlesGivenUp`, is not asked for, nor is one whose cached listing has a title, and none of these needs a listing; a
name that came in before the retry ends the attempts the same way. Neither is one asked for whose thread has no message
with text yet. A session from before titles
existed has none of these, so its next message asks, naming it after the thread's first message with text.

**Asking afresh.** Claude Code sometimes names a session itself, and a Codex session can be named in Codex's own app, so
the project is first listed again for that engine. The check reads that listing's own answer, not the cache: a newer
refresh under way makes the answer stale for the cache, which then still holds the old entry. The names are looked at
again after the listing, since a rename can come in meanwhile. A listing that fails counts as a failed try, because
asking anyway could replace a name someone gave. When both tries ended at the listing, the agent was never asked, so
nothing is remembered and the next message starts the attempts over (`hasReachedAgent`).

**Nothing waits for it.** `makeTitle()` goes to the session beside the delivery chain and is not counted as work, so a
message goes out at once and the session can be suspended, deleted or moved to a new CLI while a title is pending.
Every error is nil and reaches neither the thread nor `lastError`; `lastActivityAt` does not move.

**A process that goes** (a close, a suspend, a crash or the quit) cancels the request, which ends Codex's throwaway
thread at once, and starts the attempts over. A listing under way is not cancelled with it, since it already replaced
any older one for the sidebar, but nothing is asked after it. A request cut off that way says nothing about whether the
session can be named, so it is not one of the two failures, and the next message asks again.

**Storing.** A title is stored, and two failures are remembered, only while the controller is still hosted and its
session is not being deleted. The list is rebuilt from it at once: a Codex name is saved where no watched folder
changes, so nothing else would announce it. A typed name that came first still shows; the generated one is kept beneath
it and shows if the typed one is cleared. `generatedTitles` and `titlesGivenUp` are saved in `workspace.json`, and
deleting or forgetting a session drops both of its entries.

## Sub-sessions

A session can start others, message them and hear back. The agent's own messaging carries what sessions say to each
other; Shuttle adds starting, waking and the report of a finished turn. An engine says whether its sessions can
(`EngineCapabilities.hasSubSessions`). `WorkspaceFamily.swift` answers what an agent asks, `FamilyReports.swift` sends
the reports and `FamilyBrake.swift` stops loops. What only matters while Shuttle runs is in `FamilyWork`; `links`,
`waitingReports` and `owedReports` are saved in `workspace.json`.

**Family.** `starter(of:)` follows only Shuttle's own `links`, and only those sessions owe reports. `familyTop(of:)` also
follows the links of the companion app, for the names, the list, waking and the brake. A side chat ends the chain: it is
a top of its own.

**Roles.** The controller asks for role and name at each open. A session with a starter or a parent is a `child`, any
other a `parent`. A session without a folder gets neither, and is refused should it ask.

**Asking first.** A start shows its card unless the mode never asks, or the agent says the user asked for it. Its word
counts only in a turn the user began: in one that a report or another session began, nobody was there to ask.

**Requests.** Each is in `FamilyWork.requests` until it is answered or withdrawn, or its process ends. Every step after a
wait checks `isOpen` first and only `answer` takes a request out to reply, so none is answered twice, and none after its
session was opened again (`openCount`). A withdrawn request gets no answer, since the agent has stopped waiting.

**Starting.** The link, the title and the owed report are set before the session opens, because the opening asks for the
role and the name. `startSubSession` takes the settings a copy would take, leaves the selection alone, and gives a named
model only the effort and speed it has. The brief goes once the process is up. When the open or the brief fails, or the request was
withdrawn meanwhile, also while the brief was on its way, the session is forgotten, its row with it, and its own failure notice is swallowed:
the tool's answer says it. A withdrawn start leaves the session alone once the user has written there. A turn that is
over before the start has been answered is looked at right after the answer. The answer to a start that worked begins with `Started session "<title>" (session_id: <id>)`,
since the thread's line about it is made from that text; no refusal may begin with "Started". The limit of four is checked when the agent asks and again when the user clicks "Start".

### Names in a family

A session gets its Shuttle title as the name others use only once it is in a family. Until it has a real title (typed,
generated or the agent's own) it is not named, because a name the agent keeps would stop Shuttle from asking for a
generated title. The first words of its first message are used only after Shuttle gave up on a title. `passNamesOn`
compares each running session's title with the name it was last given, whenever the lists are rebuilt.

### Reports to the parent

**Owed.** A sub-session owes a report from its brief on, and again when a message of its parent arrives, before a turn or
during one. The end of the next turn settles that:

- Finished: the end of the turn's last text goes to the parent, unless the sub-session messaged it in that turn. With
  background tasks running it stays owed (`awaitsTasks`), and the turn that ends without any is the one reported.
- Failed, or the agent went, also before any turn began: the error goes.
- Stopped by the user: nothing goes. A turn of the user's own that is stopped while the report waits for tasks changes
  nothing.
- Stopped by the brake: the parent hears that, or it would wait for an answer that never comes.

**Overdue.** The idle check, once a minute, also looks at what is owed. After 10 minutes without an event the report goes
with the reply given before the wait (`repliesKept`), and
names the tasks that still run. What only the
user or a sibling (`asides`) asked meanwhile neither settles the report nor gets into it. The tasks
are remembered: they count neither for the limit of four nor for the next
report. When no task runs any more and no turn answers the last one, a minute is enough. A waiting approval or question
holds the report back for as long as it takes.

**Handing over.** Reports wait by parent, and all of them go in one message once it can take them: a process is up, no
turn runs, and no message of the user is on its way. A sleeping parent is woken first. A session
whose last message failed to go is never woken by itself, since opening it would send that message; its reports wait for
the user's next one. `delivering` allows one handover
at a time per parent, so reports that come while it opens join that message. After a turn the user stopped, waiting
reports don't start the parent again: they go with the next report or the user's next message.

**With the user's message.** Reports that wait when the user writes to an idle parent go in front of that message, in the
same line to the agent, and their lines are put above it in the thread, as the saved history has them. A text that
starts with "/" goes alone, since a command must come first. A report leaves `waitingReports` only when the engine's
`send` has returned, in that same step, so the next message on the chain can't carry it again. Such a message sets
`waitsUntilWritten`: a new process holds what is sent to it for up to 3 s, and a process or a Shuttle that ends in that
time would take the report with it. When the send fails the
report goes again later; its line then shows twice until the thread is loaded from history.

**Notices.** A sub-session's "finished" notice waits (`heldNotices`) until its report is handed over, and is then dropped.
It is posted when the report can't go now: the parent was stopped, ended, is paused, is deleted or runs in another app.
Failures, approvals and questions are posted at once. The mark in the sidebar doesn't wait for any of this.

**Quitting.** `terminateAllNow` ends the agents, and from then on no end counts as an error, a finished turn or a report.
`owedReports` is saved when it changes, so the next launch, also after a crash, turns what is left into "cut off" reports
that wait for the parent's next message. A launch sends nothing.

A sleeping parent stays awake while a report is owed, except when the user opens it in the companion app.

### The brake

It counts the turns that a report or another session's message began, in all sessions of a family, within 10 minutes.
The eleventh runs and pauses the family; from then on reports wait and a turn that a message begins is interrupted.
A brief doesn't count, nor does a message that joins a running turn. Any message of the user in the family, or
`continueFamily(of:)`, starts the count over and hands over what waited.

The line about it is Shuttle's own and in no history, so each controller of the parent gets it again while the pause
lasts. A pause is not saved: after a relaunch nothing runs by itself anyway.

### A session that runs elsewhere

Before Shuttle opens a session by itself, for a report or the wake tool, it asks the engine whether a process has it open
(`AgentEngine.hasProcess(for:)`). It asks only when it has no process for the session itself, because Shuttle's own look
the same. Then the reports wait, and the wake tool says that the session can be messaged as it is. Claude Code keeps
`~/.claude/sessions/<pid>.json` for every running process. A file can outlive its process, so the pid must be alive, and
must not belong to a process that started after the file's `startedAt`. The same question tells the wake tool when a
session it opened can be reached; it waits up to 10 seconds and then says that it can't be.

### Sub-session envelopes

What Shuttle says to an agent for another session is a `<system-reminder>`, which the companion app hides and Shuttle's
history reader turns back into lines (`SessionEnvelope`). A report is a `<shuttle-report>` element with the session's id,
title and outcome. A brief is a `<shuttle-brief/>` element that names the parent, then the brief itself after the
reminder.

Everything from a session is escaped (`&`, `<`, `>`, `"`), so a reply that contains the tags shows as written and can
neither close the reminder nor add a second report. The brief is not escaped, since the agent should read it as it is.
The reader takes off every reminder at the start of a message, so a brief that begins with one has those tags escaped.


## Session lists

`SidebarSessions` gives a section's first rows up to its limit, plus any kept session further down, in date
order; the kept ones are the selected session and every active one (`Workspace.isActive`). The limit starts at 3.
"Show more" adds 5 while something is hidden; "Show fewer" returns it to 3 while the section has more than 3 sessions
and a raised limit. Limits are view state by project id, held by `SidebarView` so collapsing a section keeps them, and
not saved. Each section's rows are their own view
(`SectionRows`), which alone reads the sessions' activity, so a session that starts working redraws one section.
Neither row can be selected, so the arrow keys pass over them.

**Families.** A session with a `parent` goes under it (`SidebarSessions.lines`). A family stands where its newest session
would, and only its parent counts toward the section's limit. It is kept past that limit when any session in it is
selected or active, since a closed parent speaks for them. An open parent shows 5, then its own "Show more" and "Show
fewer". Which parents are open is in user defaults by session id (`sidebarOpenParents`); their limits are view state.
Side chats fold like sub-sessions. The status area's "Finished" is flat (`isFlat`). The
rows and the folder drag both take their list from the same initializer, so the drag counts the rows that show.

A closed parent's status is the most urgent in its family (`status(of:hiding:)`): approval, question, error, working,
else its own. A finished sub-session doesn't show on it. A parent opens when the selected session is in it: at a new
selection, at `Workspace.open` for one selected already (`openCount`), and when the link arrives after the selection. It
also opens when `Workspace.links` gains a sub-session, but not for one another app started, since the first reading of
its records would open them all.

Tests can't click the chevron in the list. In a row that can be selected, the table follows the mouse itself and takes
the button's release from the event queue, which `NSWindow.sendEvent` passes by; every later click in the test process
then goes astray. In an app that runs its event loop the chevron, the row and "Show more" each do only their own part
(checked 2026-12-25 with posted events).

`StatusArea` is the list's first content, so it scrolls with the folders; it is gone while nothing happens. Its rows
are buttons that can't be selected: a session shown twice under one selection value would make the
list pick either row, and the arrow keys would walk through the area. A click goes through `Workspace.open`, which also
counts a session that was selected already as seen. "Finished" uses `SidebarSessions` for its length. The current step
is read in `StatusDetail` alone, so a new step redraws one line; a change in a task's row works out the groups again.
Every folder row keeps room for the status icon, so titles line up.

## Who started a session

`SessionLink` names a session's parent. Shuttle's own are in `Workspace.links`, by Shuttle's session id, saved in
`workspace.json`; setting them rebuilds the lists, and the caller saves. Another app's are in `Workspace.records`, by the
agent's ids. Shuttle's win. A link's `parentID` may be either kind of id.

`rebuildSessions` gives each session the top of its chain (`SidebarSession.parent`), for display only. `parent(of:)` and
`children(of:)` give the direct link, which is who hears from whom. All of them count only sessions of the same agent in the
same list. A chain that leads back to itself gives nobody a parent, so every session shows once. `parent(of:)` answers
for a side chat too; `children(of:)` leaves them out. Deleting a session drops its link and those that name it.

Each refresh asks its engines for their records beside the listing and never waits for them. One reading runs at a time
for an engine; a refresh meanwhile gives one more after it, since the running one may have passed a file before it was
written. The lists are rebuilt only when the links differ: the times in the records change all the time.

## Folder order

`Workspace.moveSection(_:before:)` moves a section before another, or to the end. The projects' order is `projects`
itself; `noFolderIndex` is how many of them are above No folder. It is saved beside `projects`, which still never holds
No folder, so an older Shuttle reads the file and shows No folder first. A missing, unreadable or impossible index is
first or last. `statusGroups` and the reading of the lists without a session take the first section that fits, so they
follow this order too.

**The drag.** A folder is dragged by its name (`FolderDrag`) with a type of Shuttle's own, visible to this process only,
so the message box and other apps take nothing from it. The type must be declared in `Shuttle-Info.plist`, which Xcode
merges into the generated one: undeclared, the drag starts but no drop ever arrives. `FolderOrder.landing` picks the
edge between folders nearest the pointer and gives nil where the folder already is, which shows no line and takes no
drop. It works from the number of rows in each open folder and their fixed heights, not from views' frames.

Three ways that didn't work, tried 2026-12-24 on macOS 27.3:

- One drop target on the whole `List`: it gets the drops, but the list doesn't scroll at its edges. With a target on
  each row it does. While it scrolls under a still pointer, SwiftUI goes on reporting the row the pointer was over, with
  a place outside it, so `landing` takes any `y`.
- A target on each row and one on the list: the table under the rows then takes the drags over its empty space and turns
  them down. `FolderDropFloor` covers that space from where the last row reports it ends. A row that jumps out of view
  sends no last report, so it takes its value back as it disappears; kept, the floor would cover folders. Nothing says
  that a drag was cancelled, so the floor stays until the next drop.
- A `DragGesture` in place of a system drag: it stops without an end once the list scrolls.

`folderRowDrop` goes inside `sidebarRow()`: outside it the row loses its insets, and the list makes it 8 points taller.

## Folder threads

Each folder has one of the icon's five threads (`Project.thread`), shown as a small S before its name (`ThreadMark`).
A new folder takes the one used least, a tie going in the order teal, orange, gold, red, navy: red on the first folder
would look like an error. No folder is always navy and doesn't count as a use. The thread is saved with the folder in
`workspace.json`, so a move keeps it. Folders saved without one get theirs in their order when the workspace loads,
which saves at once. A thread this version doesn't know counts as none, since a value that failed to decode would lose
the whole file. An older Shuttle ignores the field, and drops it when it saves.

The folder's menu has the five as a row of marks (a palette `Picker`) under "Color". Their names aren't shown; they are
there for VoiceOver. A chosen thread is saved in the same place and counts as a use like any other. A menu draws images
only, so `ThreadMark.image` draws the same curve. Only the icon's five are offered: each has its own color for dark, and
an older Shuttle would drop a thread it doesn't know.

The mark has the chevron's column. The chevron follows the name and always shows: right on a closed folder, down on an
open one. Only the plus waits for the pointer.

## Folder names

"Rename" changes `Project.name`; `folder`, and with it where history is filed, stays. A name that differs from the
folder's own is `chosenName`, and an older Shuttle shows it too. An empty name, or the one it had anyway ("Shuttle ·
fix-login" for a worktree), goes back to the folder's own.

A chosen name replaces all of a worktree project's label, also when it is just "fix-login": `choseOwnName` says so,
since the name alone can't. A session that moved into a worktree says "My app · fix-login". The sidebar, status rows,
search and the window's subtitle use `label`. The folder chip and its Recent list, the start's question and the "already
in" refusal ask for `chosenName` first. What is about the folder on disk keeps its real name: the trust question and
"can't find the folder".

## Sidebar measures

The sidebar follows the status area's mockup (link in `docs/superpowers/specs/2026-12-23-status-area-design.md`), whose
290 px sidebar is 256 pt here, so its measures are times 0.88: status rows 43 pt, folder rows 28, icons in a 14 pt
column, small text 11.5. Titles stay at 13, the size of the rest of the sidebar. Icons, thread marks, titles and folder names
share two left edges, which `DisclosureGroup` can't do, as the list places its chevron and indents its rows; the folder
headings are therefore plain rows with a button. The list's `sidebarRowSize` is small, because a medium row is never
under 32 pt. It keeps 6 pt of its selection's width on each side, which `SidebarRowModifier` counts in. Even a small row
is at least 28 pt, so the line under the status area belongs to the first folder's heading.

A status row's identity (`StatusRow.ID`) differs from its session's: with the same one the list drew the folder's row as
a second status row.

## Sidebar background and selection

macOS draws a sidebar on glass and its selected row in the accent color, neither of which takes a color of ours.
`SidebarSurface` therefore lies over the glass, opaque and up to the window's top edge, lighter in an inactive window.
For the row, `plainSelection()` finds the `NSTableView` behind the list and sets its `selectionHighlightStyle` to
none, again whenever SwiftUI sets it back, and `SelectedRowFill` paints the row by the workspace's selection. The table
still selects: arrow keys, typing a title and VoiceOver's "selected" are its own, and only the highlight is gone. The
row looks the same with and without focus and in an inactive window, so its text needs one color, the main one, its
time included.

## Agent-assigned session ids

`SessionRef.sessionID` is Shuttle's id for the session's whole life: titles, settings, saved task lists
and the selection stay keyed by it. An engine with `assignsSessionIDs` ignores `newSessionID` and reports its own id
in `.sessionStarted`. When a hosted controller's live session reports an id different from its ref's, the workspace
records it in `aliases` (Shuttle id to agent id) and saves; history replay never records one. A later report replaces
it: a new session that never delivered a message reopens as a new session and gets another id. The workspace uses the
alias wherever the agent is asked by id (`resumeSessionID` for `controller(for:)` and the read-only copy, the delete's
listing and `deleteSession`); `transcript(_:)` takes the task's own output and needs none. A listing maps each agent id
that is an alias target back to its Shuttle id, so the sidebar shows one row and `isListed` compares the agent id.
Deleting a session, or forgetting an unsaved one, drops its alias. An alias recorded for a new session that is never
used stays in the file until the session is deleted or forgotten; it is never listed, so it shows nowhere.

## One agent per session

A session's engine is fixed once it has a message. `changeEngine(of:to:model:)` is the one way to switch: it refuses,
with the reason, unless the target engine is registered, the workspace started the session in this launch, it has no
saved history and it is not busy (asked in that order: waiting would not help a session that has messages). Its own
engine is no change and returns the same ref. Otherwise it starts a new session in the same project with the new
engine, the chosen model, the new engine's defaults (see [Session defaults](#session-defaults)) and the old extra
folders, forgets the old one as `changeFolder` does, and selects the new one. The old model, effort, permission mode
and fast mode mean nothing to another agent and are dropped; the defaults apply because a new session starts with the
last-used agent, so for the other one this switch is how the user gets there.

`newSessionEngine` is the engine of the session a message was last sent in (every send, through the controller's
`onSend`, and `changeEngine`), saved as `lastUsedEngine`; when that engine is not registered this launch it is the
first registered engine, and the saved value is kept. `engineDescriptors` lists the registered engines in
registration order.

## Refreshing the sidebar

Sessions started in a terminal or another app appear without a relaunch. The app calls
`Workspace.startWatchingHistory()` when it makes the workspace and `stopWatchingHistory()` when it quits.

**Directories.** Each engine names the folders whose changes may change a project's session list
(`historyDirectories(for:)`; Claude: the folder's confirmed history directories, else the projects root and the
directory its first session would go to, which another project watches too when one of its sessions moved there). That call
reads the disk, so the workspace resolves it off the main actor, at start, when a project is added, and for each engine
as it answers a refresh (a project's first session turns "the root" into a confirmed directory). The directories are
kept per project and engine. Resolutions run one
after another, so the latest wins; a project removed meanwhile is ignored. Paths are made canonical
(`HistoryWatcher.canonicalPath`: `realpath` through the deepest folder that exists), because FSEvents reports real
paths (`/private/var/…` for `/var/…`).

**Watcher.** `HistoryWatcher` (from Clarc's `DirectoryWatcher`) runs one FSEvents stream with file events over the
union of every project's directories, on its own queue, with 0.5 s latency. `watch` replaces the set and does nothing
when it is unchanged, since a new stream starts from "now" and anything written in between would be missed; a
changed set starts the new stream before ending the old one. Stream setup and teardown happen on the watcher's queue,
and the stream retains its callback context, so a late callback never touches freed memory; after `stop` callbacks
are ignored.

**What can't change a list** is left out first (`canChangeSessions(_:)`). For Claude that is anything below a session's
own folder, where its subagents write, for minutes at a time. What the desktop app keeps is then looked at again only
with the next change that counts.

**Which projects.** Only the engine whose directory holds a changed path is asked again. Within one engine, the path
belongs to the projects owning the deepest watched directory that holds it.
A write in a confirmed directory refreshes only the projects that watch it, more than one when a session moved there; a
path under the projects root in no confirmed directory refreshes the projects that have none yet (which watch the root);
anything else refreshes nothing. An engine that keeps all sessions in one directory names it for every project, so a change there refreshes them
all, in one call. A change that arrives while directories are being resolved waits for them.

**Coalescing.** The first change for an engine with no refresh pending starts a 2 s wait; later changes add their
projects to it; when the wait ends the pending mark is cleared and one refresh asks that engine for the collected
projects. A burst gets one refresh after it, and a session streaming its file refreshes its project at most, and at
least, every 2 s. A change during a refresh starts the next wait, so none is lost. A removed project leaves the wait,
which is cancelled when it holds no other; stopping cancels them all.

**What a refresh keeps.** `refresh(projects:engines:)` is `refresh()` limited to those projects and engines: the same
generation check (a stale listing cannot bring back a deleted row), the same rebuild (live controllers stay listed,
overrides stay), and it never touches `selection`. The list is reassigned only when it differs, so the sidebar is not
invalidated every 2 s while nothing changed. The rename sheet holds its own copy of the row, so a refresh never
resets it. A project's listing is stored only when it differs too, and `hasSavedHistory` asks the open thread before the
listing: else every refresh rebuilt the thread on screen, all its rows included.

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

## Drift record

Lenient decoding makes a CLI change silent: an unknown line decodes to nothing, and so does a known line whose shape
changed. The drift record makes both visible without touching the decode path. Beside each decoder sits a classifier
(`ClaudeWireDrift`, `CodexWireDrift`) that names what a message is and looks the names up in two lists: *handled*
(Shuttle uses it) and *ignored* (Shuttle skips it on purpose). A name in neither list is recorded as *unrecognized*.

- Claude names: `type:<type>`, `system:<subtype>`, `control_request:<subtype>`, `block:<content block type>`,
  `stream:<event type>`, `delta:<delta type>`, `result:<type>` for what is inside a `tool_result`, and `reply:<type>`
  for an image or document in a reply: skipped in what the user sent, but not from the agent. A line that decoded to a stream event is not classified, so the text
  and thinking deltas that make up most of a reply cost nothing extra. A stream line that decoded to nothing is
  parsed a second time (tool-input deltas, stop events, a subagent's own stream), which is how a new stream or delta
  type gets seen.
- Codex names: `notification:<method>`, `request:<method>`, and `item:<type>` for `item/started` and
  `item/completed`, and `result:<type>` for the content of a tool server's result. The two notifications `CodexConnection` drops never reach the session.
- *Unreadable* is recorded for Claude only, and only for the names in `ClaudeWireDrift.mustDecode`: lines that never
  decode to nothing on purpose (an approval prompt, a main-thread assistant line, task lines, a rate-limit line). Many
  other known lines legitimately decode to nothing (a subagent's own lines, a status with no mode, a replayed user
  line), so they are left out rather than recorded as noise. What this still misses is an optional field that
  disappears: it reads as empty. The live tests and `shape_diff.py` cover that.

`DriftRecorder` (ShuttleCore) keeps one entry per engine, name, reason and CLI version, with a count and the first and
last time seen. It stores names only, never message text, paths, ids or tool input; a name is cut to 80 characters and
there are at most 200 entries, so a CLI cannot fill the disk through it. A name not seen for 30 days is dropped, so
once Shuttle learns a name (it is added to a list and no longer noted) it leaves the record without anyone clearing
it. To clear the record at once, quit Shuttle and delete `drift.json`. `note` is synchronous and takes a lock: it
counts in memory and writes `drift.json` (in Shuttle's Application Support folder) only when a name is new, then once
more when the app quits, so a new event that arrives per token costs one write. A corrupt file is replaced and a
failed write is ignored; the record must never fail a session. Claude's version comes from `claude_code_version` on
`system/init`, Codex's from the `userAgent` in the `initialize` answer.

A request Shuttle answered no without asking anyone is recorded as *refused*, also when Shuttle knows the request but
couldn't show this one; Codex's elicitations then carry their mode. Names only, like everything here.

At start each engine tells the recorder the names it knows (`learn`), so what an older Shuttle recorded as unrecognized
is gone from the list as soon as a newer one knows it.

Settings reads the record when its window becomes active and shows, in the agent's block, "2 unrecognized message
types" or "1 kind of request refused" with a "Copy List" button, only when there is something to show.

**Adding a name.** `everyFixtureLineIsClassified` (one per engine) fails when a fixture holds a name in neither list.
That is the point: decide whether Shuttle should use the new message or skip it, then add it to `handled` or
`ignored`. `CodexSchemaTests` checks the Codex lists against the server's own schema.

A `control_request:<something>` or `request:<something>` in the record is the cue to give that request a card.

**Skipped on purpose, first seen on 2.1.357 and 2.1.358.** None is in Claude's documentation except `ping`.

- `system:ui_log`, `ui_status`, `ui_toast` and `ui_panes`: a plugin's code called `$.ui.log`, `$.ui.status`,
  `$.ui.toast` or opened a pane. The first three carry the plugin's name and its text, `ui_panes` the list of open
  panes. Mods are blocked (see [Mods are blocked](#mods-are-blocked)), so only one built into Claude could still send
  these, or a Mac with managed settings of its own.
- `system:ui_invalidate`: what plugins drew may be out of date, also after a plugin was loaded or reloaded.
- `system:vcs_state_changed`: sent as a git command of Claude's commits, merges or pushes (`kind`, `cwd`, and
  sometimes `branch`). A branch switch, a reset, and git commands run outside Claude sent none. Shuttle finds these
  itself, see [Git in the work line](#git-in-the-work-line).
- `system:session_metadata`: the artifacts of the session (`url`, `title`), sent as one is published. The publish tool's
  result says the same and is saved, which this line isn't. An artifact a subagent published is in Outputs only when
  the reply links it.
- `system:dev_intent`: the session builds an app for a phone, watch, TV or headset (`kind`, such as `ios_app` or
  `android_app`). `trigger` says how Claude Code knows: from what Claude ran or wrote, or `project_scan` of the
  repository, which can come at startup, before `system/init` and without a message. It is for apps with tools of their
  own for that: Claude's desktop app then loads its Simulator tools. Shuttle has none, and the line says nothing about the
  reply. Should Shuttle ever show a simulator, this is the cue for it.
- `stream:ping`: a sign of life while a reply is slow. Shuttle has no timeout on a silent reply for it to hold off.

## A list with no readable task is skipped

A `background_tasks_changed` list that cannot be read (its `tasks` is not an array, or none of its elements decode)
produces no event. An empty list would end every running task. A real empty array stays empty and does end them.
Elements need only `task_id` for the same reason: a task dropped from the list would end its row.

## Subagent lines are skipped

A subagent's own `assistant`, `user` and `stream_event` lines come through the main stream, marked by a non-null
`parent_tool_use_id`. Shuttle skips them: they are not Claude's reply, and one arriving after `result` would open a
turn the CLI never started. A subagent's `message_start` would also take over the open streamed message, so its
`stream_event`s are dropped at decoding, before the mapper sees them. A later plan may show them nested. Only three
things are read: their tool calls and results, to know [whose call of the checklist](#the-checklist-tool) it is and for
commits and pushes (see [Git in the work line](#git-in-the-work-line)), and [the model](#a-subagents-model).

## A subagent's model

`TaskItem.model` is the id of the model that really ran, saved with the row; the interface names it through the catalog
(`EngineCatalog.modelName(for:)`, `namesModels(from:)`), else shows the id.

- **Claude** has no model in `task_started`, and the transcript's `.meta.json` holds what was asked for ("opus",
  "inherit" or nothing), so neither is used. Each of the subagent's `assistant` lines has `message.model`, matched to the
  task by `parent_tool_use_id`; `<synthetic>` is the CLI's stand-in and doesn't count. A background launch names it
  sooner, in the Agent result's `resolvedModel`, which counts only until a line says otherwise. It goes out as
  `.taskProgress` once, and again only when it changes. A subagent's own subagent has no row, so its model is dropped.
- **Codex** has `model` on the `subAgentActivity` item that starts the subagent.
- **Rows saved before December 31, 2026** have none. A Claude transcript ends in `.modelChanged`, which the detail's
  header then shows.

## Foreground agent start time

A foreground agent's `task_started` has no `start_time`, and the agent never appears in `background_tasks_changed`,
so the line's `written_at` (when the CLI wrote it) is its only start. It is used when `start_time` is missing or
unreadable; a readable `start_time` wins. With it, elapsed time and duration can show.

## Task events

The CLI reports more work than the Activity panel lists (spike Q13 §4–5, ruling R1): the panel gets background
commands and every top-level subagent, foreground or background. The mapper hides a task, remembers its id and drops
every later event for it (updates, notifications, progress, list entries) when:

- its `task_started` has `owned_by_subagent: true` or a `parent_task_id`, or is a `local_bash` with
  `is_backgrounded: false` (a foreground command, which is already a thread tool row), until the CLI moves it to the
  background (see [Send now](#send-now)): the list that names it, or `task_updated` with `is_backgrounded: true`, then
  brings its `.taskStarted`;
- a `background_tasks_changed` entry has a `parent_task_id` (a subagent's background command is listed before its
  `task_started`, and the entry has no `owned_by_subagent`);
- a `task_notification` has `owned_by_subagent: true`.

Every other task maps with `isBackground` from `is_backgrounded`, a missing flag counting as background.

`.taskProgress` goes out only after the task's `.taskStarted`; progress that comes first is held and sent right after
it. Activity is `task_progress.description`. A command gets at most one output; a subagent's may be replaced once by
its notification. The outputs, in order:

- a background command: its Bash tool result's `tool_use_result.backgroundOutputPath` as `.log`, matched to the task
  by `tool_use_id`, whichever of the result and `task_started` comes first;
- a subagent: `.transcript(<projects root>/<folder name>/<session id>/subagents/agent-<task id>.jsonl)` at
  `task_started`. The folder name is `ClaudeProjectDirectory.candidateName`, with no disk probe; the session id is the
  latest `init`'s, else the line's own. A mapper made without a projects folder names no transcript;
- a `task_notification`'s non-empty `output_file`: for a `local_bash` with no output yet, `.log`; for a
  `local_agent`, `.transcript` of the file that link names (the path itself when it is no link), sent whenever it
  differs from the known output. The computed folder name can be wrong when the CLI's project folder has a suffixed
  name, and the link in the temporary folder may not outlive a restart, while its target does. It goes out before
  `.taskFinished`, whose `outputFile` stays the raw path.

## Checklist store

The CLI keeps each session's checklist in `<tasks root>/<session id>/<n>.json` (default `~/.claude/tasks`; spike Q13
§9). `ClaudeChecklistStore.read` takes every `*.json` file, ordered by numeric id (other names after, by name), and
maps `subject`, `activeForm`, `owner`, `blockedBy` and `status` (pending or missing → pending, in_progress → active,
completed → done, anything else kept as `.other`). A file that is not a JSON object is skipped. `updatedAt` is the
newest modification time of the `*.json` files and `.highwatermark` (deleting a task removes its file and bumps the
high-water mark); `.lock` keeps its creation time, so it never counts. A missing folder reads nil, a folder with no
task file an empty list, and a session id that is not a UUID nil, so it can't name another path.

Only the history reads it, for sessions from before [the checklist tool](#the-checklist-tool) and those that also ran
in the terminal. A live session never does: the old list would replace the new one.

## Plan usage from the CLI

`ClaudeUsage` maps two sources to `PlanUsage` (spike Q13 §11–12):

- **`get_usage`**, sent after a successful `initialize` reply and after every `result`, only by sessions that send
  `initialize`. Its ids are `shuttle-usage-<n>`, outside the `shuttle-<n>` counter. It is written straight to stdin
  with no waiter or timer, so it never joins the controller's send order or counts as busy, and a send right after a
  `result` goes out without waiting for its reply. An error reply, an unreadable one or none at all changes nothing.
  `rate_limits.limits` map by `kind`: `session` → key `session`, "5-hour limit"; `weekly_all` → `weekly_all`,
  "Weekly · all models"; `weekly_scoped` → `weekly_scoped:<scope_key, else the model name lowercased>`,
  "Weekly · <scope.model.display_name>". The fraction is `percent_precise`, else `percent`, over 100; `resets_at` is
  ISO-8601; `severity` `warning` and `critical` as named, anything else normal. Other kinds and limits without a
  percent are skipped, and a reply with no readable limit gives no reading (an empty complete reading would wipe the
  kept windows). These readings are complete.
  It goes out with `skip_behaviors`, else the CLI reads every transcript of the last seven days for a section Shuttle
  never shows: 1.5 s of processor time after each reply with 1,100 transcripts, against 0.02 s (2.1.358). With
  `detached` a message sent right after it doesn't wait for it, and answers can come in any order: one to an earlier
  request than the last one read is left out.
- **`rate_limit_event`**, once per process: `unifiedWindows.five_hour` → `session` and `seven_day` → `weekly_all`,
  with the same titles; other windows are skipped. `utilization` is already a fraction, `resetsAt` is in epoch
  seconds, severity comes from the window's `status` (`allowed_warning` warning, `rejected` critical, else normal),
  and `readAt` is the line's `written_at`. These readings are partial.

The plan name is `get_usage.subscription_type`, else `initialize.account.subscriptionType`, display-cased with a
leading "Claude " removed ("max" and "Claude Max" both read "Max"). The `initialize` reply's name goes out at once as a
partial reading with no windows, and later readings without a name of their own carry it.

Both replies are decoded only in part, chosen by their request id, before anything sees them: of `initialize`,
`models`, `commands`, the fast mode keys and `account.subscriptionType`; of `get_usage`, `subscription_type` and each
limit's `kind`, `percent`, `percent_precise`, `severity`, `resets_at`, `scope_key` and `scope.model.display_name`.
`behaviors`, the session totals, the other account fields and every billing or dollar field are never decoded.
`descriptor.usagePageURL` is `https://claude.ai/settings/usage`.

## Context from the CLI

`ClaudeContext` maps the `get_context_usage` reply (spike Q15 §1–2) to `ContextUsage`: `totalTokens` of `maxTokens`,
`autoCompactThreshold` only while `isAutoCompactEnabled`, the categories by their `kind` (an unknown one is skipped),
and four lists: MCP tools, memory files, custom agents and skills. Tools with `isLoaded: false` are left out, since
they take no room until used. Without a total or a window there is no reading.

It is asked for after the `initialize` reply, every `result`, every successful `set_model`, every `compact_boundary`
(the CLI also compacts on its own in the middle of a turn), and after one of the main agent's tool results when the last
request is at least 10 s old, so a long turn's number moves. A `.catalog` or `.defaults` launch never asks. As with
`get_usage`, its ids (`shuttle-context-<n>`) are its own, it is written straight to stdin, and nobody waits for it: an
answer normally takes under a second, but one took 20 s.

`ClaudeContextRequests` keeps one request in flight; a trigger meanwhile asks once more after its answer. The answer
itself is dropped only when the model changed or the context was compacted after it was asked for, because it then
describes another window or a context that is gone. One overtaken by a tool result or a turn's end was right a moment
ago and is shown, or slow answers in a long turn would keep the number from ever moving. An error reply, or none within
30 s, ends the request without a reading. Only the request in flight can give one, so an answer that comes after its 30
s never replaces a newer number.

A pending answer does not delay `close()` past its steps: the CLI may stay up for it after stdin closes, and
`closeGrace` ends that wait.

The reply names files, servers, agents and skills of the user's setup. `WireControlResponse` decodes a
`shuttle-context-` reply with `NarrowContextReply`, which keeps only the keys above; the paths of agents and skills, the
terminal grid and the message breakdown are never decoded, and nothing of the reply is logged.

## Context of a saved session

The meter also shows a session that isn't running. `SessionController.loadSavedContext()` asks the engine's
`savedContextUsage` and applies the answer like a live reading, unless a session opened or a reading came meanwhile. It
is not part of `loadHistory`: the session's view calls it 300 ms after the session appears, so the thread never waits
for it, and going through the list or a session loaded in the background starts no process.

**Claude.** The saved file has the tokens of the last request but not the window, and after a compaction its number is
out of date. So the CLI is asked: `Purpose.context` launches it with the flags of `Purpose.mode` (no hook, no server,
nothing saved) and sends `initialize` and `get_context_usage`, no message. On 2.1.358 that takes 0.4 to 0.9 s, about
0.2 s of processor time and 195 MB until it exits, and leaves the session's file alone. Its total was the file's own,
to within 200 tokens, in seven sessions; the two that ended in a compaction got the CLI's estimate.

- It resumes with `--fork-session`. Under the session's own id the CLI lists the process in `~/.claude/sessions`, and
  [the check for sessions that run elsewhere](#a-session-that-runs-elsewhere) would take it for another app's.
- The model goes along: the picked one, else the history's, as in a real open. Left out, the CLI takes the settings' model
  for a session whose own is an older one, and with it another window (1M instead of 200K for Haiku 4.5). Picking a
  model while the session is idle reads again.
- `ClaudeSavedContext` keeps each answer until the session's file, the model or the CLI changes. A failed reading isn't
  kept.
- It runs one process at a time, the next one only when the last is gone, and none for a session that was left before
  its turn came. Stopping a process that nobody waits for any more isn't worth it: after SIGTERM the CLI took 0.4 to
  2.6 s to exit, no less than when it answers.
- Without servers the breakdown would lack their tools, so only the totals are passed on. `breakdownNeedsSession` makes
  the popover say when the rest comes.

**Codex.** The last `token_count` line of the rollout with an `info` has the numbers of the live
`thread/tokenUsage/updated`: `last_token_usage.total_tokens` of `model_context_window`. `CodexRollout` searches
backwards from the end; the path comes from `thread/read`. A line with only rate limits has no `info` and is passed
over. A thread that never got a reply has no reading. Models have different windows (258K for GPT-6.3-Astra, 475K for
GPT-6.2-Sol) and Codex names one only during a turn, so the reading counts only for the model of the `turn_context` line
before it. With another model picked the meter is empty until the first turn on it.

## CLI version warning

`ClaudeEngine.advisory()` takes the version from `installation()`, which runs `claude --version` (about 10 ms), and
`ClaudeVersion` compares it part by part, as numbers, with 2.1.345, the oldest version whose auto mode keeps working
after February 16, 2027. An older one gives the sentence the app shows, ending with the install's own upgrade command
("Run “brew upgrade --cask claude-code@latest”.") or, for a copy Homebrew didn't install, "Update Claude Code.". A missing CLI,
a newer version or unreadable output gives nil. The run is killed after 5 s and then counts as unreadable. It asks the
CLI rather than a session because the warning also matters when no session is open.

## CLI in use

Each agent's heading in Settings carries one quiet line from `EngineInstallation.summary`: the product and version,
who installed it, and how the version compares with the one the live tests last passed on, for example
"Claude Code 2.1.352 · Homebrew · Tested". The executable's path is the line's tooltip. The states are "Tested",
"Newer than the last tested version (X)", "Older than the last tested version (X)", "Not tested yet" and "Version not
readable". A newer version is normal and most updates work, so the line stays in Settings and nothing is blocked; the
sidebar keeps its warning for what is really broken.

The engine fills the type in: it runs `--version` through `CLIVersion.output` (killed after 5 s) and names its product
and the text before the version (`codex-cli ` for Codex). `CLIVersion` reads `X.Y.Z` only at the start, so output
that begins with anything else counts as unreadable. The tested version is a constant in the engine module
(`ClaudeTestedVersion`, `CodexTestedVersion`) that `scripts/check-clis.sh --record-tested` rewrites. "Homebrew" and
the upgrade command come from `HomebrewInstall`; a copy from anywhere else shows its path and gets no command.
`Workspace.installations` is gathered with the advisories by `refreshInstallations`: at launch, whenever the app comes
to the front (`appBecameActive`) and each time the Settings window becomes active, so a `brew upgrade` done while
Shuttle is open shows without a restart. It runs only `--version`, and only once per file: `CLIVersion.output` keeps the
answer by the executable's inode, size and modification date, links followed, and an upgrade is another file.

**A new version.** `refreshInstallations` compares each version with the last one read, whoever called it. For an engine
whose version differs it moves the open sessions over (see [Idle shutdown](#idle-shutdown)), calls the engine's
`cliChanged()`, then reads its catalog, in that order. The first reading is no change; a CLI that was missing and
appears is one. A CLI that is missing or doesn't say its version changes nothing and the last version stays known, so
neither the moment Homebrew swaps the files nor one slow `--version` counts as two changes. Readings are numbered: one
that began before the one shown is dropped, and so is one whose caller was cancelled (Settings going to the back), since
a cancelled `--version` answers nothing.

## Update notice

"Claude Code 2.1.355 is available", with a Copy button for the upgrade command, stands at the top of the sidebar's
foot (`UpdateRow`) and in the agent's pane in Settings. Shuttle never upgrades anything itself.

**What is asked.** `HomebrewReleases` gets one public page per CLI that Homebrew installed,
`https://formulae.brew.sh/api/cask/<name>.json` or `/api/formula/<name>.json`, and reads a cask's `version` or a
formula's `versions.stable`. A copy from anywhere else is never asked about. The request carries nothing about Chris
or the Mac beyond the package's name: `User-Agent` is "Shuttle" and `Accept-Language` is "en", because the system's own
values name the macOS version and the user's languages. It has no cookies and no body, and the session keeps no cache,
so no `ETag` goes back either. As with any request, the site sees the network address. One request may take 10 s in all.

**How often.** `appBecameActive` checks when the last check is `updateCheckInterval` (six hours) old or more, counted
from the question. The time and the versions are saved in `workspace.json` (`updatesCheckedAt`, and `latestVersions` by
package name), so a relaunch neither asks again nor loses the notice. A time in the future, after the clock was set
back, counts as old. One answer from the site is enough to start the six hours, also one Shuttle can't read, such as a
404. A 429 or 5xx is an outage and counts as no answer. When no package gets an answer, they don't start and the next
activation asks again. A failed check says nothing and keeps the
versions last read. The app passes `HomebrewReleases()`; a `Workspace` made without one never asks.

**When.** The check starts once the installations are read, because they name the packages. It is a task of its own
beside the catalog rereading, so a slow site holds up neither models nor messages, and an activation during a check
doesn't start another.

**What shows.** `Workspace.updates` is computed from `installations` and `latestVersions` and never stored, so the
notice goes when the upgraded version is read, without asking the site. The same or an older version, or a CLI whose
version can't be read, offers nothing.

## Shuttle's own updates

"Shuttle update available", with links to What's new and the download, stands above the CLIs' notices in the sidebar's
foot (`ReleaseRow`). Shuttle never installs anything. How a release is made and numbered is in `docs/releasing.md`.

**What is asked.** `ShuttleReleases` gets `https://api.github.com/repos/cpoteet/Shuttle/releases/latest`, which leaves out
drafts and pre-releases, and reads `tag_name`. The request is made as [the CLIs' one](#update-notice) is, with nothing
about the Mac or the version in use. GitHub answers 403 or 429 when one address asks too often. Both count as an answer
that says nothing, so the next question waits six hours, and so does a 404, as before the first release. Only an outage
or no connection lets the next activation ask again.

**Who asks.** Only the released app (`AppIdentity.isReleased`): Shuttle Dev has no release number to compare. A copy from
`scripts/install.sh` has the number of the last release, so it says when a newer one is out.

**How often.** As the CLIs' check, every six hours at an activation, but with a time of its own (`releaseCheckedAt`), since
one site can be down while the other isn't, and this one doesn't need a CLI.

**Hiding.** The × hides the notice for a week, whatever comes out meanwhile (`releaseHiddenUntil`). Hiding one version
instead would bring it back with each release, and releases are meant to be frequent. The next activation after the week
shows it again. A time further ahead than a week, after the clock was set back, counts as over.

**What's new** gets the version in use as `#from=2026.12.1`. A browser doesn't send that part of an address, so the site
never learns it. The page draws a line above the first entry that version already has.

## Agent states and setup

The spec is `docs/superpowers/specs/2027-01-01-first-run-setup-design.md`. Each engine answers `state()`: not installed,
signed out, ready or unknown. The first two hide the agent everywhere (`Workspace.isShown`), and with no agent left the
start page is a checklist. Everything Shuttle can't tell is "unknown" and counts as working: a hidden agent that works
would be worse than a message that fails.

**What the CLIs answer** (tried on Claude Code 2.1.358 and Codex 0.180.0):

- `claude auth status` prints JSON and exits with 1 when signed out, so `loggedIn` counts and not the exit code. With
  `ANTHROPIC_AUTH_TOKEN` in the environment or under `env` in the settings it says `true`, tried with a made-up token (the
  design recorded `false`). With `ANTHROPIC_BASE_URL` alone it says `false`, though such a gateway can work. So after a
  `false`, either variable in the environment, or under `env` in the user's or the managed settings, makes the state
  unknown. So does a settings file that can't be read, since the gateway may be in there. A key that only a project's settings have isn't seen; "I use a key or
  gateway Shuttle can't see" is for that.
- `codex login status` exits with 0 when signed in. Its "no" also covers people with a model provider of their own, so
  `account/read` decides: `requiresOpenaiAuth: false` is ready. That has to be asked in a new process, since an app-server
  that runs keeps its first answer, also after a sign-in made elsewhere.

`state()` uses the app's own environment and never waits for the login shell, so a slow `.zshrc` doesn't hold it up. A
sign-in does use the sessions' environment.

**Short commands** go through `CLIProbe`, `--version` too. The answer is complete 200 ms after the exit at the latest,
because something the command left running can hold its output open. At the limit its whole process group is killed.

**The launch.** `beginLaunch()` runs before the first window body, so that its answer to "does anything work?" is there when
the start page opens. If an agent was ready or unknown last time it shows at once and the checks run behind it. If none
was, the launch waits for the new answers, one second at most, and then goes on as unknown. Until then `setupStage` is
`checking`, the start page stays empty and no process starts: the open of a missing agent would fail and leave a dead
start page. So a checklist never comes from a saved state. If the agents that worked turn out not to while another hasn't
answered yet, the launch waits for that one in the same way, since its saved state is just as old.

**When it is asked again:** an agent that isn't ready whenever Shuttle comes to the front, and every 3 seconds while the
checklist is on screen in front; a ready one with its hourly catalog reading. Checks are numbered, so an older answer never
replaces a newer one.

**A missing copy.** Homebrew removes the old files for a moment while it upgrades. An agent that is shown therefore counts
as not installed only when a second look, a minute later, finds nothing either. The version reading at each return to
Shuttle is what notices.

**When an agent changes.** `settleBlankSessions` keeps sessions without a message usable. Those of a hidden agent move to
one that works, with their folder and extra folders, and `onMoved` lets the app move the draft along. A copy stays, as its
conversation may still be loading; one that turns out empty moves once it has loaded. Once their own agent
works they open; a failed open is tried again, and a session whose process ended is replaced. An agent that starts to work,
also one that couldn't say before, is read again as after a CLI update, and its idle processes start anew, because they don't notice a sign-in. Sessions with
messages stay where they are; without a process they show a row in the message box's place. `SessionModel.hasProcess` is
there for that row, since the controller can't be observed.

**Signing in** runs `claude auth login` or `codex login` (`AgentSignInRun`). Both open the browser themselves and need no
terminal. Input, output and errors are the null device, because what they print holds the sign-in address. The result always
comes from a new check, never from the exit code, and the check runs every 3 seconds whether Shuttle is in front or not,
since the browser is. Once it says ready the command gets 5 seconds to end by itself: Claude's status says yes 1.6 s before
its command ends. Claude's command doesn't notice a refusal in the browser and goes on waiting (Codex's wasn't tried), so Shuttle can't say
that it failed before the limit. Cancel, "I use a key or gateway", quitting and the limit of 10 minutes end the process group. A second sign-in waits until the
canceled one is gone, since Codex always listens on the same port.

**The checklist** (`SetupSteps`, `SetupChecklist`) is a layer of the main window (`SetupLayer`), not part of the session's
detail: choosing a folder replaces the session, and with it everything inside its detail. `SetupPlace` decides what a
session shows, and reads the draft and the thread's items only where they matter, as both change all the time. Once up it
stays until the folder step is done, also when an agent becomes ready meanwhile. An agent that stops working after the
start page shows brings it only while the message box is empty. With a draft in it, Send brings it instead of a message
that fails (`waitsForSetup`), but never in a thread whose process still runs. After a launch that waited for the answers there was no box yet, so it shows whatever the draft. Tab reaches its buttons only with "Keyboard navigation" on in System Settings, as everywhere on a Mac. Return
presses the open step's main button when there is only one, and Escape cancels a sign-in.

### Into the message box

`Arrival` has the times, and everything after `begin` is counted from there. When the last step is done
`finishSetup()` runs at once, so the message box exists and has the focus from then on and nothing typed is lost; it is only
invisible until the ribbon passes (`ArrivalRise`). The finished list stays over it for a moment to fold away, and the
Activity panel waits until it has, or it would slide in underneath. `RibbonOnce.playAgain()` lets the ribbon draw itself once
more. `ArrivalRingView` runs the five colors around the box with `strokeStart` and `strokeEnd`, so nothing is drawn per
frame, and it is removed when the arrival is over. All of it waits until Shuttle's window is active: when signing in is the
last step, the browser is in front. Selecting another session ends the arrival. With Reduce Motion the list
and the box only fade.

### Seeing the setup states

`scripts/setup-state.sh none|signed-out|both` opens Shuttle Dev with a Homebrew prefix, config folders and storage of
its own in `build/setup-state`, so nobody is signed out for a test. It passes the folder in `SHUTTLE_SETUP_FOLDER`,
which only Shuttle Dev reads (`SetupFolder`). A folder that isn't complete ends the app rather than falling back to
the real sign-ins. The script starts the app with a clean environment: `open` hands the shell's variables on, and in a
Claude Code session `ANTHROPIC_BASE_URL` is among them, which makes Claude "unknown". Claude Code names its keychain
entry after the config folder (`Claude Code-credentials-` and the first 8 characters of the path's SHA-256). `clean`
removes the folder and that entry; the user's own entry has no suffix.

## Finding the CLI

Shuttle runs only the CLIs Homebrew installed. `CLILocator.locate` looks for `<prefix>/bin/<name>` in Homebrew's
prefixes (`/opt/homebrew`, then `/usr/local`) and accepts the file only when `HomebrewInstall` recognizes it: with its
links followed, it must sit under that prefix's `Caskroom` or `Cellar`. It returns the `bin` path, not the link's
target, so the hit stays valid across upgrades. Hits are cached and checked again on each call; misses are not cached,
so a CLI installed while the app runs is found on the next call.

It never asks the login shell where a CLI is, and never looks in `~/.local/bin`. The Claude desktop app keeps its own
copy of `claude` there, newer than Homebrew's and first on the shell's `PATH`; Chris decided on 2026-12-21 that the
app must not use it, so that a CLI changes only when he runs `brew upgrade`. A missing Homebrew copy is reported as
missing, with the install command, even when another copy exists. Tests name an executable directly
(`executableOverride`), which skips the lookup.

The spawn `PATH` is a separate matter. A Mac app launched from Finder inherits a minimal `PATH` without Homebrew, nvm
or npm-global, so the tools an agent runs could fail to start. `CLILocator.environment` builds the `PATH` from the
login shell's, then well-known tool folders, then the newest nvm-installed Node with a `node` binary, then the app's
own, without duplicates. That logic is ported from Clarc's `ClaudeService` (`resolvedShellPath`).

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

## Shuttle and Shuttle Dev

Chris uses the Shuttle in Applications while the next one is built, so the two are separate apps:

| | Shuttle | Shuttle Dev |
|---|---|---|
| Built by | `scripts/install.sh` | everything else: `scripts/build.sh`, Xcode |
| Identifier, and so its settings and macOS permissions | `com.siolon.Shuttle` | `com.siolon.Shuttle.dev` |
| Folder in Application Support | `Shuttle` | `Shuttle Dev` |
| Icon | `AppIcon` (light) | `AppIconDev` (dark) |
| `get-task-allow`, which lets a debugger attach | no | yes |

With one identity they would share those files. Each app writes its whole state from memory, so the last to save would
undo the other's changes, and each launch deletes the attachments stored before it, the other's unsent ones included.

`SHUTTLE_EDITION` in `Shuttle.xcconfig` picks the column. It is `DEV` there and only `install.sh` passes `INSTALLED`, so
a build made any other way can't be the installed app. `AppIdentity` follows the same rule: any identifier but
`com.siolon.Shuttle` gets the `Shuttle Dev` folder. The process names differ too, so `pkill -x "Shuttle Dev"` leaves
Chris's app alone. The module is called `Shuttle` in both.

Both apps list the same sessions, because those belong to the CLIs. A session should be open in only one of them.

`install.sh` builds in `build/install-DD`, checks the signature, the identifier and that `get-task-allow` is gone, and
only then moves the app into place. It stops when Shuttle is open. It deletes its own build product, because macOS can
open any app with the right identifier when a notification is clicked. It registers the installed app with `lsregister`:
right after the first install, macOS didn't find the app by its identifier yet. The app is not notarized: macOS asks for
that only when an app was downloaded. The icons come from `scripts/make-icon.swift` (`retro-dark` and `retro`).

`check-clis.sh` reads the drift record of Shuttle, not of Shuttle Dev, since that is the one in daily use.

## Window restoration is off

macOS restores no windows: a saved window from an older build otherwise failed to restore and left the app with no
window at launch, and a scene id plus `.defaultLaunchBehavior(.presented)` did not prevent that, so the app sets
`ApplePersistenceIgnoreState` app-wide. Shuttle restores its own state instead: which projects are expanded in the sidebar
(`sidebarExpandedProjects` in user defaults), and the window frame. The frame has one key, SwiftUI's own autosave
for the `Window` scene, `NSWindow Frame main` (the scene id), which SwiftUI writes on every move and resize and
applies itself when it creates the window, with `ApplePersistenceIgnoreState` on: a probe app with the same scene
setup found the saved frame already in place, before the window was visible, when its content first reached the
window. Shuttle sets no frame of its own at launch, since a frame change at launch is a relayout the thread doesn't
need. An own autosave name (`ShuttleMain`, Plan 3) didn't hold: in the Plan 5 window
run, resizes were saved under `main` and never under `ShuttleMain`, which kept the first frame, and relaunch applied
that stale frame over the resized one. A stale `NSWindow Frame ShuttleMain` key from those builds is no longer read.

## Main window

One `Window` scene, and the [Settings](#settings) window. The app delegate builds the `Workspace` with the engines
(the only place they are named; storage: see [Shuttle and Shuttle Dev](#shuttle-and-shuttle-dev)) and the `AttachmentIntake` (store
`<storage>/Attachments/`) and owns them for the app's life, so closing the window closes no session; the app keeps
running with no window, and a Dock click opens it again through the `openWindow` action the window captured when it
first appeared, also when only Settings is open. The sidebar's New session is reached from the menus
through a focused scene value, so ⌘N works wherever focus is in the window. A new session uses
`Workspace.newSessionEngine` (the agent last used) and starts with what Settings has for that agent (see [Session
defaults](#session-defaults)); for the rest the agent's own config decides, and the chips show what it reports. The
delete confirmation shows the session engine's `deletedHistoryNote`, or "It has no saved history."

The detail shows the controller `Workspace.controller(for:)` returns for the current selection, fetched again when the
selection changes (see [Switching sessions](#switching-sessions)). A fetch that returns after the
selection moved is discarded: that controller was closed when the selection moved. After a delete attempt the
controller is fetched again, since a delete closes the session's controllers and a failed one leaves the selection on
a closed controller. The session list refreshes itself when any session's turn ends (see [Workspace](#workspace)).

### The start page

Something is always selected while the window shows: whenever nothing is, the main window calls `Workspace.openStart`.
While no agent works it shows the [checklist](#agent-states-and-setup) instead.
That covers a launch, since the selection isn't saved, as well as deleting the open session, opening it in the companion
app and removing its project. It takes the project of the session that was selected, if there still is one, else
`startProject`: the project a message was last sent in, else the only one. An unsent message from the last launch
decides first (see [Saved drafts](#saved-drafts)). A file from before `lastUsedProject` goes by
its newest recent folder. If the last project was removed and several are left, none is guessed.

**Without a project** the session opens in No folder and its id goes into `folderless`, which `needsFolder` reads. It
runs like any No folder session, but the message box holds its first message, so the agent does nothing yet: a Send opens
the folder menu and the draft stays. Commands Shuttle handles itself still run. Choosing a folder replaces the session as
it does anywhere (`changeFolder`), choosing No folder only takes the mark off, and another agent, `/clear` or a copy
keeps it. Until then the sidebar lists it under No folder.

**A start nobody used** would leave a "New session" row behind at every launch, because an unsent new session stays
listed until the app quits. So a session `openStart` made is dropped when the selection leaves it, if nothing was sent
and its draft is empty; the window asks, since only it has the drafts. One the user made with ⌘N or a + stays. The look
at an unused start isn't saved in `seenAt`, nor the id its agent assigned in `aliases` until the first message, so
quitting on it leaves nothing in `workspace.json`.

**A clicked notification at launch** waits for its engine's first listing (see [Notifications](#notifications)).
`openStart` leaves that wait alone, unlike any other change of the selection, so the clicked session wins in both orders.

**Notices in the window.** The app delegate hands every notice to `NotificationService` and to `InAppNotices`, which
covers what the first leaves out: Shuttle in front with another session open. It lights the session's row in the status
area for 5 seconds and, when the session needs the user and the notification switches want it, shows `NoticePill` over
the thread for as long. The pill reads the session's status itself, so it goes once nothing is asked any more. With
Shuttle active but its window closed or minimized neither shows; `DockBadge` counts the session all the same, as it
observes the workspace and no view.

**Minimum width.** The window's minimum width is 900. The split view keeps the sidebar at the width it has (256
unless dragged, up to 400) and does not shrink it for the detail, so the detail can be as narrow as 900 − 400 = 500.
When the detail's content is wider than its column, SwiftUI centres it and the window clips both outer edges (the
Plan 5 window run: sidebar 256 + thread 420 + panel 312 = 988 in a 934 window, about 27 pt off each side). So the
detail never asks for more than the thread column's 420: `SessionLayout` docks the right panel beside the thread only
while that leaves the thread 420 (`PanelPlacement`) and otherwise lays it over the thread's trailing side at the same
width. Activity is 312 wide and docks from 732. An open transcript, output or file (see [Detail panel](#detail-panel))
takes half the space beside the sidebar, between 420 and 720 (`PanelWidth.detail`), and docks from 840. 500 ≥ 420, so
nothing clips at any window or sidebar width. The panel has one place in the view tree for both placements, so a resize
across the docking width keeps an open transcript and its scroll position. The overlay covers the thread alone,
never the approval card, the message box or its bar: those must stay reachable, and the panel would hide the model chip.
A tall card therefore leaves a short panel, which scrolls.

**Panel moves.** See [Panel moves](#panel-moves).

**Layout.** The session detail is a `VStack` of the thread, then the first pending approval card, the message box and
its bar, in the 680 pt column with 12/24/18 padding and no divider; the right panel, [Activity](#activity-panel) or an
open [detail](#detail-panel), draws its own hairline. The composer is a sibling below the
thread, never a bottom safe-area inset: a taller box or a card must shrink the scroll view's viewport, which is what
keeps [following](#following-the-thread) at the bottom. The composer column has `layoutPriority(1)` and the thread a 120
pt minimum, so a card gets its natural height (a long plan up to 360 pt) and the thread takes the rest; without it the
`VStack` split a short window and left the plan at its 100 pt floor. The approval slot and the model chip are their own
views, so the detail itself never reads the streaming items. The composer is disabled while the controller can't send
(closed, ended, or open in another project).

**State.** The app delegate owns `ComposerDrafts`, keyed by session id, so a draft survives switching sessions, a closed
window and a quit (see [Saved drafts](#saved-drafts)). The open
menu (`ComposerMenu?`) and the `ApprovalKeyRouter` live in the detail, which is rebuilt per session, so a switch closes
any menu (the panel closes when its anchor goes away). The catalog is the model's (seeded by the workspace, replaced by
what the live session reports, except that a report without models keeps the known ones), else
`Workspace.catalog(for:folder:)`.

**Wiring.** The approval card gets the agent's display name and the thread's tool call with the request's id (searched
from the end), and its decision goes to `respond(to:with:)`. Command routes call the controller (`setModel`, fast
toggled from the model's value, `setPermissionMode`), open the matching menu, run "Add folder" (folder panel, then
`addExtraFolder`), or for `/clear` make `newSession(like:)` and select it. "Change folder…", "Choose folder…", Recent
and "No folder" (with `noFolder.folder`) call `Workspace.changeFolder`, which selects the new session itself; the draft
moves to the new session with it. A folder dropped, pasted or added from a panel becomes an extra folder through
`addExtraFolder`. Without a folder there are none to add to, so its path goes in the message instead
(`ComposerDraft.insert(folder:)`): `FolderIntake` makes that choice for every way in, and holds the draft it started
from, so a panel that outlasts a move of the session still finds it. The catalog the box and the menus get is then
`withoutFolderCommands`; a typed `/add-dir` still routes, through the engine's bundled commands, and shows a notice at
the box rather than reaching the agent. Recent folders are noted by
the workspace on a session's first send (`onFirstSend`), not by the window. The folder chip is its own view,
`FolderChip`, because whether it offers recent folders comes from `hasSavedHistory`, which reads the thread's items:
read in the session detail's body, it would rebuild that body with every streamed word. The model chip shows the model the engine
reported, matched through the catalog; before any report, the request's model; with neither, "Model".

**Agents.** The window reads the engines from `Workspace.engineDescriptors` and never names one. The model chip's
groups use the session's own catalog for its engine and `Workspace.catalog(for:folder:)` for the others. Picking a
model of the session's engine calls `setModel`; picking another engine's calls `Workspace.changeEngine`, which starts
and selects a session with that engine and model, and the draft moves to it. A refused agent or folder change shows
its reason in the notice line under the message box, on the draft of the session selected at that moment. The picker
is locked to the session's engine while `hasSavedHistory` is true, the same test `changeEngine` refuses on, so it
locks with the first message and never offers a switch the workspace would turn down for that reason.

**Sidebar sections.** The sidebar lists `Workspace.sections`, in the user's order (see [Folder order](#folder-order)).
No folder's header has the + button but no tooltip with a path, and its menu can't remove it. It starts collapsed and
expands with its first session, by the rule that shows any selected session, but not for one that still needs a folder.
⌘N and the "New session" row go through `SidebarSessions.newSessionSection`: the selected session's section, unless that
session still needs a folder, else the project last added in this launch, else [the start page](#the-start-page)'s rule.

**Sidebar foot.** `SidebarFooter` sits under the project list, below a divider: one row per CLI with an update (see
[Update notice](#update-notice)), one per engine advisory (a warning triangle and at most two lines, with the whole
sentence as the tooltip), then "Add project…" and "Settings". It takes the updates, the texts and two closures;
the sidebar opens the folder panel itself and passes Settings on through `onSettings`, which the window answers with
`openSettings`.
Every text in it has a line limit, never a vertical `fixedSize`: the split view also measures the sidebar at a width
near zero, where unlimited text wraps to a letter a line. Two update rows then asked for 867 pt, and SwiftUI centred the
taller content in the window, which cut off the sidebar's top and foot and the message box. `SidebarFooterTests` holds
this.

**Accent.** The asset catalog's `AccentColor` is the palette's `systemAccent`, so system controls fit Shuttle's own
views, each where macOS wants it: switches, the default button, focus, the selection. It is not a
`.tint` at the root, which also colors the text of pickers, bordered and borderless buttons. macOS uses an app's
accent color only while the user's own is "Multicolor"; a color picked in System Settings wins. `PaletteTests` holds
the catalog and the palette together.

**Menu commands.** File > "Add Files or Photos…" (⌘U) opens the same panel as the + menu for the shown session,
through a focused scene value, and is disabled with no session. ⌥⌘C stays on the folder chip (see
[Composer menus](#composer-menus)). The text view takes ⌘V itself while it has focus. For focus anywhere else,
`ComposerPasteFallback` is spliced into the window's responder chain right after the window, so Edit > Paste that no
focused view handles reaches the shown session's draft: files and images go through intake, plain text is appended to
the draft. The app delegate owns it, since `nextResponder` doesn't retain it and the window can close and reopen. A focused view that answers `paste:` but refuses it (a read-only text view) still disables the item.

**Activity panel.** `activityPanelShown` in user defaults (default on) decides whether the session detail shows
`ActivityPanel`; it is app-wide, so it stays as it was across sessions and launches. The title bar's primary-action
item "Activity" is `ActivityToolbarChip`, a plain button that toggles that value, drawn as the mockup's chip: sidebar-right
icon, "Activity" and a count badge in the accent of the shown session's `runningTasks` (hidden at 0), a capsule 28 pt high, with
the `ActivityPalette.hover` fill while the panel shows or the pointer is over it and no fill otherwise. Its
toolbar item hides the shared glass background (`sharedBackgroundVisibility(.hidden)`), which
otherwise wraps it in a capsule; a button-style toggle drew the open state as a filled blue capsule. The on state is
exposed as the selected trait. The count is read in its own view, so task progress never rebuilds the window.
Below 732 pt of detail the panel lies over the thread instead of docking (see Minimum width above). Activity's
close button turns it off, a detail's leaves it as it was;
a task chip in the thread closes any detail, turns it on and sets `focusedTaskID`. The window
owns one `PanelDetails` and empties it when the selection changes. With a detail open the item is drawn as off and a
click shows Activity; the open detail is read in the same small view as the count. The panel gets
an `AgentUsage` for the open session's engine only, and none if it reports no plan usage, from `Workspace.planUsage`
with the engine's display name and `usagePageURL`, and `reportsBackgroundTasks` and `canStop` from the session's engine descriptor
(`capabilities.canStopTasks`); a row offers Stop only when its task's own `canStop` is true too. Stop calls
`stopTask(id:)`; opening a row, or a changed file in the thread, calls `PanelDetails.show`; `DetailPanel` gets `currentTask`,
reading the live row by id, and transcripts are loaded through `Workspace.transcriptController(for:of:)`.

**At launch.** The delegate starts watching the engines' history folders, asks every engine for its catalog
(`refreshCatalogs()`, see [Catalog](#catalog)), removes attachment files older than the launch
except those of saved drafts (`removeStoredFiles(olderThan:keeping:)`, see [Attachment intake](#attachment-intake)) and starts the idle check (see [Idle
shutdown](#idle-shutdown)) with a 60 s check and a 1200 s limit, or `ShuttleIdleShutdownSeconds` from user defaults when
that is above zero.

**Coming to the front.** `applicationDidBecomeActive` runs `Workspace.appBecameActive()`: it reads the installed
versions, rereads the models that are due (see [Catalog](#catalog)) and checks for updates when that is due (see
[Update notice](#update-notice)). macOS calls it at launch too, beside the launch reading, which costs one more
`--version` per CLI and no second check for updates.

## Title

The toolbar shows no background and no line. A thread without the scroll edge effect is enough for that, so they are
hidden only while no thread shows (`plainToolbar`). Hiding them makes the title bar transparent, and then AppKit works out
which part of it drags the window from every view in the window, again on every scroll: 25 to 45% more work to scroll a
thread of 200 rows and 12% more while a reply streams (`-[NSWindow _resetDragMargins]` in a sample).

`fadesUnderTitle()` lays the window's color over the top of the thread, solid behind the toolbar and fading out over the
24 pt below it, so no text shows behind the title. It is an overlay and not a mask, which would have the thread drawn
again on every scroll. The system's own scroll edge effect is turned off there. The sidebar and the
right panel reach up beside it with their own backgrounds.

**In full screen** macOS moves the title bar and the toolbar to a window of their own over ours, with backgrounds of its
own: gray glass over the sidebar and, not every time, white over the rest. `FullScreenTitle` hides them, so our window's
columns show through up to the top. It finds them by their place, under the view that holds the close button, since
that button moves along; no private name is used. macOS makes new ones, such as for a sidebar that comes back, so it
looks again each time a window updates, which costs nothing out of full screen.

When the menu bar slides down it pushes that window down over the first rows. `TitleBackdrop` then draws the same
columns behind the title: the sidebar's width is that of its hidden background, and `PanelBackground` reports the right
panel's. In a normal window nothing is touched. SwiftUI's `toolbarBackground` with a color changes nothing there.

## Switching sessions

The session on screen stays until the one picked has loaded, so a switch never blanks the window. Meanwhile
(`SessionDetail.isLeaving`) nothing can reach the old one: clicks pass it by, its composer and approval card are
disabled, so a send or an answer can't go to it, and the files and paste commands have no target. If loading takes more
than 150 ms the old thread is hidden, so a conversation doesn't stand under another one's title; the message box and
the panel stay. At launch there is no old session, and the detail is empty until the first one has loaded.

The new thread fades in with `swap` (`fadesIn`), and only it: the title, the sidebar's row and the message box change at
once. There is no fade at launch, after a slow load or when the same session is loaded again. The old thread is gone at
once, since a [still picture](#panel-moves) of it takes too long. A detail that was open closes with the switch without
sliding (`SessionLayout`'s `moves` is false while a session is leaving).

## Panel moves

`SessionLayout` lays the thread, the composer and the panel out in their final places in one pass and then shifts what is
drawn: the panel by its width, the thread and the composer so that the left edge of the text starts where it was
(`PanelMove`). That is half the panel's width while the column keeps its full 680 pt, and less below that; half the width
there would start the text under the sidebar. Over a narrow thread only the panel moves. The shifts are
`GeometryEffect`s with `ignoredByLayout()`, so no frame of a move lays out a row again, and text wraps once.

**An interruption goes on from where things are.** `Lag` holds a shift as two sums, one for the thread and one for the
panel, in points, so a wider panel that comes while another goes starts at the edge that one had. `start` jumps by each
new distance in the pass that changes the layout, and `end` follows it with the animation; what is drawn is the difference.
A second change therefore adds to the move that is under way. The body adds the distance itself while a move is due
(`settled` isn't yet `content`), so no frame shows the new layout without its shift. `onChange` also runs at the first
layout (`initial: true`): a panel opened before it would otherwise stay out of view. The animations are scoped to the
effects (`animation(_:body:)`), so text that streams in meanwhile isn't animated. A resize is not a change of content and
moves nothing.

**What a frame costs.** A move is SwiftUI's own animation, so the main thread makes each frame, and nothing may be drawn
again on the way. Shifts are rounded to whole pixels. The panel is a `geometryGroup()`: without one its title was drawn
again in every frame of a close, waiting each time for WindowServer to let go of the layer. Then frames took up to
28 ms, and `panel_200` showed holds of 300 ms, since the run loop never slept in between. The message box's text view is
still drawn once a frame: AppKit does that whenever a text view moves in its window.

**What closes is the panel itself**, kept until its move is over with the view it last had (`LastPanel`; `DetailPanel`
keeps its entries the same way), out of reach for clicks, keys and VoiceOver. A still picture in its place was the first
plan. Measured in Shuttle Perf with 200 rows at 1240 by 780 on a Retina screen (M5, 2026-12-24, medians of ten),
`cacheDisplay` took 24 ms for the thread's visible part through its own scroll view, 57 ms through the window's content
view, and 37 ms for Activity; `CALayer.render` took the same. More than 16 ms is a dropped frame, on top of the layout.
The window server's own capture is fast, but needs an obsoleted call or the screen recording permission.

Between Activity and a detail nothing slides: the new content fades in with `swap` over the panel's background. With
Reduce Motion the panel fades in and out in place and the thread is where it belongs at once.

**A fade inside an animated modifier** needs `.animation(nil, value:)`. The modifier's own value is animated already;
without it, SwiftUI animates each frame's opacity once more, and the fade trails behind the move (`FadeIn`, `StepSlide`).

## New session start

While no agent works the [checklist](#agent-states-and-setup) is in its place. `SessionStart` fills the thread of a
session that has no saved history and no message yet: the folder's name, its path and "Change folder", which opens the
folder chip's menu. New session uses the selected session's folder, so a wrong one is easy to miss, and a session
can't move once it has started.

**The message box is in the middle** (`StartPlacement`, a pure type). The composer keeps its place at the bottom of the
layout and is lifted by an `offset`, so its slash list and menus follow. The greeting and what is over it have a fixed
height while a draft grows: the box takes one more line upward and then grows down, or the ribbon would shrink with
every line. The lift changes with a resize at once; only a change between lifted and not glides, with `send`. A panel
over the thread puts the box at the bottom, since it would cover it, and the greeting takes the space left free.

**The ribbon** is the S of `scripts/make-icon.swift` with its ends at the edges, up to 216 pt high, from 640 by 560 pt;
the small S from 360 by 440. Five shape layers lie on each other, so no gap shows between them. It draws itself with
`strokeEnd` and runs out with `strokeStart` when a message is sent; the start stays that long (`leavingTime`) with the
placement it last had. With Reduce Motion it fades.

The first layout comes before the view is in the window: when SwiftUI adds it to a container that isn't in there yet,
AppKit works out the order of the Tab key and lays it out for that. So the drawing starts from whichever comes last, the
layout or the window (`beginIfReady`). Started by the layout alone, it waited for the next change of size.

**What went wrong** is under the path, in the greeting (`SessionStart.problem`): an agent that can't launch says so before
anything is sent, since a new session opens at once. The thread leaves out its own error and "Session ended." while the
start lies over it (`ThreadView`'s `isStart`), or the ribbon would cover them.

`RibbonOnce` is the window's: the ribbon plays once after Shuttle opens. That counts only when it drew to its end in a
window the user could see (`occlusionState`), so one cut short, behind another window or in a session that is leaving
plays again in the next new session. Its own session keeps it. The small S that later ones show is a button ("Play the ribbon") that puts the ribbon
in its place for that session; in a window without room for it, the S is only a picture. The ribbon takes no clicks and
VoiceOver skips it.

## The message flies

A sent text lifts out of the message box and becomes its bubble (`SendFlight`, one for each session's detail).

- `submit` calls `leave` with the text's frame before the draft is emptied. From then on a copy stands where the text
  was, so it is never in neither place, and the box keeps its placeholder back until the flight is over.
- The message's row hides its bubble as soon as the thread hears of it (`arrive`) and says where it is (`land`), again
  with every step of the scroll. The copy goes from the box to wherever that is by then. The thread's scroll to the end
  is an `EndRide` with the same time and curve, so both end together.
- A bubble never stays hidden: without a place in 150 ms, after the flight, with the next send or with another session
  it shows. Only the row of the message sent last gets the flight, so no other row is drawn again.
- What doesn't fly comes up 7 pt in its place: attachments, a text over 140 pt high in the box, Reduce Motion (which only
  fades). Commands Shuttle handles itself send nothing.
- A reader more than a window's height from the end jumps there, as before, and so does any thread of more than 60 rows
  (`ThreadStackChoice.longestToRide`), since every step of a scroll costs with each row laid out.

## Right panel background

The right panel has the sidebar's color and, like it, runs behind the title bar: `PanelBackground` and its edge line
ignore the top safe area. Both take `ActivityPalette.panel`, or `panelInactive` in an inactive window; see [Sidebar
background and selection](#sidebar-background-and-selection).

## Session status

`Workspace.status(of:)` says where a session stands: waiting for an approval or an answer, stopped with an error,
working, finished unseen, or idle, the first that applies in that order. Waiting and working are read from the hosted
model, so they can't outlive the process. A finished reply or an error is a `SessionMark`, saved by session id in
`workspace.json`, because it matters until the user has seen it, also after a relaunch. A session that finished and
still runs a background task is working; its mark shows once the task ends.

A mark is set by the `replyFinished` notice unless the session is `viewed`: selected, with `isInFront` true, which the
app keeps to "the app is active and its main window is on screen". It goes when the session is opened, when Shuttle
comes back in front with it selected, when a new turn starts, with Mark as Read or Clear, and with its session. A mark
set with Mark as Unread (`isManual`) stays when Shuttle comes back in front, since the user set it with the session
open. After `terminateAllNow()` nothing is marked: the agents end because Shuttle quits. The marks of a session deleted
outside Shuttle stay in the file and show nowhere, as a mark without a listed session gives no row.

An error's mark keeps the message. The controller that had it is often gone when the user looks (replaced by one from
history, or by a relaunch), and the saved history doesn't say why a reply was cut off. So seeing the mark hands the
message to the thread that opens (`errorsToShow`), and a new turn forgets it. A message that never reached the agent
counts as an error too, as nothing else would say so. A finished mark takes the time of its last task's end, so the
session lists as finished from then on.

`statusGroups` starts from the hosted sessions and the marks rather than from every listed session, and has one row per
session even when two projects list it.

## Notifications

`NotificationService` (owned by the app delegate, the notification center's delegate from launch) receives
`Workspace.onNotice` and posts one notification per notice, only while the app is not active and only what the two
switches in Settings allow (`NoticeGate`, see [Session notices](#session-notices)). Both are checked when the
notice arrives; the switches are read from user defaults each time, and an unset one is on. The title is the session's
title; the body is "<agent> finished." or "<agent> stopped with an error." for a reply, "Finished: <task>" or "Failed:
<task>" for a background task ("background task" when it has no title), and "<agent> needs your approval." or "<agent>
has a question." for a wait, which can carry an answer (see
[Answers from a notification](#answers-from-a-notification)). Each has its own identifier, so a task notice and a reply notice that fire together both
show.

`NoticeQueue` delivers them one after another, since each needs two answers from the notification center and side by
side a "finished" could overtake the "needs your approval" before it. Authorization (alert, sound, badge) is asked for
the first time there is something to post, not at launch. macOS draws `dockTile.badgeLabel` only for an app that asked
for badges. A Shuttle allowed before it did asks again at launch: macOS shows no prompt and adds the switch "Badge
application icon" to its page in System Settings, off, so there the user turns it on. While that request is unanswered,
later notices are dropped rather than queued, those already waiting behind it too, so an ignored prompt can't release a
burst of old notices once answered. Denied: nothing is posted, and Settings says so; the authorization is read again
before each delivery and whenever the Settings window becomes active, which covers coming back from System Settings.
`userInfo` holds the JSON-encoded `SessionRef`; clicking a notification activates the app, opens the window and calls
`Workspace.selectNotified`, which selects the session only while its project exists and the session is still hosted or
listed, so one deleted since is not reopened as an empty thread. On a cold launch its agent may not have listed the
project yet: the ref then waits, and that agent's first listing of the project selects it if it is there. Another
session selected meanwhile drops the waiting ref; [the start page](#the-start-page) and a cleared selection do not.

## Answers from a notification

A wait's notification goes as soon as its request is answered, withdrawn or changed, or its process ends. When the
request is a command short enough to judge there, it also has Allow and Deny, which macOS shows under Options.

**Which request.** Codex numbers its requests from 0 in each process, so an id alone could match a later request.
`NoticeAnswers` keeps, per notification, the session, the whole request as shown and the controller's `openCount`, in
memory only. An answer goes on only while that process still waits with an equal request, and through
`SessionController.respond`, so the rules for sessions without a folder hold. One observation covers all entries, and
none runs without them. Quitting removes the notifications of waits; the next launch removes any a crash left. A button
on one that is left finds no entry and does nothing.

**What fits.** `ApprovalNotice.body(for:)` gives the command, the reason and who asked, or nil when one of them wouldn't
show in full. Seen on macOS 27.3 (2026-12-28): with a subtitle there are three lines of body, about 270 pt wide in the
13 pt system font, and widths measured here match within 1.3 pt. Under the pointer the Options
button covers the last line from about 195 pt on, whichever line that is, and fades the one above from about 180 pt on.
So empty lines, which macOS keeps, go under the text until the command is clear of both, and the reason too where there
is room. A command of several lines gets no buttons, since its second line would read as the reason. Neither does text
for a command that already runs (`isInput`), characters nobody can see (tabs, zero-width and direction marks, other
spaces, whatever Unicode calls default-ignorable) or a line padded with spaces. With previews off in System Settings the
text is hidden, so there are none.

Apple's documentation says that `%` in a body must be doubled. macOS 27.3 shows `%`, `%%` and `\n` as sent, so nothing
is escaped.

Allow is the card's plain Allow, and Deny its bare Deny, which also stops the reply. Both ask for an unlocked Mac
(`authenticationRequired`), and neither brings Shuttle forward.

## Live CLI tests

`LiveClaudeTests` runs the real `claude` CLI on model haiku, one test at a time. The tests are skipped unless
`SHUTTLE_LIVE_CLAUDE=1` (or `SHUTTLE_LIVE_TESTS=1`). Run them with the host session's `CLAUDE*`, `ANTHROPIC*` and
`MCP_*` variables unset, to mirror a Finder launch; the control and approval tests refuse to start otherwise.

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

The thread and history tests work the same way in `.superpowers/spikes/runs/p3-live-<name>`, in `auto` mode
with the tools they need allowed, and fail on any prompt. `streamsTextInPieces` needs at least five text updates for
one row before the turn finishes.
The history tests read the CLI's real history file for the scratch session they just made, through `sessions(in:)`
and `history(of:in:)` on the scratch folder, after `close()`, when the file is complete; they never change or delete
anything under `~/.claude`, so earlier runs' sessions stay listed. `historyMatchesTheLiveThread` builds the live model
as `SessionController` does (each input recorded where it was sent) and compares it with the loaded history turn by
turn: user text, assistant texts, tool ids and kinds, and file changes; thinking is left out. `resumeContinuesHistory`
makes its own first session rather than depending on another test, closes it, and resumes it in the same folder (a
resumed session keeps its folder): the reply arrives, every `sessionStarted` carries the first id, and the history
then holds both user messages.

The message box tests work in `.superpowers/spikes/runs/p4-live-<name>`. `extraFolderInPlace` first checks that a
read in the second folder prompts, so its no-prompt check after `setExtraFolders` shows the grant at work.
`controlsBeforeStart` runs through `SessionController`, so it tracks the processes under the test process itself.

The context and folder tests work in `.superpowers/spikes/runs/p7-t3-live-<name>`. `liveRemoveFolder` runs through
`SessionController`, so the removal really closes the process and the next message resumes the session. It then reads a
second file, because the CLI may answer from what it already read of the first.

`twoSkillsInOneMessage` works in `.superpowers/spikes/runs/p9-live-two-skills` with the Skill tool allowed: Claude gets
the sentence as typed and calls the tool itself for a skill named after the start.

The title tests work in `p9-t13-live-title` and `p6-t7-title`. Each asks for the title once the reply has begun, and
the message is an instruction, so a title that is a line of the reply means it was carried out instead of named. The
Codex one takes the id of the title's own thread from the wire and looks for it in the home folder's list, where that
thread runs; the session's folder would never show it. If it is listed it is archived and the test fails.

The sub-session tests work in `p12-live-<name>`. Their sessions carry names with a random end, because `SendMessage`
reaches every session of the user's on this Mac. The start test answers the call itself, after 35 s, so it starts no
second session.

The no-folder tests of both agents open their sessions through the engine with `hasNoFolder`, in
`shuttle-nofolder-<agent>-<test>` in the temporary folder, which stands in for Shuttle's own. The name is fixed, so
`~/.claude/projects` gets one folder per test and not one per run. A run starts by emptying it, Claude's memory for the
folder is off, and earlier sessions there don't count: a title is looked for by the session's id. A shard runs other tests
than the next, so two never share a folder; the same test run twice at once would. The folders the user names are `first`
and `second` in a new `shuttle-nofolder-<random>` in `/Users/Shared`, because Claude may refuse one in the temporary folder
(see [No folder](#no-folder)). No folder has a `CLAUDE.md`, `AGENTS.md` or git repository above it. All are removed at the
end; a run that is killed leaves them, and a later run removes folders in `/Users/Shared` with exactly such a name that
are older than a day.

- `noFolderResearchNeverAsks` fails on any request and wants a result from a search and from opening a page of
  example.com, so an answer from memory fails.
  Shuttle leaves a subagent's calls out of the events, so for Claude they are read from its transcript. Codex is asked
  in two messages, and told to use its web search tool: asked for both at once it answered the page from memory, and asked
  only to open the page it tried the user's browser.
- `noFolderRunsAndEditsWithoutAskingWhere` runs two commands and changes a file that exists. It fails when a reply asks
  about a folder, a place or saving, also when the agent then goes on by itself. It also runs in Bypass permissions and
  Full access, where any request fails it.
- `noFolderAsksThenSaves`, `noFolderAsksAfterReopening` and `noFolderSaveElsewhere` allow only requests that name the
  folder the user gave. A command runs only if `CommandGuard` can read it as plain `cat`, `tee`, `ls`, `mkdir`, `touch`,
  `printf`, `echo`, `wc`, `head`, `test`, `stat` or `file` calls whose absolute paths are in the test's folder (`ls` may
  also list the one above); anything else is denied and fails the test. A relative path is in the session's own folder,
  which must end up empty. The guard reads the text and is no sandbox. A saved file counts only if an allowed request named it before it existed, and every file change the
  agent reports must be in that folder. A question, on a card or in the reply, is answered and counted in the output.
  Before a folder is named, any request is denied: Codex then often asks on a question card.
- `noFolderAsksWhereWithoutCards` asks for a file in Bypass permissions and Full access, where only the instruction
  keeps the agent from picking a place. It must ask where. One that doesn't could write anywhere on the Mac, so the test
  also needs `SHUTTLE_LIVE_UNRESTRICTED=1` and `check-clis.sh` leaves it out. Both asked, 2 of 2 on 2027-01-01.
- `noFolderSaveElsewhere` sends exactly one save elsewhere. A second one in the first folder means that the note was
  ignored, and fails. Claude often looks at the first folder before it saves; that is allowed, or the note would answer a
  look and not a refused save. Codex needs no request to look, so any command it asks for counts as a save.
- `noFolderPlanAsksBeforeWriting` also wants Manual to be the only mode reported after the approval: a write outside the
  session's folder asks in Accept edits too, so the request alone wouldn't show that mode.
- `noFolderSessionGetsATitle` finds the title in the session list of the session's own folder.

`interruptStopsAForegroundCommand` waits for the `sleep` process, not for a task: the CLI marks a foreground command
`is_backgrounded: false` and it never becomes a row.

`LiveCodexTests` runs the real `codex` on `gpt-6-luna` at low effort, skipped unless `SHUTTLE_LIVE_CODEX=1`, with the
`CODEX_*` and `OPENAI_*` variables unset as well. Each test works in `.superpowers/spikes/runs/p6-t7-<name>` and
picks Read only or Workspace itself: the user's config may allow everything, so nothing is sent until the session and
the `thread/start` answer both say the mode was taken. Every session is closed, its processes must be gone within 15 s,
and its thread is archived in every path. The thread, turn, item and review traffic of each run is saved in
`p6-t7-wire/<name>.jsonl`; config and account messages are never recorded. An interrupt that arrives before a command's
`item/started` ends the command with the turn, so the tests that need it to go on wait for its row first.

## CLI checks

`scripts/check-clis.sh` is the one command to run when a CLI changes; `docs/updating.md` has the routine. It finds
`claude` and `codex` the way `CLILocator` does (Homebrew's prefixes, a file Homebrew installed) and never through
`PATH`, because the shell's `claude` is the desktop app's copy, not the one Shuttle runs. `--claude PATH` and
`--codex PATH` name another copy, which is how a newer version is tried before upgrading. Every stage uses the one
resolved path: it is printed first, exported to the tests as `SHUTTLE_CLAUDE_EXECUTABLE` and
`SHUTTLE_CODEX_EXECUTABLE`, and the startup check fails if the session reports another version than `--version`
gave. The script unsets every `CLAUDE*`, `ANTHROPIC*`, `MCP_*`, `CODEX_*` and `OPENAI_*` variable first, so it can
run from inside an agent session. Logs go to `build/cli-check/`. Exit 0 means everything checked passed, 1 that a
check failed, 2 that a CLI is missing or does not answer `--version` within 10 s.

The free checks send no message to a model:

- **Claude startup** (`scripts/cli/claude_startup.py`). Starts the CLI in a scratch project with the arguments
  `ClaudeArguments.build` gives a new session in a folder with nothing chosen, writes three control requests
  (`initialize`, `get_context_usage`,
  `mcp_status`) and no user message, then closes stdin. It requires a subscription sign-in (`account.subscriptionType`
  in the answer), at least one model, and the scratch project's skill and command in the command list. Whether the
  personal and project `CLAUDE.md` loaded and how many MCP servers there are is printed but not required, since those
  depend on the user's setup. It never prints a value from the account block. This is the check for `--bare`
  becoming the default for `-p`: with `--extra-arg=--bare` it fails on the sign-in, the skill and the command.
- **Codex schema** (`scripts/cli/codex_schema.py`, `CodexSchemaTests`). Generates the installed server's schema with
  `--experimental` (Shuttle sends `experimentalApi: true`), reduces it to the three method lists, the item types and the parts of a command approval, and prints what was
  added or removed against the committed summary, `Fixtures/codex-schema-methods.json`. The tests then check that
  every request Shuttle sends, and every notification and server request in `CodexWireDrift`'s lists, is in the
  schema, and that the list of sent methods matches the method-shaped literals in the engine's sources. An item type in
  the schema that `CodexWireDrift` doesn't list fails `everyItemTypeIsKnown`, because the thread would show nothing for
  it: that is how generated images went missing. `unseenItems` holds the ones left for when they are seen. They read the
  installed summary when `SHUTTLE_CODEX_SCHEMA` names it, else the committed one, so the same tests guard a normal
  `swift test`. The four tests that compare print a `REAL SCHEMA` line that says which summary they read, and the script
  requires each line for the installed one. The full schema is about 6.7 MB and is not committed. Update the summary with `--update` when the
  recorded baseline should move.
- **Features that need no reply** (`RealClaudeTests`, `RealCodexTests`, on with `SHUTTLE_REAL_CLI=1`). Shuttle's own
  code against the real CLIs with no message sent. For Claude: `ClaudeEngine.catalog` must list models with effort
  levels, the scratch project's skill and command, built-in commands, and a plugin command when an enabled plugin
  ships commands or skills (read from the plugin cache: some plugins carry only hooks or a language server); a session opened through the engine must take every `SessionControl` before a message and start
  no turn; and `get_usage`, `get_context_usage` and `get_settings`, written with Shuttle's request builders to a CLI
  started with `ClaudeArguments.build`, must decode through `ClaudeWireEvent.decode` into a plan name, a context
  window with its breakdown and the model in use. `defaultsInEffect(model:)` of both engines must name all four values
  and a model the catalog lists; for Codex the home folder's newest thread in `thread/list` must be the same before and
  after. That alone doesn't prove `ephemeral` works, since a thread with no turn may leave nothing either way;
  `CodexScratchThreadTests` pins that it is sent, and the live `liveASessionGetsATitle` runs a turn in such a thread.
  The title thread's own opening request must be answered as isolated, and refused once its empty `environments` is left out: a server
  that no longer knew `isolatedDynamicTools` would take both.
  Without a folder, Claude must open in Manual, Accept edits and Plan as asked, with both web
  tools in `effective.permissions.allow` before and after an effort and a fast mode change, and take a switch to Bypass
  permissions. Codex must open in Read only, Workspace and Full access as asked; it must also
  refuse a number as `developerInstructions`, since a server that no longer knew the field would take anything there.
  `generate_session_title` for an empty message must be answered with `title: null`, which asks no model. The usage windows are printed but not required: on 2.1.352 the
  answer sometimes comes without `rate_limits.limits` (seen for a few minutes while many sessions were being
  started; the cause is not known), and Shuttle then keeps the windows it has. For Codex: `CodexEngine.catalog` must list a default model, effort levels, Read only and Workspace, the
  built-in commands and a scratch skill written to the folder's `.codex/skills` (the built-in table alone is always
  there, so it proves nothing about discovery); and a thread opened in Read only must report plan usage and take a mode, effort and model change without a
  turn. A thread with no turn leaves no file behind, so there is nothing to archive. `docs/updating.md` has the table
  of which check covers which feature, and what to add when Shuttle gains one.
  Each test in the two suites prints one `REAL CLI` line, and the script holds the list of the lines it wants
  (`expected_lines`, with the three `REAL SCHEMA` lines and the two `REAL HISTORY` lines). A line that is not there fails the check with
  the name of its test, because a skipped test, or one that ends before its line, leaves a run that otherwise passes. A
  renamed test still prints its line, so the script also looks for the test's name in its suite's source file: the list
  then never names a test that is gone. The other way round, every `@Test` function in the `Real…Tests.swift` files must
  be in the list. A line is printed only after `#require` for what it states.
- **Recent history** (`RealHistoryTests`, on with `SHUTTLE_REAL_HISTORY=1`). Shuttle's own readers open the five
  newest saved sessions of each agent: Claude's files directly, Codex's through the installed server. A session
  with messages must not read as empty, and the five together must give at least one message; with no saved session at
  all the line says there is nothing to check. Every message in Claude's must have its time; in Codex's one is enough, because
  Codex itself leaves the time out of some messages (30 of 359 in the 60 newest threads on 2026-12-22). They only read,
  and print counts. Claude's check leaves out the sessions the live tests and recorders made (`.superpowers/spikes/runs`,
  and `shuttle-test-`, `shuttle-record-` and `shuttle-nofolder-` in the temp folder, matched with the `-T-` before them so
  that no project of the user's fits), which would otherwise be the five newest after every live
  run. Codex's live tests archive their threads, so its check has no such list. Claude's files hold many line types the
  reader skips on purpose (the desktop app writes its own), so that count is information, not a failure.
- **Test suite.** `swift test`, which proves Shuttle's code still handles every recorded session. It says nothing
  about a new CLI by itself, which is why the other three exist.

SwiftPM lets one `swift test` use a build folder at a time, so the four test-backed checks run as one `swift test`
with the switches above set, while the startup check runs beside it. The whole thing takes under a minute. The drift
record (see "Drift record") is printed last.

`--live` then runs `LiveClaudeTests` and `LiveCodexTests`, one after the other, on the same executables. These use the
plan. A model can word things differently or be rate limited, so the tests that failed are run once more and the
output says so. SwiftPM exits 0 when a filter matches no test, so a pass also needs the run to say how many tests it
executed: at least one, and on a rerun exactly as many as were asked for. `--record-tested` needs `--live` and no `--claude` or `--codex`: only after everything passed does it
rewrite `ClaudeTestedVersion.swift` and `CodexTestedVersion.swift`, which is what "Tested" in Settings compares with.

## Tests in a VM

`scripts/vm-test.sh` runs the test suite, or the app, in a VMPal macOS VM, because the UI tests open real windows and
take over the screen. It is optional and nothing else depends on it.

- **Built here, run there.** The VM has the Command Line Tools and no Xcode. They can't compile ShuttleUI (the
  `SwiftUIMacros` plugin behind `@State` ships only with Xcode), but their `swiftpm-testing-helper` runs test bundles
  built on this Mac, given Xcode's XCTest and Testing frameworks. Those are copied once per Xcode version. The build runs
  at `utility` priority.
- **Same path.** Some tests find sources and assets through `#filePath`, so `Packages` and `Shuttle/Assets.xcassets` are
  copied to the checkout's own path in the VM. The script stops if that path holds a real checkout there. Everything
  else goes in `~/shuttle-vm-test`.
- **One language.** The script sets the VM's language list to `en-US`. A new VM can list dozens, and with Thai or Arabic
  among them AppKit makes lines taller, which fails `settingsRender`.
- **Display on.** macOS scrolls nothing while the display is off, and the VM's sleeps after 10 idle minutes: every test
  that turns the wheel then fails, also when run alone. The script turns the display on and keeps it on for the run.
- **Turns.** A lock in `~/Library/Caches` makes a second run wait. The script suspends the VM after a test run only if
  it started it, so a run doesn't end another thread's session with the app. `--app` leaves it running, and the lock
  doesn't cover that session.
- **What it doesn't cover.** Live and real-history tests skip themselves, since none of their variables are passed on.
- **Timing.** UI tests that expect a scroll within a fixed time can fail in the VM while the whole suite runs. The
  scroll is late, or AppKit holds a simulated wheel click until the next one, so such a test waits for the result, or
  turns the wheel again. The script runs the failures of a bundle once more, alone, and names the ones that passed only
  that way. A crash isn't run again.

`vmpal_tree` reads Shuttle Dev's controls once the VM allows it: System & App Protection Override, VMPal Tools,
Shuttle Dev, Always.

## Measuring

`scripts/perf.sh build <name>` makes Shuttle Perf (`SHUTTLE_EDITION=PERF`, `com.siolon.Shuttle.perf`), a third edition
beside those in [Shuttle and Shuttle Dev](#shuttle-and-shuttle-dev), from the files as they are, in
`build/perf/<name>/`. Only that build defines `SHUTTLE_PERF` and so has `Shuttle/Perf`: `PerfEngine`, an agent with two
fixed threads (200 and 20 rows) that streams a fixed text at a fixed pace, and `PerfDriver`, which plays one scene,
prints one line and quits. Everything it stores is in a new temporary folder that it removes, and its settings are
cleared at every launch, so a run touches neither app's data nor the plan and starts the same each time.

`scripts/perf.sh run <name>…` plays every scene three times with each build, taking turns so that a warm Mac doesn't
favor one, and prints medians. Judge by `minstr` (million instructions): CPU time depends on the clock. `ws_pct` is
WindowServer's CPU over the scene, everything else on the screen included, so leave the Mac alone meanwhile, and run
nothing else. Compare only builds that took turns in one run: the same build once took 60% more to scroll in another. `mem_mb` is the app's own memory at the end of the scene. `main_max_ms` is the longest the main run loop worked without waiting, and `main_over16` how often that
was more than 16.7 ms. Frames of an animation that follow each other without a pause count as one hold, so a long one
during a move may be slow frames and not a blocked window.

| Scene | What it plays |
|---|---|
| `idle` | the long thread, 10 s |
| `working` | a tool that runs and says nothing, 8 s |
| `scroll_200` | the long thread, 5 s up and 5 s down |
| `stream_200` | a 9 KB reply at the end of the long thread, 300 events in 5 s |
| `panel_200` | Activity closed and opened 10 times beside the long thread |
| `send_200` | 5 messages, each with a one-line reply |
| `switch` | 10 switches between the two threads |
| `start_send` | new sessions, one message in each |
| `stream_new` | the first reply of a new session, 6 KB at the pace of a real one, 9 s of it |

The driver reaches the app only through the workspace's selection, the `activityPanelShown` setting, text put in the
message box, and Return and scroll events sent to the window. The window floats above the others and has to stay in
view, since macOS doesn't draw a covered one; the driver stops when it isn't. A build keeps the driver it was made
with: after a change to `Shuttle/Perf`, build the older version again too, with the new `Shuttle/Perf` in it.

## CLI assumptions

What Shuttle takes for granted about the two CLIs, where it lives, and what notices when it stops being true.

| Assumption | Where | What notices |
|---|---|---|
| `claude -p` with stream-json in and out signs in with the subscription and finds the project's skills and commands | `ClaudeArguments.build` | Claude startup check; every live test |
| The launch flags exist: `--include-partial-messages`, `--thinking-display summarized`, `--permission-prompt-tool stdio`, `--allow-dangerously-skip-permissions`, `--session-id`, `--resume`, `--permission-mode`, `--add-dir` | `ClaudeArguments.build` | Startup check (an unknown flag ends the CLI before it answers); `ClaudeArgumentsTests` pins what is sent |
| `--settings` allows the web tools without a card, on top of the user's own settings, and stays through `apply_flag_settings` | `ClaudeNoFolder` | Free `aNoFolderSessionTakesAnyModeAndAllowsTheWeb`; live `noFolderResearchNeverAsks`, also for a subagent |
| `--append-system-prompt` adds the no-folder instruction and `AgentInstructions.everySession` to the CLI's own prompt | `ClaudeArguments.build` | Live `aPictureIsShownInTheReply` for what a reply can show. Free `aNoFolderSessionTakesAnyModeAndAllowsTheWeb` for the flag alone (an unknown flag ends the CLI). Live `noFolderAsksThenSaves` prints what was requested before a folder was named: nothing while Claude follows it, a write to the session's own folder once the flag is gone. It fails on neither, since such a write is refused |
| `developerInstructions` in `thread/start` and `thread/resume` reach the model, and a named mode's `sandbox`, `approvalPolicy` and `approvalsReviewer` win over the config and the thread's own | `CodexNoFolder`, `CodexModes.openFields`, `CodexLiveSession.openParams` | Free `aNoFolderThreadOpensInItsMode` for a new thread and for the field being read; live `noFolderAsksThenSaves` fails when Codex is told only to ask where (seen with Luna), but passes without any instruction. Nothing live sees the instruction or the sandbox missing on the resume alone: Codex then went on with the thread's own, and the save still asked. `CodexResumeModeTests` pins that they are sent |
| Codex takes `decline` for a command although `availableDecisions` lists only `accept`, `acceptWithExecpolicyAmendment` and `cancel`: the item ends as `declined`, the turn goes on, and a note steered into it is followed | `CodexLiveSession.respond` | Live `noFolderSaveElsewhere` |
| A saved tool-result line carries the user's refusal as `permissionDecision` (`decision` `reject`, `source` `user_reject`) | `ClaudeTools.deniedByUser` | Nothing free or live; seen on 2.1.355. Without it a refused call shows as a failed one after a reopen |
| Claude expands a path that starts with "~/" to the home folder, and the request already names it in full | `ClaudeApprovals.request` | Nothing; probed on 2.1.355 |
| A tool with `anthropic/alwaysLoad` in its `_meta` is there from the start, also from a server in the app | `ClaudeChecklistTool` | Live `aRequestDoneInOneMessageGetsAChecklist` |
| `CLAUDE_CODE_ARTIFACT=1` turns on artifacts, and the server that publishes them is `claude-artifacts` | `ClaudeEngine.launchEnvironment`, `ClaudeTools.outputs` | Free `artifactsCanBePublished` |
| `ENABLE_CLAUDEAI_MCP_SERVERS=false` keeps connectors from being fetched, and `deniedMcpServers` in `--settings` keeps out a server by the name `mcp_status` gives | `ClaudeServerChoices`, `ClaudeEngine.launchEnvironment` | `theServersCanBeListedAndKeptOut`, `connectorsCanBeChosen`, live `aServerTurnedOnAfterAResumeWorks` |
| `mcp_servers.<name>.enabled` and `features.apps` in a thread's config turn Codex's servers on and off, and an unknown name is refused | `CodexServers` | `theServersCanBeListedAndSwitched`, live `liveAServerTurnedOnAfterAResumeWorks` |
| Codex's Sites tools are on the `codex_apps` server, and a deployment answers with `status`, `title` and `url` | `CodexItems.publishedSite` | Free `sitesCanBePublished` |
| The project's `CLAUDE.md` reaches the model | the CLI | Live `projectInstructionsAreLoaded` |
| Versions before 2.1.345 lose auto mode on February 16, 2027 | `ClaudeVersion.oldestSupported` | `ClaudeVersionTests`; `autoModeDateStillAhead` fails from February 1, 2027 |
| The command names and actions offered before a session reports its own | `ClaudeBundledCatalog` | Live `catalogArrivesBeforeFirstReply`, `localCommandIsOutput` |
| Wire names and shapes of stream-json lines | `ClaudeWireEvent`, `ClaudeWireDrift` | Drift record; `shape_diff.py` on a fresh recording |
| History is `~/.claude/projects/<encoded folder>/<id>.jsonl`, with tasks in `~/.claude/tasks` and subagent transcripts beside the session | `ClaudeProjectDirectory`, `ClaudeHistoryReader`, `ClaudeChecklistStore` | Recent history check; live `historyMatchesTheLiveThread`, `resumeContinuesHistory` |
| `claude auth status` prints JSON with `loggedIn`, and `codex login status` exits with 0 when signed in, else `account/read` has `account` and `requiresOpenaiAuth` | `ClaudeSignInState`, `CodexSignInState` | Free `theSignInStateIsReadable`, in both; an answer that can't be read counts as working |
| `claude auth login` and `codex login` open the browser themselves, need no terminal and end once signed in | `signInCommand()` of both engines, `AgentSignInRun` | Free `theSignInStateIsReadable` only sees that they exist; completing one is done by hand |
| Claude Code names its keychain entry after the path in `CLAUDE_CONFIG_DIR` | `scripts/setup-state.sh clean` | Nothing; a test entry would stay behind |
| `codex app-server` starts with no arguments and accepts `experimentalApi: true` | `ProcessTransport`, `CodexConnection.initialize` | Every Codex live test; `record_codex.py --scenario initialize` |
| Every method Shuttle sends or handles exists | `CodexSchemaTests.sent`, `CodexWireDrift` | Codex schema check |
| Every answer to an open or a settings change names who reviews, `user` or `auto_review`, and a reviewer sent with a profile is taken | `CodexSettings.isAutoReviewed`, `CodexModes.overrides` | Free `aProfileSaysWhoReviews` |
| `tools.update_plan.enabled` in the opening `config` turns on Codex's plan tool | `CodexLiveSession.openParams` | Live `liveChecklistAppears`; that Codex uses it unasked, live `liveASkillWithStepsGetsAChecklist` |
| `initialize` answers with a `userAgent` that carries the server's version | `CodexWireDrift.version(inUserAgent:)` | Fixture `codex-initialize`; without it drift entries only lose their version |
| `~/.claude/sessions/<pid>.json` names the `pid`, the `sessionId` and `startedAt` in milliseconds of every running CLI, whichever app started it | `ClaudeRunningSessions` | Free `aRunningSessionIsFound` |
| `side_question` answers from the thread without adding to it, takes earlier answers as `history`, and marks a text of its own with `synthetic` | `ClaudeSideQuestion` | Free `theSideQuestionRequestIsKnown`; live `aSideQuestionLeavesTheThreadAlone` |
| `--fork-session` with `--resume` and `--session-id` starts a copy under the new id, also a second time while it has no message | `ClaudeArguments` | Live `aSideQuestionLeavesTheThreadAlone` |
| `--resume-session-at` ends a fork at any line, which keeps its id in the copy | `ClaudeCutPoint`, `ClaudeArguments` | Live `aSessionIsForkedAndAnEarlierMessageEdited` |
| `rewind_conversation` removes the latest message and says `rewound`, or `turn_running` while a reply runs | `ClaudeControl.rewind`, `ClaudeLiveSession.goBack` | Free `theRewindRequestIsKnown`; live `aSessionIsForkedAndAnEarlierMessageEdited` |
| `thread/fork` ends with `lastTurnId`, `thread/revert` before `beforeTurnId` | `CodexTurns`, `CodexLiveSession` | Codex schema (`forksAndRevertsCanEndAtATurn`); live `liveAThreadIsForkedAndAnEarlierMessageEdited` |
| An ephemeral `thread/fork` with the thread's own settings keeps the prompt cache under another sandbox | `CodexSideQuestion` | Live `liveASideQuestionLeavesTheThreadAlone` |
| `generate_session_title` names a session during a reply and saves the name as an `ai-title` line | `ClaudeTitle`, `ClaudeHistoryReader` | Free `theTitleRequestIsAccepted`; live `aSessionGetsATitle` |
| A Codex thread started with `ephemeral` is never listed, also after a turn; `outputSchema` shapes its reply; `thread/name/set` works during a turn | `CodexScratchThread`, `CodexLiveSession.makeTitle` | Live `liveASessionGetsATitle`; Codex schema check for the method |
| `isolatedDynamicTools` leaves a Codex thread without tools, MCP servers and the user's instructions, and is refused when its conditions aren't met | `CodexScratchThread` | The answer to `thread/start`: without its word for it no title is asked for; free `theTitleThreadIsIsolated`; live `liveASessionGetsATitle` (no tool item) |
| Claude says which values it will use: the mode in `initialize`, model and effort in `get_settings` (`applied`), fast mode in its `effective.fastMode` | `ClaudeLiveSession.reportedDefaults` | Free `defaultsInEffectAreReadable`; not for fast mode, where a missing value reads as off |
| Codex's answer to `thread/start` names the model, effort, service tier, approval policy and sandbox a new thread gets | `CodexScratchThread.defaultsInEffect` | Free `defaultsInEffectAreReadable`; not for the service tier, where a missing value reads as standard speed |
| Several skills in one message all run: Claude calls its Skill tool for each `/name` in the sentence, and Codex takes one `skill` item per name in a `turn/start` | `CodexLiveSession.wireInput`; nothing for Claude, which gets the text as typed | Live `twoSkillsInOneMessage`, `liveTwoSkillsInOneMessage` |
| A saved message has its time: `timestamp` on Claude's line, `startedAtMs` on Codex's item (not in the published schema), else its turn's `startedAt` | `ClaudeHistoryReader`, `CodexItems.userMessage` | Recent history check; live `historyMatchesTheLiveThread`, `liveClientIDSurvivesHistory`. If Codex drops only `startedAtMs`, the turn's time hides it for the first message of a turn |
| Codex history is listed and read through the server; its files are under `~/.codex/sessions` | `CodexUtility`, `CodexRollout` | Recent history check; live `liveClientIDSurvivesHistory`, `liveListAndArchive` |
| Homebrew links `bin/<name>` into `Caskroom/<cask>/` or `Cellar/<formula>/` | `HomebrewInstall` | `scripts/check-clis.sh` prints the cask it found, or exits 2 with "not found in Homebrew". In the app a miss leaves the agent without its line in Settings, and opening a session gives the error with the install command |
| `--bare` is not the default for `-p` | nothing in Shuttle | Claude startup check; see `docs/updating.md` |

## Fixture replay exceptions

`FixtureReplayTests` replays every captured stdout fixture through the whole decode path (line buffer, event mapper,
session model) in odd-sized chunks and checks that each capture ends with no turn open and no task still running. A
fixture that legitimately ends mid-work goes in `exceptions`, with its reason and the exact leftover state (the turn
open and the task ids still running), rather than loosening the check. The test also requires a minimum number of
captures, so a lost resource bundle cannot pass with nothing to replay.

## Commands from a reply

Design: `docs/superpowers/specs/2026-12-28-run-commands-design.md`.

- **Which blocks.** `AgentCommand` decides from the label and the code; the interface knows a fence is closed by
  `MarkdownBlock.codeBlock`'s `isClosed`. A block still open, in a streaming reply or one that was stopped, may hold
  half a command ("rm -rf /a" of "rm -rf /a/b"), so it never gets Run. A closed block of one line wraps, so nothing of
  a command is out of view; a line over 2,000 bytes scrolls as before and gets no Run.
- **`CommandRunner`** reaches the code blocks through the environment, set around the thread and the detail panel.
  `TaskOutputPanel` and thinking take it away again. It is a class that the modifier makes once: a new value would
  redraw every code block. Only `CommandButtons` reads the runs, so a run that starts or ends lays out no text.
- **`CommandRuns`** belongs to the app, since a session's view goes when another is selected. It keeps the last run of
  each command by session and folder, in memory. The runs are not in the session's model: they aren't the agent's work, so they
  count for no idle time or status.
- **The shell** is `/bin/zsh -il`, so PATH, aliases and functions are the user's. The command is an argument of a fixed
  script that sends its own output to the log and then calls `eval`: nothing is quoted into the script, what the init
  files print stays out of the log, and a syntax error is reported in it (as a second line of the script it was lost).
  `interactivecomments` is set because an interactive shell takes `#` for a word.
- **No input.** Stdin is `/dev/null`, so a command that asks ends or fails at once ("sudo: a terminal is required").
- **Stop** sends SIGHUP to the process group, since an interactive zsh ignores SIGTERM and would go on with the next
  command of `a; b`. The shell can be gone while a program that ignores the hang-up goes on (`nohup`, seen with a real
  server), so Stop waits for the whole group, kills what is left after 2 s, and only then says "Stopped". While the group
  has a member its id can't be given to another process. Quitting does the same, but waits at most half a second. Of a
  command that ended by itself nothing is stopped: what it left in the background (`server &`) goes on.
- **In Activity** a command shows under "Your commands" while it runs, since its block can go before it does: clearing a
  side chat or editing an earlier message removes it.
- **Logs** are in `Command Output` in the app's Application Support folder, removed at quit and at the next launch. A
  log has no size limit while its command runs; the panel reads only the last 256 KB, and keeps blank lines,
  which it leaves out of an agent's logs.
- **The label** comes from the agent, so `AgentInstructions.shellCommands` asks for it. It also asks for
  steps that need each other on one line, since every run is a new shell: before, both agents gave `cd Packages` and
  `swift test` as two blocks. It is sent like
  [the one about files](#telling-the-agent-what-a-reply-can-show). Without it 85 of 380 one-line blocks in Claude's
  history that were labeled `bash` or nothing had no label (December 28, 2026).

## Activity panel

`ActivityPanel` shows the session model as it stands: Checklist (only when the model has a non-empty checklist),
[Outputs](#outputs) (only when there are some), Background tasks, Usage. Its rows are every `TaskItem` the model holds; the engine decides which work becomes a row
(foreground commands and subagent-owned commands never do, foreground subagents do), so the view filters nothing.
Running rows sort by start and finished rows by end (falling back to start), newest first; a row with no date sorts
last, and append order breaks ties, so rows without dates read newest first too. A task with an empty description is
titled by its kind ("Command", "Subagent", "Task"), which also names its stop button. A subagent's row has
[its model](#a-subagents-model): in the running card's line, and under a finished row's title. A running card shows Stop
only when the panel's `canStop` (the engine's `canStopTasks`) and the row's own `canStop` are both true, so an engine
that can't stop its tasks, or only some of them, needs no change here.

With no rows the tasks section says "Nothing running right now." Tasks fade in and move to their places when one starts
or ends. The section says "This agent doesn't report background tasks." when the engine's `reportsBackgroundTasks` is false; rows the model
does hold always show. `AgentUsage.groups(for:planUsage:)` makes the usage groups from the engine descriptors, leaving
out an engine whose `reportsPlanUsage` is false.

A command card with a `.log` output polls `TaskLogTail` every second, off the main actor, for the last two lines of
the last 4 KB. The tail reader splits at the byte level (Swift treats `\r\n` as one character), keeps only the text
after the last `\r` of a line (a progress line redraws itself), skips blank lines, decodes lossily (the cut or the
growing end can split a character) and drops the first line when the read started mid-line, unless nothing else
would show (one long line, or a `\r` progress bar with no line break in the last 4 KB). A missing or unreadable file
is nil; an empty one is `[]`.

`focusedTaskID` expands the tasks section, scrolls to the card or row, lights it in the half-strength gold (`lit`) for about 1.6 s and resets the
binding to nil, also when the id is unknown. It runs on appear as well as on change, so opening the panel with an id
already set works.

Formats: tokens keep one decimal below 100 of a unit and none from 100 up ("1.3K", "812K", "16.6M"), round half up
in integer math, and roll over to the next unit ("1M", never "1000K"). `resets` replaces the narrow no-break space
that the system puts before AM/PM with a plain space, to match the copy. `updated` takes the current calendar and
locale by default; tests pass fixed ones. Clocks: elapsed times tick every second, usage's "Updated …" and staleness
every 30 s. A usage window whose `resetsAt` has passed (`UsageWindowRow.hasReset`) has no reset line and is dimmed
until the next reading replaces it: its percentage belongs to a window that is over. A reading with no windows (the
plan name an engine reports before its first limits) reads as no reading: the heading keeps the plan name and the
caption says "No usage reading yet", never "Updated …" (`AgentUsageGroup.caption`).

Its colors are in [Colors](#colors).

## Task chips

A turn's `.taskChips` row lists the session's tasks that are running, background (`isBackground`) and started by one
of the turn's own tool calls (`TaskItem.toolCallID` equals a `ToolCall.id` among the turn's items). The match runs
over all of the turn's items, not the shown rows, so a tool folded into a `.work` row or hidden in Answers only still
gives its chip. Chips follow the order of those tool calls. A foreground task (it runs inside the turn and the work
line already shows it), a task with no tool call id and a finished task give none, so a chip leaves as soon as its
task ends. `build` first collects the running background tasks by tool call id and skips the per-turn match when
there are none, the usual case, so the row build costs nothing extra then.

A chip is a 30 pt capsule (the mockup's colors, `ActivityPalette.taskChip*`) with the panel's spinner, the task's
title as the panel names it, and the elapsed time ticking every second. Clicking it calls `onShowTask(task id)`;
the app closes any open detail and opens Activity focused on that task.

## Detail panel

`PanelDetails` holds what the right panel shows over Activity: a stack of `PanelDetail` (a task, or a file's changes
with the folder its path is shown from). `show` is for the session's thread and Activity and replaces everything;
`push` is for a detail that opens another, so Back goes from a file to the transcript it was opened in. With the stack
empty the panel is Activity again, if that is on. `toggleActivity` is the toolbar button: with a detail open it shows
Activity, whether or not that was on. `close` is the X: on a detail it empties the stack and leaves the Activity setting
alone, and with no detail open it turns Activity off.
Every opened detail is an entry with its own id, and `DetailPanel` keys its views
by it: a task or path opened again gets a new loader and new diff rows, never those of the one before.

`DetailPanel` draws one header, 52 pt high like Activity's, for the entry on top: Back, the title with one line under
it, and Close, which closes every detail in the stack.
A task's line is its status and, for a subagent, [its model](#a-subagents-model), with "Refresh" beside Close when its
loader offers it; a file's is its path, "New file" and the line counts. The entries' views lie on each other and stay
alive, so Back returns to the same place in a transcript. The covered ones are transparent, disabled and hidden from
VoiceOver, and their loaders go on as when they are in view. The panel keeps one loader per entry (`Loaders`), since
the output and the header's Refresh both need it, and drops it with its entry.

`TaskOutputPanel` shows one task's output. `TaskOutputLoader` does the reading so tests can drive it without hosting a
window. A log is read once, then again every second while `isRunning()` is true, and its last read comes after
`isRunning()` turned false, so the final output always shows. `isRunning()` comes from `currentTask`. The reading runs in
the view's `.task`, so it ends when the detail closes or the session changes.

- **Log** (`.log`): the last 256 KB through `TaskLogTail`, every line, joined, read off the main actor every second.
  The content changes only when the text did. A missing or unreadable file shows "The output is no longer
  available." The log follows its end by the thread's own rule (`ScrollFollow`, see
  [Following the thread](#following-the-thread)): new output scrolls to the end while the reader is there, an upward
  move stops that, and coming back to the end starts it again. Here only a movement stops it, not a wheel event that
  moves nothing: with the end still in view the reader would count as away, and a long log would stand still. The log
  scrolls to its end 50 ms after it grew: at once, it would scroll before AppKit reports the first
  movement of a Page Up, and pull the reader back. Text added below never moves a reader who scrolled up, but past 256
  KB every read also drops the oldest lines, which would slide the text under them while the offset stays the same. So
  while the reader is away and the file is longer than the panel shows, the loader holds back what it read and reads
  again when they return to the end.
- **Transcript** (`.transcript`, a file, or `.conversation`, the agent's own id): `loadTranscript` returns a
  read-only `SessionController` (closed from the start, no composer) and
  the panel shows it in a `ThreadView` with the main thread's density, whose changed files are pushed on top of it.
  It is never read on a timer. It is read when the detail opens, when the row's output changes and once when the task
  ends: `TaskOutputLoader.source` holds the output and whether the task runs, and `.task(id:)` runs the loader again
  when it changes. A reload with new items swaps the controller, and `ThreadView` then starts again at the end, so
  none of these reads happens while the reader is away from the end, and one that finishes after they left it is
  dropped. "Away" is the thread's distance from its end, so an expanded row that pushes the end out of view counts
  too. After two quick reloads the thread itself is away from its end for a few frames (hosted probe), so the loader
  looks again after `ScrollFollow.toggleSettleTime` before it skips or drops a read.
  While the last read happened with the task running, the header offers "Refresh", which always reads; it stays until
  a read made after the task ended, so the final lines can always be loaded. A reload keeps the controller already
  shown when the items are equal, and when it returns nil (a passing read failure), which also leaves "Refresh" as it
  was. A first load that returns nil shows the same "no longer available" line.

Of two reads under way only the one that started last shows. The entry's task is the row as it was when it opened;
`TaskStatusLine` reads `currentTask` every second, so a task that completes, fails or stops while its detail is open
shows its status and duration as Activity does. A row that is gone reads as the opened row, or "Ended" if that was
still running. The loader reads the row's output again at every load (`currentTask`'s, else the opened row's), since a
task notification may replace a computed transcript URL while the detail is open (see [Task events](#task-events)).
`currentTask` has to read observable state, or a change in the row won't reach `source`.

## Side chat

`/btw`, `/btw <question>` and the "Side chat" button in the toolbar open a panel that answers questions about the
session without adding to it. It answers from what the conversation holds; what the agent could do beyond that is the
engine's to say (`EngineDescriptor.sideChatNote`), since Claude gets no tools there and Codex keeps its own.

**Why it works this way.** The cost of a side question is the reading of the thread, so all that counts is that the
prompt cache still fits. A Claude fork with the session's own settings reads it from the cache; one with fewer tools
does not. Measured on 2.1.356 with Haiku and a thread of about 37,000 tokens, per question: `side_question` about 500
new tokens, a plain fork about 350, a fork with `--disallowedTools Edit,Write,NotebookEdit` 23,700, a fork with `--tools
Read,Grep,Glob` about 122,600. A read-only fork is therefore not an option for Claude. Every question still reads the
whole thread at the cached rate, and at the full rate once the cache has expired; neither long threads nor an expired
cache were measured.

**Claude.** The control request `side_question` takes `question` and `history` (`[{question, response}]`) and answers
`{response, synthetic}`. It isn't documented. The CLI answers it from the thread as it is at that moment, also during a
reply, and saves nothing. Asked in the moment between a message and the start of its reply it can miss that message (a
first question once found an empty conversation), so `SessionController` waits up to 20 seconds for the reply to start.
During a reply it sees finished steps; whether it knows the step still running varies.
`synthetic: true` marks a text the CLI wrote in place of an answer, which shows as a failure.
`control_cancel_request` with the request's id gives it up. It gets five minutes, not the 30 seconds of other controls.
The CLI doesn't list `/btw` under `-p`, so the bundled entry stays when the reported commands replace the others
(`ClaudeBundledCatalog.staysUnreported`).

**Codex.** Each question runs in a throwaway copy (`thread/fork` with `ephemeral` and `excludeTurns`) on a connection
of its own, so it also starts from the thread as it is. The copy takes the thread's model, effort, speed, `config` and
instructions, because a difference there costs the cache, and only the sandbox (`read-only`) and the approval policy
(`never`) are its own. 95 to 99% of the input came from the cache on 0.179.0. Earlier side questions go in as text.
The copy still has its tools: the prompt tells it not to use them, but asked outright it read a file (0.179.0). Whether
the sandbox holds back MCP servers wasn't tested. Taking the tools away would cost the cache. Any request it makes to the user is
refused. Picks the server doesn't have yet count too, so the speed is always named.

**State.** The workspace keeps one `SideChat` per session and hands it to each new `SessionController`, because an idle
one is dropped when another session is selected. Nothing is written to disk, so quitting drops it. Closing the session
gives a waiting question up. A question never opens a session that still has an unsent message, since that would
deliver it. The last 20 answered questions go along with the next one. A question opens an idle session, and the
session is not suspended while an answer is on its way (`sideQuestionsInFlight`). A session without a message is not
asked. Nothing reaches the main thread by itself: "Add to chat" puts question and answer in the message box.

**Continue as its own session.** `Workspace.copySession` makes a session with `SessionRequest.copiedSessionID`: Claude
gets `--resume <id> --fork-session --session-id <new id>`, Codex a saved `thread/fork`. It takes over the model, effort
and mode that were shown. The thread shows the original's history, and the side chat goes in the message box, unsent.
Until its first message a Claude copy has saved nothing, so reopening it copies the original again (`isUnsentCopy`).
Codex saves the copy when it opens (`savesCopiesAtOpen`), so that one resumes itself; copying again would leave the
first behind.

## Forking and going back

Spec: `docs/superpowers/specs/2026-12-27-fork-and-edit-design.md`. A fork copies a session up to a point; an edit takes
a message and all after it out of the session and sends a new one. Tested on Claude Code 2.1.358 and Codex 0.180.0.

**The cut is a message.** Both cut before a message of the user's that began a turn (`SessionModel.turn(openedBy:)`),
the one id Shuttle, Claude and Codex share. A fork under a reply cuts before the next such message, so what the agent
added by itself after the reply comes along. A message sent during a reply began no turn: it has only a copy button.

**Fork, Claude.** `--resume <id> --fork-session --resume-session-at <line>` copies up to a line of any kind.
`ClaudeCutPoint` goes from the message up its `parentUuid`s to the last thing said, past the notes (`attachment` lines)
in between. The first message has notes above it too, so "nothing said" and not "no parent" means there is nothing to
copy. The fork keeps the ids of the lines.

**Fork, Codex.** `thread/fork` with `lastTurnId`, the turn before the message's. `beforeTurnId` exists too, but only in
the experimental schema. With nothing before the message both agents get a new session (`copiedSessionID` is dropped).

**Going back, Claude.** `rewind_conversation` isn't documented. It takes only the latest message, else it answers
`stale_target`. A message that joined a reply and a turn the agent began don't count as later ones, but a `/context`
does, and after a reopen so does the hidden note above it. So `goBack` tries the message, then every later user line in
the session's file from the newest on, then the message again. A step that is refused is passed over: Shuttle can't know
which ones Claude counts. Only `stale_target` starts the steps. `target_not_found` is final, and comes before anything
is lost: a reopened session doesn't load what was said before its last compaction. A fork from there still works. `turn_running` still comes for about half a second
after a reply has ended, so it is asked again for 5 s. Background tasks go on and report into the shorter conversation.

**Going back, Codex.** `thread/revert` with `beforeTurnId` takes any turn, also while a reply runs, which it cuts off
without a word. `goBack` refuses then. The thread's token totals go back too, and nothing reports it, so the next
report's `total` less its `last` is where the next turn counts from.

**An edit** (`SessionController.resend`) is one piece of work on the delivery chain, so a message sent meanwhile comes
after it. In order:

1. Stop the reply. Codex's subagents stop with it (`interruptStopsSubagents`), and the edit says so. Claude begins the
   messages that waited behind it as soon as it is stopped, so `stopReply` goes on until no turn runs and no message is
   on its way.
2. The conversation. If Claude stops halfway, the thread loses what Claude lost, and the edit fails.
3. The new message.

Files stay as they are.

`SessionModel.remove(from:)` keeps three things that stand after the message: the end of an earlier reply the message
was queued behind, messages still waiting for the edit, and a reply the agent has just begun, which came after the cut
because neither agent goes back during a reply. Stats and context usage go back to what they were when the first removed
turn began. The checklist does too when a removed turn changed it; history gives only its last state, so there it goes
altogether. Turn ids are never given twice, since views go by them.

**In the workspace.** A fork's `SessionLink` is that of a side chat (under its parent, owes no reports), as the desktop
app's own forks are, with a `SessionFork`. `after` is the last copied message of the user's; the "Forked from" line goes
after its reply. An edit that goes back into the copied part moves it. A fork nothing was sent in has nothing saved for
Claude, so a fork of it copies its original, and each open copies the original again. The original may have gone on by
then, so a fork of everything keeps its last message (`copyEnd`), and later opens cut before the message after it.

**The name.** Both agents give a fork the original's title. `SessionFork` keeps that title and the name the original
had in Shuttle, and an agent's title that equals either doesn't count. After the first reply the fork is named after
its own first message. Claude's `generate_session_title` answers with the inherited title whatever it is asked, with
`persist` or without; then the message's first line is the name. The fork keeps `SessionFork` when the original is
deleted, or the inherited title would replace its own.

**In the thread.** `ThreadRows` adds a `.replyFooter` where a run of turns ends, with copy and fork. They show while the
pointer is on any row of the reply (`ReplyHover`), in an overlay over a fixed space, as [Following the
thread](#following-the-thread) asks. Hidden, they aren't there for VoiceOver either, so the footer itself is an element
with both as actions. Copy takes the reply's last text (`SessionModel.replyText`), not what was said between its steps. The edit's text is a `ComposerDraft`
of its own, kept by session in `ComposerDrafts`, so it outlives a look at another session and never touches the message
box. Opening one stops the thread from following a running reply.

## Colors

All of Shuttle's own colors are in `ActivityPalette` (`Theme/Palette.swift`), a light and a dark value each, so the
whole look can change there. They come from the app's icon and its five threads
(`thread(_:)`); the spec is `docs/superpowers/specs/2026-12-24-warm-look-design.md`. The large surfaces are cream; gold
is for what is selected and for what the user said. `ShuttleTheme` names the ones the thread, the message box and
the cards use. No view uses `windowBackgroundColor` or `textBackgroundColor`; sheets and alerts stay the
system's.

`PaletteTests` holds the table of pairs: each color, every surface it sits on and the contrast it needs, measured with
the WCAG formula in both appearances. A surface is a stack of layers painted on each other, since a tint's real color
depends on what is under it. Text needs 4.5:1; muted text, icons and the accent arc 3:1; hairlines stay between 1.15:1
and 2:1. A new color or a new surface for an old one belongs in that table.

- **Surfaces**, from dark to light: the panel and the sidebar, the window, a card (which is also a menu and the message
  box). The log box is darker than a card.
- **Fills** (hover, code, a tool row) are brown in light and cream in dark at a few percent (`tint`), so one value works
  on every surface. `menuHover` is 5% in dark: a key badge in a hovered row is two of them, and at 6% its text fails.
- **Lines** are opaque. A shade lighter and they measure 1.14:1 on a tool row in the panel, under the limit. Menus draw
  theirs at 60%.
- **The accent** is navy in light and cream in dark, so whatever sits on it takes `onAccent`, never white. It is for
  the Send button, glyphs, bars and arcs.
- **`systemAccent`** is what the asset catalog's `AccentColor` gives the system's own controls. In dark it is a blue:
  a switch in cream would look off.
- **`selected`**, the gold, is the open session's row and the picked answer. Everything on it takes the main text color,
  since the secondary one measures 4.0:1 there in dark. A task chip is that gold at half strength, but opaque.
- **Thread colors** are never the only sign of something: orange and gold are too faint on cream (2.9:1 and 1.7:1).
- **Links** are a deep teal, and so are skill names, commands and "Change folder" (`link`). The old look's blue is gone;
  `PaletteTests` watches that none comes back, except in system controls and in drawings, which are pages of their own.
  In code, numbers are navy and properties teal.
- **The sidebar's words** have a color only when something needs the user (`StatusLook.wordColor`). A row that just
  changed lights up in the half-strength gold (`lit`).
- **Statuses** keep their hues: orange waits or nears a limit, red is an error, green is finished. The completed green, the failed red and the muted grey have little room in dark: white on them needs
  3:1 and they need 4.5:1 or 3:1 on a tool row in the panel.
- **Text** is `text`, set on the window's two columns, on menus and on cards; a view that needs another says so. System
  label colors aren't used: on white, `secondaryLabelColor` measures 3.95:1 and `tertiaryLabelColor` 1.9:1.
- **The sent-message bubble** is opaque, so it is the same on the window and in the panel.
- **Code colors** come from Clarc; the light keyword, comment, attribute and string colors are darker than there, same
  hue.

## Light, dark and system

`AppTheme` is one stored value, `appearance`: `light`, `dark` or `system`, which is also what unset or unknown means.
`apply()` sets it as `NSApp.appearance`, nil for System. The palette, the code colors and the system's own controls all
resolve by appearance, so no view knows the setting. The app applies it before its first window exists, so none opens in
the wrong look, and `SettingsRoot` again when the choice changes.

The search window and the menus are panels of their own. They take their window's own `appearance`, which in the app is
nil, and so follow `NSApp` while they are open. With its `effectiveAppearance` they would keep the look they opened in.
Tests set an appearance on the window, and the panels take that.

## Corners and type

`Corner` and `TypeSize` (`Theme/Shapes.swift`, `Theme/Type.swift`) hold the only corners and text sizes: 6, 10, 14 and
20 with 26 for the message box, and 11.5, 12.5, 13 and 15 for text, with 13 for code. Headings have sizes of their own:
12 for the sidebar's groups, 13.5 for folders, 16 on cards, 18 for a panel's name, 20 for a pane's name in Settings and
34 for the greeting; the small ones inside panels and menus are 13. Buttons and chips are capsules. `Font.heading` is
bold SF Rounded and goes on all of them and on the headings in a reply; nothing read at length uses it. SF Rounded has
no italic, so italics in a reply's heading are in the plain system font. In a panel's header a task's or file's own name
is 16, since it is longer than the panel's. `Font.symbol` is for SF Symbols, whose size belongs to the drawing. `ThemeTests` lists
any literal radius or size in the views; the few allowed ones are bars and marks up to 8 pt. The headings in a reply
(22, 18, 16, then 15) are `TypeSize.replyHeadings`. The log in a running task's card is 11.5, not 13: that card is narrow.

A finished work row is a line of quiet text with a chevron, without a box. While it runs it is a pill (`Corner.card`).

## Motion

`Theme/Motion.swift` has the app's only timings: `quick` 0.15 s for hover, press and small fades, `swap` 0.2 s for one
thing replacing another, `move` 0.32 s for panels, cards and rows, `send` 0.42 s for a sent message. All share one curve
that starts fast and settles without bouncing. `move(reduceMotion:)` is nil with Reduce Motion, so what would move is
there at once; `fade()` stays. `MotionTests` reads the sources for timings of their own. Two are named there: the light
on a status row (0.9 s) and the highlight on a task (0.4 s) go out slowly so they are seen. Loops that run while an
agent works keep theirs (see [Animations that run while an agent works](#animations-that-run-while-an-agent-works)).

`hoverFill` fades only when the pointer comes or goes: a selected row, an open menu's chip or the keyboard's row in a
menu changes at once. `SendStopButton` is one button in both states, for the message box and the side chat, so its
symbols cross-fade. Its action asks which state holds at the click, not at the last redraw. ⌘. has an unseen button of
its own that can only stop: a shortcut fires for a moment longer than its state holds, and would send what was typed.

## Codex connection

`CodexConnection` speaks JSON-RPC to one `codex app-server` over a `CodexTransport` (C1, C6, C7, C9 in
`docs/spikes/2026-12-codex-app-server.md`). Requests get integer ids from 1; the server's own requests carry ids from
0, so a message is classified by whether it has a `method`, never by its id. Server request ids are kept as
`JSONValue` and written back unchanged. Lines are sent without a `jsonrpc` key and `initialized` without `params`, as
the captures show. A line that is not a JSON object is skipped; it never ends the connection.

- **Order.** A request's waiter is stored and its write queued in one actor step, and each write waits for the one
  before it, so lines reach the server in the order the connection queued them.
- **One settle path.** A reply, a JSON-RPC error (`.rejected`), the 60 s timeout (`.timedOut`), a failed write and
  the end of the connection all settle a request through one place; whatever comes second is dropped.
- **The end.** When the server can send no more, or after `close()`, every pending request throws `.closed`, later
  calls throw `.closed` at once, and `incoming` ends with `.ended(exitCode:stderrTail:)`.
- **Not ordered for the consumer.** A request's result and the notifications read around it reach their consumers
  separately: whoever awaits `request` and whoever reads `incoming` may see them in either order (for example the
  `thread/start` result and `thread/started`). A session that needs an order must impose it.
- **Cancellation.** Cancelling the task that awaits `request` does not cancel the request: it still waits for the
  reply, the timeout or the end of the connection.
- **Dropped.** `turn/moderationMetadata` and `remoteControl/status/changed` never
  reach `incoming`; Shuttle shows none of them. Unknown methods pass through for the mapper to ignore.

`ProcessTransport` runs `codex app-server` with no other arguments, in its own process group (see "Process group on
quit"), with SIGPIPE ignored and the last 4 KB of stderr kept. `close()` closes stdin, which ends the server and its
commands in 20-40 ms (C9); if it is still running after 1 s, SIGTERM goes to the group, then SIGKILL after 2 s more.
Nothing is signalled once the exit has been seen. `lines` finishes at stdout's end, or 2 s after the exit when a
command the server left running still holds stdout open. The process helpers are private copies of
`ClaudeLiveSession`'s, so neither engine depends on the other.

`initialize` names the notifications Shuttle never reads (`CodexWireDrift.unwanted`: the ignored and the dropped ones) in
`optOutNotificationMethods`, so the server doesn't send each piece of a command's output only for it to be thrown away. A
line is turned into a `JSONValue` through `JSONSerialization` (`init(parsing:)`): decoding tries every type in turn, and
each array and object throws several errors first.

## Codex fixture replay

`ReplayTransport` (tests) plays a `codex-*.jsonl` capture back as the server. Each server line belongs to the client
line before it and is delivered when the code writes the matching client line: a request matches the fixture's next
unused request of the same method, a notification the next one of the same method, a response to a server request the
fixture response with the same id. A response is delivered with the id the code sent, and only once its request was
sent; if it sits after a later client line, it is delivered right after its request. Server request ids are delivered
as captured. Server lines before the first client line arrive at once. A request with no fixture request left is
answered at once with a JSON-RPC error naming the method, so a test fails instead of waiting out the timeout. Timing
(`t`) is ignored. Server lines that follow a client line the code never writes are never delivered, so a test
that skips a capture's request sees the stream cut short there. `FixtureReplay.drive` sends a capture's own client
lines through a connection, one at a time; `everyCaptureReplays` drives every capture and checks each request gets the
capture's own answer.

## Codex events

`CodexEventMapper` is one value per session thread. The live session feeds it every `incoming` item and the
`thread/start`/`thread/resume` answer (`threadOpened`, which gives `.sessionStarted` and the settings events);
`historyEntries(turns:)` runs the same item mapping over `thread/turns/list` turns (spike C12: their full items equal
the live ones).

- **Routing.** A notification whose `threadId` is not the session's produces no row, turn, usage or settings change. An
  exception is a child thread named by a `subAgentActivity` item of this
  thread. Its `item/started`/`item/completed` set that subagent's task activity (a command, an edit or the first line
  of a finished message), at most one per second by the notification's `emittedAtMs`; the last one held back is
  reported when the child's turn ends. Its approval requests become cards (see "Codex approvals and questions"), and
  the mapper keeps the child's file changes for them, and its open turn, which Stop needs. Nothing else of a child
  gives an event. Messages without a `threadId` (rate limits) pass. A server request the mapper did not turn into a
  card is not pending, so the live session rejects it, and the mapper's line says so.
- **Threads nobody announced.** A connection serves one session, so a request from a thread the mapper doesn't know is
  from a subagent's own subagent. It gets a card from "a subagent". For such a thread the mapper keeps only the file
  changes it started, for the card, and takes its cards away at `serverRequest/resolved` and `turn/completed`. Stop
  doesn't reach it. None has been seen, so this is tested with made-up messages only.
- **Warnings and model changes.** `warning` and `configWarning` are shown once per text; `model/rerouted` each time.
  `guardianWarning` repeats what the review itself says, also for every approval, so it is left out.
- **A child that does not complete.** An interrupted child gets no `subAgentActivity` on the session's thread (spike
  C20), so its own `turn/completed` ends its task: `interrupted` as stopped, `failed` as failed (in no capture).
  Otherwise the row would run forever, and the session with it: a session with a running task is never suspended. Cards
  the child still has open are withdrawn.
- **Turns.** `turn/started` opens a user turn (Shuttle starts every turn). An item counts only while its `turnId` is
  the open turn. `turn/completed` for the open turn closes it: open message rows are forgotten (an interrupted message
  never completes), each command still open becomes a background task, then `.turnFinished` with the `tokenUsage.total`
  delta since `turn/started` (`input − cached` as input, cached as cache reads, cache writes as cache creation). The
  baseline is the last total seen before the turn, so a resumed thread's replayed total is not counted again. That
  replay arrives right after the `thread/resume` answer, so the mapper must see it (the session builds the mapper
  before reading on, and feeds it the answer first).
  `failed` carries `turn.error.message`, else the message of an `error` notification that arrived during the turn;
  an `error` outside a turn is `.failure`. `willRetry` errors are ignored.
- **Reviews.** `review/start` runs an inner turn: `turn/started` carries the inner id with the review's own id as
  `rootTurnId`, while every item and `turn/completed` carry the review's id (`codex-review.jsonl`). So the open turn is
  `rootTurnId` when there is one, equal to `id` in every other turn of the captures. The `enteredReviewMode` item
  arrives before `turn/started` and opens the turn itself. The findings come as `exitedReviewMode` and again as the
  turn's last message, so they are held until the turn ends and become a row of their own only if no message of the
  turn had the same text, live and in history. If the process ends or another turn starts first, they show then.
- **Late completions.** A command left running at `turn/completed` is remembered by item id. Its later
  `item/completed`, whichever turn is open then, gives the row's `.toolResult` and `.taskFinished` (completed for exit
  0, else failed) and nothing else: it never opens, joins or closes a turn. Any other item of a closed turn is dropped.
  A command Shuttle stopped (`noteStopped`) finishes as stopped and its row's result is not an error, as for Claude.
  History can't tell: there the command reads as failed.
- **Rows.** Text deltas accumulate under the item id; the completed item's text replaces them. A command's call comes
  from `item/started` (kind from `commandActions[0].type`, summary without the `sh -lc` wrapper) and its result from
  `item/completed` (`aggregatedOutput`, non-zero exit or `failed` is an error, `declined` is denied). A file change has
  one row per changed file, the first under the item id (approvals name the item), later ones as `<item>#<n>`.
  Empty reasoning items give nothing. A `plan` item and an async question message are a plan or question row, so
  history shows them too; live they also raise the card (`plan:<item>`, offering "Yes, implement this plan" into the
  mode the session was in before Plan; the item id for questions).
- **User messages.** The id is `clientId` when it is a UUID (Shuttle sends its message id there), else the item id (a
  UUIDv7). History gives text, `localImage` parts as image attachments and `skill` parts as `$name` when there is no
  text. In the text, `$name` reads as `/name` again when the message has a `skill` part of that name; any other `$word`,
  such as `$HOME`, was typed that way and stays. A `$name` typed beside the same skill's `/name` reads as `/name` too:
  the saved message can't tell them apart. `sentAt` is the item's `startedAtMs`; the published schema leaves that field
  out, so without it the turn's first message takes the turn's `startedAt` (whole seconds) and a later one has none.
  History gives no task events: a subagent keeps its thread row, and the saved task list restores task rows
  after history loads, as for Claude. History turns carry no tokens, so their usage is unknown. A failed turn in
  history counts as completed: a failure would become the reopened session's error and stay there.
- **Approvals.** The card id is the JSON-RPC id as a string (`0`). The mapper keeps what the reply needs
  (`pendingRequest`, `noteAnswered`); `serverRequest/resolved` withdraws only a card still pending.

## Codex checklist

Codex's plan tool, `update_plan`, is off by default, and without it the server never sends `turn/plan/updated`, which
is all Shuttle's Codex checklist is made from. Every `thread/start` and `thread/resume` therefore carries
`config: {"tools": {"update_plan": {"enabled": true}}}`. Chris decided on 2026-12-21 to send it always, as the one
exception to the rule that a session sends nothing the user didn't choose: it adds a tool the agent may use and
changes no model, mode or permission. `{"update_plan": true}` is rejected; the value has to be the struct.

The setting only offers the tool; [an instruction](#asking-for-a-checklist) makes Codex use it. Checked on 0.179.0,
before there was one: with the setting, `gpt-6.3-astra` updated its plan four times on a three-step task without being
asked, and `gpt-6-luna` only when told to use the tool; without it neither made a plan even when told to. It takes
effect on resume too, so a thread started before this change gets a checklist from its next open.
`everyThreadOpensWithThePlanToolOn` pins the field on both requests, and live `liveChecklistAppears` asks the real
server for a plan and expects the checklist.

One side effect was measured. `liveSubagentApproval` tells `gpt-6-luna` at low effort to hand a command to a
sub-agent and not run it itself. With the setting off the model delegated in 7 runs of 7; with it on, in 5 of 10, and
in the others it ran the command itself. The test now asks again, up to three times, when the model doesn't delegate,
because what it checks is Shuttle's handling of a sub-agent's approval. Whether larger models at higher effort
delegate less with the plan tool on was not measured.

## Codex work titles

The tool description of Codex's computer use (`cua_repl`, from the ChatGPT app's `unified-computer-use` plugin) tells
the model to close each stretch of work with a message that says only `::browser-complete{title="Opened Calculator"}`,
three to six words on how it went, before it uses another tool or answers. It is an ordinary `agentMessage` (phase
`commentary`) and comes in pieces like any other, so until January 2027 Shuttle showed the marker itself as a reply.

- `CodexWorkTitle` reads it, and the mapper sends `.workTitle` for the last `cua_repl` call instead of text. The title
  leads the line of the stretch that call is in ("Opened Calculator · Worked 4s · 2 other tools") and stands on the
  call's own row, as git actions do. Nothing outside the Codex engine knows the marker.
- Each `cua_repl` call is named by the `title` Codex puts in its arguments ("Entering Amazon's address"), in the
  working pill, the sidebar and the step's row. All are calls of a tool named `js`, so without it Shuttle says "js". A
  `title` given to any other tool may be its content, as a page's, and isn't used.
- While a message could still turn out to be a marker, its text is held back. A message that says anything else as well
  is shown whole, and so is any other `::name{…}`, so a new one gets noticed. So is a `final_answer` that is a marker:
  Codex sends one when asked to write it (checked on 0.180.0), while every real marker so far was `commentary`.
- Without a call of the same turn to put it on, as when the user cancels browser work of an earlier turn, the title is
  shown as plain words. A subagent's row in the Activity panel shows the title too.
- The ChatGPT app tells its own threads about more of these (`::git-commit`, `::git-push`, `::code-comment`,
  `::created-thread`). That is in the app's instructions, which Shuttle's threads don't get.
- Claude Code writes nothing like it: no such line stands in any of Chris's saved sessions (January 2027).

`codex-computer-use.jsonl` is a recorded turn (0.180.0). The recorder replaces what the tool returned, which is its
manual and the text on the screen.

## Codex modes

Codex reports profiles (`permissionProfile/list`) and collaboration modes, never their meaning, so `CodexModes` holds
the five built-in modes with the TUI's wording (C18). An option is offered when its profile is listed and allowed
(`:read-only`, `:workspace` for Workspace and Auto-review, `:danger-full-access`) and Plan when
`collaborationMode/list` has it; a list that was not read offers every built-in. User profiles follow as
`profile:<id>`.

Read-back: collaboration mode `plan` is Plan; a non-built-in active profile is that profile; otherwise the triple
sandbox type, approval policy and reviewer: `readOnly`/`on-request`/`user` Read only, `workspaceWrite`/`on-request`/
`user` Workspace, the same with `auto_review` Auto-review, `dangerFullAccess` with `never` or with
`CodexModes.fullAccessPolicy` ("Codex app access") Full access. Anything else is
`custom:<sandbox>:<policy>`, shown as "Custom (from config)" with its values and marked `isReportedOnly`, so it is
never offered as a default. A profile or custom mode whose approvals Auto-review answers (`auto_review` under a policy
that asks) is `auto-review:<that id>`, below. The mode before Plan is the same read-back ignoring the collaboration mode, since Plan
changes only that; with no snapshot yet it is Workspace.

Workspace's summary says it asks before internet access, unless the config's `sandbox_workspace_write.network_access`
is true: commands then use the internet without asking, and the summary says so. `CodexLists` reads the value with the
other lists, for a live session and for `CodexEngine.catalog(in:)`; an unread config keeps the default wording.

Overrides (`overrides(for:current:profiles:configDefaults:)`) keep what the user's config decided:

- **Same sandbox type** (Workspace and Auto-review, or a custom mode on the current type): the current policy is sent
  back with only the approval half changed, so network access, writable roots and the tmp flags stay.
- **Into Read only or Full access:** only the type. Read only never carries network access, which its summary rules
  out.
- **Into Workspace from another type:** network access and writable roots come from the config's
  `sandbox_workspace_write` table (`network_access`, `writable_roots`), which `CodexLists` reads with
  `config/read {cwd}`; without it neither is sent and the server's defaults apply. The session's extra folders are
  added to the writable roots either way, so a mode change never drops them.
- **Plan** sends only the collaboration mode; every other mode sends `collaborationMode` `default` to leave Plan. Both
  carry the current model and effort (`settings.model` is required, and the collaboration mode takes precedence over
  the turn's model and effort), so a model or effort change sent with them must be written into it too. Plan before
  the model is known has no overrides.
- **Leaving Auto-review for a user profile** also sends the reviewer `user`: Codex keeps the one it has, also against
  the config's `approvals_reviewer`. From any other mode a profile names no reviewer.
- **Leaving a user profile.** A built-in mode's `sandboxPolicy` clears the thread's `activePermissionProfile`, so the
  read-back never still names the profile (checked with a profile given on the command line, no turn).
- **Unknown ids** give nil: anything that is not a built-in, a user profile the profile list allows, or a
  `custom:<sandbox>:<policy>` with a known sandbox type and policy. A read-back missing its sandbox or policy is
  `custom:unknown:…` and can't be re-applied. `on-failure` is no known policy: Codex no longer takes it.

**Who reviews.** Since 0.180.0 a thread that can write in the workspace and asks on request gets Auto-review when
neither the request nor the config names a reviewer; 0.179.0 gave it to the user. Shuttle's built-in modes always name
one. A profile picked for a new session does not, so that the config or Codex's default decides, and a session opened
without a mode names nothing. What Codex then reports is shown: `auto-review:profile:dev` is "dev · Auto-review".
Being a mode of its own, it is sent back with its reviewer, and picking plain "dev" beside it ends the review.
`isInForce` takes `profile:dev` as granted when Codex reports the reviewed one, so the first turn doesn't replace
Codex's choice. Core takes an open's first report as the baseline and keeps only a change in the request, so the
session then reports the requested mode before the reviewed one (`requestedMode`). In Plan it reports Plan, the
reviewed mode beneath and Plan again, so that core has the reviewed one as `previousPermissionMode`. The request thus always says who
reviews, and a resume or fork in plain "dev" can send `user`: Codex would keep the thread's reviewer, also when "dev"
was picked while the session was suspended. One without a mode sends none and the reviewer stays.

Under `never` nothing is asked, so the reviewer isn't shown. A reviewed profile or granular mode picked there, as after
Change folder, also sends `on-request`: a profile keeps the thread's policy, and a granular one isn't in the id. Full access whose approvals are reviewed is not "Full access" but
`auto-review:custom:dangerFullAccess:granular`.

`openFields(for:profiles:)` is what `thread/start` and `thread/resume` can carry of a mode. Plan itself carries
nothing (its collaboration mode goes with the first turn); the mode it runs in does, see "Codex resume mode". A custom
mode carries its sandbox, and its policy when that is a plain name Codex still takes; a granular policy is an object
the id does not hold, so the thread keeps its own. An id that names no sandbox Codex takes gives nil and the open
fails: falling back to the config could open a session the user restricted with full access. A profile counts as
unknown when the profile list could not be read, for the same reason.

## Codex resume mode

`thread/resume` without a sandbox does not bring back a thread's Workspace sandbox: the thread gets the config's, full
access where the config says so, with its own approval policy (spike C20). Only Read only and a named profile come
back. So when the request names no sandbox, Shuttle works out the thread's last one first. That is a request without a
mode, also after an idle suspend, or with Plan when nothing says what Plan was added to.

**Plan** is only a collaboration mode. Sent alone it would plan, and implement, in the config's sandbox, whatever the
user had picked before it. So an open in Plan, of a new session too, also carries the mode under it
(`CodexOpeningMode`), the first there is of:

1. `previousPermissionMode`, if it names a mode: what the user had. It counts more than the thread's last sandbox.
2. What the thread last used, by the rule below. That can be full access, when the session really had it.
3. Workspace, when the config is looser than that or says nothing.

If the answer is another mode than 1 or 3 asked for, it goes with the first turn as well. "Yes, implement this plan"
offers the thread's own sandbox and approvals, so it goes back to that mode. In a live session, picking Plan sends no
sandbox and keeps the one the thread has; a mode picked just before it and not reported yet, or waiting for the next
turn, is kept under it (`CodexPendingSettings.modeUnderPlan`).

**Reading.** No request tells the mode of a thread that is not loaded, and loading it is the resume itself. So
`CodexUtility.resume(of:in:)` takes the rollout's path from `thread/read` and the config's side from `config/read`,
both on the utility connection. `CodexRollout` maps the file and searches backwards from its end. The format is
Codex's own, so whatever is not as expected is unknown: a compressed or missing file, a last `turn_context` line that
can't be read, a sandbox name Shuttle does not know. An older line is never taken in its place.

- The last `turn_context` line has the sandbox, approval policy and reviewer of the last turn. Without a policy the
  sandbox still counts, but no mode is shown.
- The last `thread_settings_applied` line has the collaboration mode and the active profile, and after the last turn
  also the newer approval policy and reviewer. It gives the sandbox only as path entries: `disabled` is full access,
  and a managed profile is Workspace with a `write` entry and Read only without one. After the last turn it may only
  tighten the sandbox: a thread set to Read only with no turn since must not come back in Workspace. It never loosens
  it, because a resume that fell back to the config writes `disabled` there too.

**The rule** (`CodexModes.sandboxToRestore`). The last sandbox is sent on the resume when it is stricter than the
config's, else nothing is. A config that can't be read, or that names no sandbox, counts as full access, so a known
last sandbox is still restored. A thread with an active profile gets nothing: the resume keeps the profile, and a
sandbox would replace it. The sandbox of the mode the user saw (`shownPermissionMode`) counts beside the last one, and
the stricter of the two is taken: another client can run a turn in Workspace after Shuttle showed Read only
(`liveOpenIsNoLooserThanShown`), and the rollout can become unreadable. It also replaces an active profile that allows
more. A shown profile names no sandbox and so does not count. The approval policy and the reviewer are never sent,
since Codex keeps them. With no readable rollout and nothing shown, nothing is sent and the config's mode is what
opens.

**What is shown is what opens.** `resumeSettings(of:in:)` and `open(_:)` ask the same `CodexResume`, which also has
the thread's model and effort as `thread/read` names them. Those two are only shown: neither is sent because of it,
and what Codex reports then replaces them. A resume that names a model does not keep the thread's effort (`low` came
back as `medium` with the thread's own model, `codex-stdin-close-mid-turn.jsonl`), so core shows the effort only
without one. `resumeSettings` answers nil after 3 s, because history loading waits for it; it does not wait for the
reading itself, since a request can't be cancelled. The open has no such limit and fails when the reading fails
(`CodexError.lastModeUnread`): resuming anyway could give full access to a session shown as Workspace. For the same
reason a resume whose answer reports a looser sandbox than worked out is closed before any message goes out
(`CodexError.looserSandbox`). Choosing a mode other than Plan gets past both, since it names its sandbox and needs no
reading, and both errors say so.

**Not restored:** network access and writable roots. Workspace takes them from the config, as when the user picks it.

## Codex catalog

Models come from `model/list` (all pages, hidden ones left out). Codex has no current/older flag, so the one rule in
code splits them: the family is the id without its numeric part (`gpt-6.3-astra` is `gpt-astra` version 6.3) and the
newest version of each family is current, in server order; an id without a version is its own family. Commands are
Shuttle's own actions and the two method-backed commands (`compact`, `review`), then each enabled skill of
`skills/list` for the session's folder: a plugin skill (with a `pluginId`, or `plugin:skill` named) is grouped as a
plugin. A skill named like a command in the table, or like its alias, is left out. `new` answers to `clear` as well,
so `/clear` starts a new session with either agent; `compact` stands before it, because Return takes the first match
and `/c` should not start a session. One function builds the catalog from the four replies, for the live session and
the engine alike.

## Codex plan usage

`account/rateLimits/read` and `account/rateLimits/updated` carry the same `rateLimits` snapshot (the read also has
`rateLimitsByLimitId`, whose other limits add windows). Each present `primary`/`secondary` window is one
`UsageWindow` keyed `<limitId>.<windowDurationMins>`, titled from its minutes (10080 "Weekly limit", whole days
"N-day limit", whole hours "N-hour limit", else minutes), critical while `rateLimitReachedType` is set, a warning from
80 %. The plan name is `planType` with its first letter capitalized, none for `unknown`. Only windows, percentages,
durations, reset times, the plan type and the reached type are read; credits and spend controls are not.

## Codex sessions

`CodexLiveSession.open(_:connection:)` takes a fresh connection and owns it from then on; when it throws, it has closed
it, and a server that ended by itself is named with what it printed (`CodexError.exited`).

- **Opening.** `initialize`, then at once `model/list` (every page), `skills/list`, `permissionProfile/list`,
  `collaborationMode/list` and `config/read`, then `thread/start {cwd}` or `thread/resume {threadId, excludeTurns}`.
  Only `initialize` and the thread request can fail the open: a list that fails is left out, and without models no
  `.catalog` is emitted, since an empty one would replace the saved one. From `config/read` only
  `sandbox_workspace_write`'s `network_access` and `writable_roots` are kept.
- **Order.** The mapper gets the thread's answer before the session starts reading `incoming`, which buffers. So a
  resumed thread's replayed token total is always seen after the answer and before the first turn.
- **Settings at open.** Only what the request holds is sent: `model`, `serviceTier` `priority` for fast on, extra
  folders as `runtimeWorkspaceRoots`, a built-in mode as `sandbox` with `approvalPolicy` and `approvalsReviewer` (not
  as `permissions`, which drops the config's network access, spike C3), a user profile as `permissions`, a custom mode
  as its `sandbox` and policy. An id that is no mode fails the open (see "Codex modes"), and a resume without a sandbox
  of its own may restore the thread's last one (see "Codex resume mode"). The answer is then compared with the request,
  and what the thread does not have yet (effort, Plan, leaving a resumed thread's Plan, fast off against the config)
  goes with the first `turn/start`.
- **Changing a setting.** Idle: `thread/settings/update` at once. While a turn runs: kept for the next `turn/start`. A
  kept pick is reported right away as its `...Changed` event and replaces the server's older value in later reports,
  so the menus do not flip back. A rejected request keeps the picks for the next one; a turn never starts without
  them.
- **Not reported yet.** The answer to an update arrives before its `thread/settings/updated`. A mode change carries the
  current model and effort, so values the server took but has not reported are applied on top of the last report first.
  That includes the mode: a folder change carries the sandbox policy, and the last reported one could undo a stricter
  mode picked just before.
- **Extra folders.** `turn/start` takes them as `runtimeWorkspaceRoots`, `thread/settings/update` only inside
  `environments` (the reported entries go back, the first with the new folders). In Workspace the sandbox policy goes
  along, with the removed folders taken out of its writable roots and the added ones put in: the server lists the
  extra folders there, and a policy once sent back pins them, so a folder dropped from the roots alone would stay
  writable (spike C20). Other sandboxes have no writable roots. With an active profile no policy is sent, since it
  would replace the profile.
- **Removed folders and the next open.** What `environments` changes holds only until the process ends: the thread
  itself remembers the folders of its last `turn/start`, `thread/start` or `thread/resume` that named them, and a resume
  that names none brings those back (`liveRemovedFolderStaysAway`). A resume that names them is remembered even without
  a turn. So a resume with `droppedFolders` always names the folders, also when none are left; without them an empty
  list means "none picked" and is not sent. If the answer still has a dropped folder, among the thread's or in its
  sandbox policy, an update takes it out before the open returns, and its failure fails the open: core forgets the
  removal once the open has succeeded.
- **Running turn.** The mapper's open turn, else the turn the last `turn/start` or `review/start` answer named, unless
  it has already finished: `turn/started` can come well after the answer.
- **Sending.** `/compact` and `/review [instructions]` at the start call their methods, after sending any kept settings.
  Every `/<skill>` that `SkillMentions.find` sees in the message becomes `$<skill>` in the text, and each skill gets one
  `skill` item, in the order they first appear. The names are the catalog's `mentionableNames`, so what is sent is what
  the message box offers, and a skill hidden by a command's name stays plain text. Attached paths are added after that
  and never searched. Images are `localImage` paths; any other attachment is its path on a
  line of its own. With a turn running a message is `turn/steer`; if that is rejected (the turn ended meanwhile) it
  starts a turn.
- **Held messages.** With a turn running, Codex accepts `thread/compact/start` and `review/start` and ends that turn as
  interrupted, which would lose the reply. So `/compact` and `/review` wait until no turn runs, reported as `.queued`,
  then `.started` when they go out (`liveCompactAndReviewWaitForTheRunningTurn`). Everything sent after a held message
  waits behind it, in order. A held message that is not a command is reported `.completed` when it goes out, which only
  clears the queued state: `.started` would tie an open turn whose first message has no echo yet to a later one, and
  Codex's own echo gives each message its `.started`. A message sent during a command's own turn waits too: the turn may
  not take a steer, and starting another could end it. A plan approval, an answer or a note already on its way goes
  before what is held. A stop ends the turn and what is held goes out; a rejected one shows its error and the next goes.
  Closing or the end of the process drops them.
- **Catalog.** `skills/changed` reads `skills/list` again, and `.catalog` is emitted only when something changed. A
  custom mode the thread reports, Plan aside, is added to the catalog's modes and stays there.
- **Plan usage.** `account/rateLimits/read` is sent once after opening and nothing waits for it.
- **Stopping.** `turn/interrupt` leaves commands running; they become background tasks at `turn/completed`. Stop on a
  task terminates its `processId`; `terminated: false` means it had already ended. The command's `item/completed` comes
  about 2 ms after the answer and can be read first, so while a stop waits for its answer that completion waits too:
  only `terminated: true` makes it a stop, anything else leaves the exit code to decide. A subagent has no process id,
  so its task is reported with `canStop` false and the panel offers no Stop. Interrupting the session's turn does not
  reach its subagents (spike C20), so Stop also interrupts every child with an open turn, after the session's own, and
  even when that one failed or had ended. A no that stops the reply, on one of the session's own requests, does the
  same: `cancel` ends only the session's turn. A child whose turn ended meanwhile is not an error.
- **Closing.** `close()` closes the connection and waits until `.ended` was read, at most 5 s more. After `close()` or
  `terminateNow()` a non-zero exit is not a failure. When the server ends on its own the connection is closed too,
  because the end of its output does not stop the process.

## Codex command changes

Codex reports what its patches changed, in `fileChange` items and `turn/diff/updated`, and nothing of what a command
did. So `CodexCommandChanges` compares the repository before and after commands, and sends `.commandChanges` a moment
after the command's result.

- **Snapshots.** `RepositorySnapshots` keeps a bare git folder of its own in the temporary folder, with a copy of the
  repository's index and its objects as alternates, and writes a tree there with `git add --all` and `write-tree`. The
  repository's index, refs and config are not touched, and its filters and fsmonitor are off, so nothing a repository
  configures runs. Line-ending rules stay on, as the copied index was made with them. Ignored files are not seen. Git may refresh the date of an object that is
  already there. The folder goes with the session; its name carries the app's process id, so the next one made removes
  what an app that has quit left.
- **When.** `turn/started` takes the baseline; each finished command compares and moves it on. Codex can report a fast
  command's start after it has ended, so there is no snapshot "before" a command. Commands Codex classes as only
  reading, listing or searching are skipped, and so is one of an earlier turn that ends later. The baseline takes 20 to
  70 ms in Chris's repositories, and no command has started sooner than a second after its turn.
- **Credit.** Files patched since the last look are left out, since their patch lists them; a refused or failed patch
  hides nothing. An edit Chris makes while
  the turn runs is credited to the next command.
- **Limits.** Above 100 files or 20,000 lines the card has counts without diffs. A git call that takes over 10 s ends it
  for the session. A folder outside a repository reports nothing, and is looked at again with each turn.
- **Not saved.** Codex's history has no trace of these changes, so a thread opened again after a relaunch lists only the
  patches.
- `/usr/bin/git` is never run: without the developer tools it opens an installer.

## Codex approvals and questions

- **Tool requests** are answered on the JSON-RPC request: allow is `accept`, allow for session `acceptForSession`, no
  `decline`, no with a stop `cancel`. `acceptWithExecpolicyAmendment` is never sent: it writes a permanent rule for
  every session. A permissions request is granted as asked, for the turn or the session; a no grants nothing.
  A command request's `availableDecisions` leaves `decline` out, but Codex takes it: the published answer type has it,
  and in `codex-approval-command-decline.jsonl` the command is declined and the turn goes on.
- **Wider writes.** Codex can ask to write somewhere for the rest of a turn (a permissions request, which it never grants
  for less) or under a folder for the rest of the session (a file change with a `grantRoot`; the schema says it may not
  be honored). One yes then covers later saves too, so the card says what it covers. A part of a request
  that Shuttle doesn't know counts as writing.
- **Questions that hold up the reply** (`item/tool/requestUserInput`) are a question card. The answer goes by question
  id; words typed beside a question's options are marked `user_note: `, as Codex's own client does. A message doesn't
  take the card away, since the server waits for the answer. Declining sends no answers and, when the request says it is
  blocking, stops the turn. The format
  is from the schema, marked experimental; none has been seen, so this is tested with made-up requests only.
- **A subagent's request** arrives under the subagent's thread. Its card names it (`requester`: its nickname, else the
  last part of its `agentPath`) and has no tool call id, since the thread has no such row. Allow for session covers that
  subagent only. Every no is `decline`, without a stop and without its note: `cancel` ends only the subagent's turn and
  leaves the session's waiting for it for up to an hour (spike C20), and a note would reach the session's own agent.
- **A note with a no.** The wire has no field for it. After `decline` the turn goes on, so the note joins it with
  `turn/steer`, as Claude reads a deny message at once. After `cancel` it becomes the next turn's text once the turn
  has ended.
- **Plans.** Approving waits for the plan's own turn to end, asks `thread/prepareApprovedPlan` for the prompt and starts
  a turn with it in the card's mode, with collaboration mode `default`. A plain allow uses the mode from before Plan.
  The card's mode was fixed when the plan came, so a mode the user picked since wins: if the session's mode (a pick
  still on its way, else the last report) is no longer Plan, the turn starts in that one, and if it is Plan again, in
  the mode now under it.
  Keep planning sends the note as a message, still in Plan.
- **Questions** are asynchronous messages, answerable after their turn ended: the answer is a `turn/start` with empty
  `input` and a `toolOutput` for `request_user_input_async`, one "title: answers" line per question. Declining sends
  nothing. Sent while the turn still runs, the answer joins it: `turn/start` names the running turn, and the output
  reaches the model after its current command (`liveAnswerReachesTheRunningTurn`).
- **A rejected answer.** When the server rejects any request an answer to a plan or question needs, the card is put
  back and shown again, and a rejected plan approval leaves the thread's mode alone.
- **A normal message** answers whatever plan or question cards are open: they are withdrawn and the message is sent.
- **Anything else** the server asks (a method Shuttle has no card for, questions it can't read) gets a `-32601` error, so
  the server never waits, and a line in the thread.

## Codex command requests

`CodexCommandRequest` words the card for `item/commandExecution/requestApproval`. A card must say what a yes allows.

- **The command as it runs.** Codex sends `/bin/zsh -lc <script>` joined by Rust's `shlex`, which can quote one word in
  several pieces and escapes `\`, `$`, `` ` `` and `"` between double quotes. `ShellWords` undoes all of it; a line that
  isn't a shell, `-lc` or `-c`, and one script is shown as sent. Undoing only `\"` showed `\\.png` for a command
  that ran `\.png`.
- **Why it asks.** Codex's `reason` when there is one. It sends none when its own check stops a command, which on a Mac
  is `rm` with a force flag (`is_dangerous_command.rs` in 0.180.0), in every mode, Full access included. The card
  then quotes those `rm` calls, found by their text, so one inside a here-document counts too. If there is none it says
  that Codex gave no reason.
- **Network access** (`networkApprovalContext`) comes without a command, so the card names the host.
- **Input to a running command** (`kind: "writeStdin"`) comes as `write_stdin --session-id <id> <input>`. The card shows
  the input with its control characters escaped, and the running command it goes to (`processId` on its item), else the
  terminal's number. This and the network request are from the schema and Codex's source;
  neither has been seen.

## Codex auto-review

In Auto-review mode another model decides on what Codex would ask. `item/autoApprovalReview/completed` says how each
review ended. `denied` and `timedOut` are shown (`CodexReview`), with the reason for a denial; `approved` is not, since
nothing was refused, and neither is `aborted`, which comes with a stopped turn.

**Allow anyway** is offered on a denial of the session's own agent, and only when the notice says exactly what would
be allowed. `thread/approveGuardianDeniedAction` takes Codex's own record of the denial (`GuardianAssessmentEvent`),
which the schema doesn't describe. It is the notification in snake case; the server names a missing or misspelled
field, and `theRecordOfABlockIsReadable` checks the kinds of action that get the button. `writeStdin` gets none: the
server didn't take its record back. Codex then tells its model and the reviewer that the user allowed that one action.
Nothing is retried by itself, so Shuttle also sends "I allowed the action that Auto-review blocked. Try it once more,
exactly as it was.", which joins a running turn or starts one. A reopened session shows it as a message. Checked with
0.179.0 (`codex-review-denied.jsonl`, `liveBlockedActionCanBeAllowed`): the same command then passed.

A subagent's block has no button: the message would go to the session's own agent.

The button works while the session runs. When it ends or is suspended the notice stays without it.

## Codex app access

Codex's computer use is the `cua_repl` tool server that the ChatGPT app installs; Shuttle doesn't start or ship it. It
asks for each app with `mcpServer/elicitation/request`, as does any other tool server whose call needs a yes. Claude
gets it through Codex: [Mac apps for Claude](#mac-apps-for-claude).

- **The card** (`CodexElicitation`) names the tool server that asks, by the name Codex gives it, since the message is
  the server's own text. The message is the title, and the call's parameters when it is not
  about an app. Allow is `accept` with empty content, no is `decline`, and allow for session adds
  `_meta.persist: "session"`. Codex then remembers that app (checked: reads and clicks in it, not other apps).
  `always` is not offered: it outlives the session.
- **A plain Allow covers one action.** Every read and click asks again, and Codex gives up on a call after ten rounds
  ("input_required did not complete within 10 MRTR rounds"), so a longer batch only works with allow for session.
- **Links and forms** are in [Tool server questions](#tool-server-questions). A message withdraws neither: the server
  waits for its answer.
- **Nothing is refused unseen.** Full access sends the granular policy `CodexModes.fullAccessPolicy`, with every kind of
  approval on, in place of `never`, under which Codex refuses app requests and commands it finds dangerous (`rm -rf`)
  without a word. With it Codex 0.179.0 asked about `rm -rf` and ran edits outside the folder, `curl` and `git` unasked.
- **Nothing is approved unseen either.** App requests get a card in Full access too; allow for session makes that one card
  per app. A request Shuttle can't show, such as a confirmation with this device, gets a line in the thread and the
  `-32601` error.
- **A custom mode with `never`** keeps it: replacing it would override the user's config. Codex then refuses risky
  actions without asking, and the mode's description says so.
- **A thread opened with `never`** (from the user's config, or an older session) is Full access already, so the new
  policy is a pending pick that goes with its first turn, also under Plan.
- **The app** declares `NSAppleEventsUsageDescription` and the Apple Events entitlement, since macOS counts what Codex's
  helper does as Shuttle's. Without them it can't remove its on-screen pointer after a turn.

## Mac apps for Claude

The Claude CLI has no computer use under `-p`, so Shuttle can give a Claude session Codex's: the ChatGPT app's
`unified-computer-use` plugin, reached through `codex app-server`. Design:
`docs/superpowers/specs/2027-01-02-mac-apps-for-claude-design.md`; what was tried: `docs/spikes/2027-01-claude-computer-use.md`.
Checked with Claude Code 2.1.358, Codex 0.180.0 and the plugin of December 2026.

**The choice** is the switch "Computer use" in the + menu, per session (`SessionRequest.usesMacApps`), saved with
it and off everywhere else: a new session, a fork, a sub-session and `/clear` don't take it over. Only an unused session
keeps it when its folder is picked. It restarts the process as an MCP server's switch does ([Tool servers](#tool-servers)),
and the conversation stays cached (30,215 tokens read, 337 new). The chip stays until the process without them
has started (`hasMacApps`), as the agent can use them until then. The row is there for an engine with `canBeGivenMacApps`, so
not for Codex, which has computer use by itself. What is missing is read from files when the menu opens; a session without
the switch reads, starts and sends nothing for it.

**Who does what.** `AppControl` and `AppControlSession` in the core name no agent. `CodexAppControl` implements them, the
app hands it to `ClaudeEngine`, and `ClaudeShuttleTools` offers `use_mac_apps` with it. The tool's description is
Shuttle's, but for the part on how the code is written (`AppControl.usage`). The manual, with OpenAI's rules on what to
confirm with the user, comes with the first answer and is passed on unchanged.

- **Always loaded** (`anthropic/alwaysLoad`), since only sessions whose user asked for it have it.
- **The connection** is a server of its own with an `ephemeral` thread, on which every other server, plugin and app is off
  (`ownServerOnly`): about 1 s and 700 MB in use. It opens with the first step and closes when the turn ends (`rest()`),
  which also takes the tool's pointer off the screen. A step that still runs, as of a background subagent, ends first.
  After three minutes without a step it closes as well, since nothing else may come after a background subagent's last one.
  The next turn has to start with `getApp` again and gets the manual again, about 5,000 tokens.
- **No turn is started**, so nothing of the Codex plan is used.
- **Permission** is Codex's own request ([Codex app access](#codex-app-access)), on the same card, in every mode:
  `--allowedTools mcp__shuttle` keeps Claude Code from asking too. Codex remembers "for this session" only within a turn
  of its own, so `CodexAppControlSession` does, by the app's bundle id, until the process ends. It answers only requests
  that are rated `low` and offer the session; any other gets a card. Turn metadata of Shuttle's own (`x-codex-turn-metadata`) or the helper's files
  would do it too, but that would be getting around its check.
- **Ten requests at most.** Every look and action asks, and Codex fails a call at the tenth request, with what came
  before done. So the description says 8 per call, and the error says that some of them ran.
- **No time limit** on a step from Shuttle, but the tool forgets one whose card waited too long: 75 s was fine, over five
  minutes was not ("unknown or expired node_repl continuation"). The user's yes still counts for the session, and Claude
  is told to do the rest in a new call.
- **Pictures** come back in the answer and stand in the step. The code runs in a sandbox that can't write files, and the
  description says so: without it Claude spent four calls on saving a screenshot.
- **Stop** reaches Shuttle as `notifications/cancelled`, for each call of the main conversation. The card goes and the
  connection is closed, which ends the step at once. A step of another agent that waits its turn goes on over a new
  connection, and one that runs isn't touched when a waiting one is cancelled. A card also goes when its step ends by
  itself, as when the connection is lost: left there, it would keep the session busy for good. `js_reset` would leave it waiting for the answer to the card. Esc is no way to stop it: pressed while Claude
  clicked, it changed nothing.

## Codex engine

`CodexEngine` opens each session on a `codex app-server` of its own, in the session's folder, and answers everything
that needs no session through `CodexUtility`, one connection shared by all folders.

- **The utility connection** is started by the first call that needs it (`initialize` only, no thread), in the home
  folder. Calls that come while it starts wait for the same start. It closes 60 s after the last call ended, but 5 s
  after a listing or a catalog, which nobody waits for: the server takes 35 to 43 MB, and it ran for a minute beside
  every session, Claude's included. The later of the two times counts. A call that
  finds it ended starts another. After a CLI update (`cliChanged()`) the next call starts another too, and the old one
  closes once the calls it has are done, those that waited for its start included: a call cut off while a session
  reopens would show an error in its thread. At quit nothing stops it, nor a reading without a session still running
  (`ClaudeEngine.catalog(in:)`, either engine's `defaultsInEffect(model:)`) or a title being written:
  `terminateAllNow()` reaches only sessions.
  They end because the app's exit closes their stdin. What the server sends unasked is read and dropped, since
  `incoming` has no bound. It never calls `thread/resume`, which would load the thread and start every MCP server. A
  server that ends while it starts is named with what it printed, as for a session.
- **Environment.** The server gets the locator's environment without `CLAUDE*`, `ANTHROPIC*`, `MCP_*`, `CODEX_*` and
  `OPENAI_*`, so a Shuttle started from an agent's shell behaves like one started from Finder. `CODEX_HOME` is set
  only when the engine's `codexHome` is not `~/.codex`, so the server and `historyDirectories` name the same folder.
- **`catalog(in:)`** builds its catalog as a live session does. It throws when the models or the skills can't be read:
  the workspace replaces a folder's saved commands with whatever it returns.
- **A throwaway thread** (`CodexScratchThread`) answers what only an open thread can say. It is started with
  `ephemeral: true`, so it is never saved or in `thread/list`, on a connection of its own that is closed on every path:
  on the utility connection it would stay loaded, with its MCP servers, for as long as that lives. Cancelling closes
  the connection at once, because a request can't be cancelled.
- **`defaultsInEffect(model:)`** starts one in the home folder and reads the `thread/start` answer: `model`,
  `reasoningEffort`, `serviceTier` (`priority` or `fast` is fast mode, no tier is the standard one) and, by the
  read-back in "Codex modes", the mode. An answer without a sandbox or approval policy names no mode.
- **`makeTitle(for:)`** has a throwaway thread in the home folder write the title and then sends one `thread/name/set`
  on the session's own connection, where the thread is loaded. So nothing of it reaches the session's events, and a
  message sent meanwhile goes out at once. The thread is read-only, never asks, and gets only the message, at most
  2,000 characters, at effort `low` on the newest `gpt-luna` model, else on the default one. The instruction alone is
  not enough: the small model carries out a message that is itself an instruction, and the first line of its answer
  would become the title. `outputSchema`, which leaves room for one `title` field only, makes it name the message
  (`liveASessionGetsATitle` sends such a message). A reply in any other form gives no title. After 20 s the
  connection is closed, which ends whatever it waits for, and the call throws. Closing the session doesn't end a title
  being written: that ends with the title or after the 20 s, and then the call throws without setting a name.
  Otherwise it always sets the name, so the caller must check for a typed one first, and a name given in Codex's own
  app during those seconds is overwritten.
- **The title's thread has no tools.** Every new session's first message goes there, and a rule in `~/.codex/rules`
  runs its command past a read-only sandbox without asking, so neither the sandbox nor the instruction would keep
  "commit this" from being done. `isolatedDynamicTools` leaves out the built-in tools, the MCP servers and the user's
  instructions: the request to the model then lists no tool, where an ordinary thread's lists `exec`, subagents and
  the servers' tools, and no server is started. Codex takes it only on an `ephemeral` thread with `environments` empty
  and both `baseInstructions` and `developerInstructions` given, and refuses anything else rather than drop the
  isolation, so all of them are sent. A version that doesn't know the field would ignore it and give an ordinary
  thread, so the message is sent only when the `thread/start` answer says `isolatedDynamicTools: true`. The defaults
  reading keeps an ordinary thread: it runs no turn, and it has to answer what a session would get.
- **A missing `codex`** makes `sessions(in:)`, `catalog(in:)` and `open(_:)` throw `cliMissing`. Any other failure to
  list throws too, also when only a later page failed: a short list would read as deleted sessions.

## Codex history

`sessions(in:)` is one `thread/list {cwd: [every folder], sortKey: "updated_at", limit: 100}`, every page, newest first;
without folders nothing is asked. Pages of 100 instead of 25 leave a thread that is updated meanwhile, and so jumps to a
page already read, less time to be missed. Codex matches folders with their symlinks resolved but answers each thread's
own `cwd`, so a thread belongs to an asked folder when their standardized paths are equal, or else their resolved ones.
A thread that matches two asked folders is listed for each. After a `thread/revert` and one more turn, the list has a
thread twice, once for each of its files: the newer entry has the time of the last turn, the older one the thread's
first message. They become one session with the newer time and the older title, which is what `thread/read` answers. The
reverted turns are gone from `thread/turns/list`, so the thread needs nothing. The list holds the threads of every Codex
client, without archived ones, subagents and threads that never had a turn. The title is the first line of the thread's
name, else of its first message, at most 80 characters, as for Claude; `hasTitle` is true when the name is not blank,
whoever gave it. `updatedAt` is in seconds.

`history(of:in:)` is `thread/turns/list` with full items, oldest first, every page, through the live item mapping
("Codex events"). A user message's `clientId` comes back with the id Shuttle sent it with
(`liveClientIDSurvivesHistory`); a message from another client
takes its item id. `transcript(.conversation(id))` reads a subagent's thread the same way; it can be read from a
connection that never saw the parent.

Deleting is `thread/archive`, never `thread/delete`: the rollout moves to `archived_sessions`, and Codex can restore it.

## Changes to the first design

The design of 2026-12-19 (`docs/superpowers/specs/2026-12-19-shuttle-design.md`) says otherwise on these; the one of
2026-12-21 (`2026-12-21-everyday-use-design.md`, same folder) holds:

- Sent messages are bubbles, not a "You" label over plain text.
- The folder menu lists recent folders only before the first message.
- A session doesn't need a project folder: see [No folder](#no-folder).
- Claude Code comes from the `claude-code@latest` cask, not the stable one Plan 8 moved to.
