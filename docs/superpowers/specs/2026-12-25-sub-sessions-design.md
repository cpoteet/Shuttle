# Shuttle: sub-sessions

Date: 2026-12-25
Status: approved by Chris 2026-12-25
Builds on: `2026-12-19-shuttle-design.md`, `2026-12-23-status-area-design.md` (session status) and
`2026-12-24-warm-look-design.md` (threads)

Lines marked **(call)** are choices made while writing, not things Chris said.

## Intent

In the Claude desktop app a session can start other sessions, steer them and hear back. The sidebar folds them under
the session that started them, and the thread shows what they say to each other. Shuttle lists the same sessions flat
and hides their messages. Chris wants Shuttle to show them folded, show the back-and-forth, and let Claude start and
steer sub-sessions from Shuttle itself, all in one project.

A **sub-session** is a session that another one, its **parent**, started. A **family** is a parent and its
sub-sessions.

## Goals

- Sub-sessions sit under their parent in the sidebar, whether Shuttle or the desktop app started them.
- Messages between sessions show in both threads, and one that came while Chris was away is marked "New".
- Claude can start a sub-session, message it and hear back when it finishes, with Shuttle alone.
- Messages Chris typed in the desktop app no longer go missing in Shuttle.

## Non-goals

- **Codex.** It has no sub-sessions of its own, and Chris doesn't want them rebuilt here. Its helper agents stay in
  Activity. The sidebar code still names no agent (layer rule).
- Worktrees, other folders, cloud sessions and ssh for sub-sessions.
- Sub-sessions of sub-sessions, starting one from a menu, and moving a session into or out of a family.
- Sessions without a folder: they can't start sub-sessions. **(call)**
- Replacing Claude Code's own messaging.

## Anti-goals

- A sub-session that needs Chris but is hidden in a closed parent.
- Sessions that wake each other in a loop and use up the plan while Chris is away.
- Text from another session that looks as if Chris typed it.

## Approaches

1. **Shuttle carries every message itself, for both agents.** Works alike for Claude and Codex, but is the most to
   build. Dropped: Chris doesn't want this rebuilt for Codex.
2. **Claude's own messaging, with Shuttle adding what is missing (chosen).** Claude Code already carries messages
   between running sessions. Shuttle adds starting, waking and the "finished" report. Claude only.
3. **Chris starts them from a menu.** Simplest, but the agents can't split up or steer work.

Chris first asked for both display and starting, then ruled Codex out unless it supports this natively. That leaves 2.

## What was tested (Claude Code 2.1.355 and 2.1.358, throwaway sessions)

- A session started with Shuttle's kind of flags gets `SendMessage` and `ListAgents`, and is reachable by its name.
- **Tools:** `sdkMcpServers: ["shuttle"]` in the `initialize` request makes the CLI ask Shuttle for its tools over the
  control channel (`mcp_message` requests, answered with `mcp_response`). The model called the tool and got the answer.
- **Live messages:** an incoming message is on stdout only with `--replay-user-messages`: a `user` line with
  `isReplay: true`, `isSynthetic: true` and `origin {kind: "peer", from, name, body, msg_id, verifiedPeerPid}`. The flag
  also echoes Chris's own messages, which have no `origin`. Shuttle drops all `isReplay` lines today.
- **Saved messages:** a `user` line with `isMeta: true`, `turnOrigin: "peer"` and the same `origin`. `from` is
  `local_…` when the desktop app sent it and a socket path when the CLI did. A background subagent's report has the
  same `turnOrigin`, but its text holds `<agent-message` where a session's holds `<cross-session-message`.
  A message that arrives during a turn is saved as a `queued_command` attachment instead, which the reader drops today.
- **A session with no process can't be reached:** `SendMessage` answers `success: false`, "No agent named … is
  reachable", for its name and its id.
- **Permission modes:** a message is held when exactly one of the two sessions is in `bypassPermissions`. The receiver
  gets `system/peer_message_hold` (`state: "held"`, `cause: "mode-mismatch"`, `hold_id`), the sender a
  `system/informational` line. Manual, accept edits, plan and auto all accept messages from manual.
- **Names:** the `rename_session` control request changes the name others use, at once.

Not tested: letting a held message in from Shuttle.

## The sidebar

```
S Shuttle
   Claude Duet app design in… ⌄   3m
      Warm look, part 4: new s…  now
      Warm look, part 3: weavi…  32m
   Shuttle changelog monitor…     2h
   Show more
```

- A parent has a chevron after its title. A click on the chevron opens or closes it; a click on the row selects the
  session, as now. Shuttle remembers which parents are open.
- Families start closed. A parent opens by itself when it starts a sub-session. **(call)**
- Sub-sessions are indented one step, newest first, with the same status words and icons as other rows.
- A family is placed by the newest date in it, so an active one rises. The parent's row shows its own time. **(call)**
- Only parents and ordinary sessions count toward the three rows before "Show more". An open parent shows five
  sub-sessions, then its own "Show more". One that is selected, working or waiting always shows. **(call)**
- A closed parent shows the most urgent status in its family: waiting, then error, then working. Selecting a hidden
  sub-session, from the status area or a notification, opens its parent.
- Searching lists matches flat, as today.
- The status area at the top doesn't change: it lists sub-sessions like any session.
- A sub-session whose parent isn't in the same folder's list shows as an ordinary row. Deleting a parent deletes only
  the parent.
- A sub-session of a sub-session, which only the desktop app makes, sits under the top parent with the others. **(call)**
- Side chats from the desktop app carry the same link, so they fold too. That is display only: otherwise they stay
  ordinary sessions, which can start sub-sessions and aren't part of the family below. **(call)**

**Where the link comes from.** A listing gives each session an optional parent id, with no agent named. Links Shuttle
makes are saved in `workspace.json`. Links the desktop app made come from its own files, read by `ClaudeEngine`:
`~/Library/Application Support/Claude/claude-code-sessions/*/*/local_*.json`, where `spawnedFrom.sessionId` names the
parent's `sessionId` and `cliSessionId` is the id Shuttle knows. Shuttle's own link wins.

- The files are private to the desktop app and can change with an update. A missing folder, file or field means no
  link and no error; the list is then flat, as today.
- There are 1,188 files (354 MB, up to 1.1 MB each) and a listing runs every 2 seconds while an agent writes. So a file
  is read again only when its date or size changes, off the main thread, and never holds up a listing. The sidebar's
  idle cost must not grow measurably (`docs/notes/performance-2026-12-22.md` has the method).
- Check with the signed app that reading them brings up no macOS permission prompt. If one appears, stop and ask Chris.

## The thread

```
~~~~~~~~~~~~~~~ New ~~~~~~~~~~~~~~~
Message from  Claude Duet app design inspiration  ›
```

Each of these is one quiet line. The other session's name is a link to it; the arrow opens the text in place.

| Line | Shows in | When |
|---|---|---|
| Message from *name* | the receiver | another session's message arrives |
| Message to *name* | the sender | Claude sends one |
| Started *name* | the parent | a sub-session starts; the arrow shows its brief |
| Brief from *name* | the sub-session, first row | in place of a message from "You" |
| *name* finished a turn | the parent | its report arrives |
| *name* stopped with an error | the parent | its turn failed |
| Message from *name* is on hold | the receiver | permission modes don't match (below) |

- Messages the desktop app saved look the same as Shuttle's own, live and after a reload.
- A session is matched by id where there is one, then by the process that sent the message, then by its name within the
  family. With no match, the name is plain text and no link.
- "Message to" replaces the ordinary row of that tool call. A send that failed says so in the line.
- A background subagent's report stays out of the thread, as now.

**New.** When a session is opened and a message, brief or report from another session came in since Chris last looked,
a wavy line labeled "New" sits above the first of them. It stays until he sends a message or leaves the session. It is
drawn once in the folder's thread color and doesn't move. What Chris last saw is saved, so a relaunch
keeps it. Replies to Chris's own messages get no line. **(call)**

New is worked out when a session is opened, so listings don't cost more. The desktop app saves when Chris last had a
session in front (`lastFocusedAt`); the later of that and Shuttle's own time counts, so what he read there isn't new
here. Everything from before this feature counts as seen. In the sidebar, only sessions Shuttle runs are marked unread,
with the existing Finished mark once the reply ends. **(call)**

**Missing messages.** The desktop app puts a `<system-reminder>` in front of some messages, and Shuttle skips the whole
message: 41 that Chris typed in this project alone. The reader takes off leading reminder blocks and keeps the rest. A
line that was only reminders stays hidden. "Finished" reports inside the reminders become lines in the table. A line
with `turnOrigin: "host_synthetic"` is never shown as Chris's. Titles taken from a first message follow the same rule.

## Starting

Claude gets a Shuttle tool with a title, a brief, and whether Chris asked for this session.

- **Chris asked:** it starts at once. The tool's description says this is only for when his own words told Claude to
  start one.
- **Claude's own idea:** a card, in the usual place for approvals, shows the title and the brief with **Start** and
  **Not now**. Claude waits for the answer. "Not now" can carry a note, as other cards do.
- **The session runs with permissions bypassed:** it starts at once either way.

This follows the desktop app, which sometimes asks and sometimes doesn't. The tool never brings up Claude Code's own
permission card as well.

The sub-session opens in the same folder with the parent's model, effort, permission mode, fast mode and extra folders.
Claude may name another model only when Chris asked for one. It gets the brief as its first message. Chris stays in the
session he is in. The tool answers with the name to use for messages.

The brief must stand on its own, and the tool's description says that sub-sessions share the folder, so two that write
must not touch the same files. A sub-session doesn't get the start tool. At most four sub-sessions of one parent work at
once; a fifth start is refused with that reason. **(call)**

## Steering and waking

Claude messages another session with its own `SendMessage`.

- **Names.** Every session in a family carries its Shuttle title as its Claude Code name, and a rename passes it on.
  Claude Code saves that name in the history, so other apps show it too. A new sub-session whose title is taken in its
  folder gets a number in its title. For two sessions Chris named alike, the
  family tool shows their ids, and wakes one by its id.
- **Waking.** A second Shuttle tool lists the session's family (name, status, asleep or not) and wakes one that sleeps,
  answering when it can be reached. Both parents and sub-sessions get it. Its description tells Claude to use it when a
  message can't be delivered. It reaches only the session's own family.
- **Sleeping.** The 20-minute idle shutdown stays. A parent doesn't sleep while a sub-session owes it a report.
- **On hold.** Shuttle starts sub-sessions in the parent's mode, so a hold only comes up after a mode change. The
  receiver's line then says why and that matching the modes and sending again helps. If the CLI turns out to have a
  request that lets a held message in, the line gets an **Allow** button. Shuttle never lets one in by itself.

A message from another session can't approve anything for Chris. Claude Code tells the receiver so, and every permission
card still goes to him.

## Hearing back

When a sub-session's turn ends, Shuttle gives its parent a short report: the name, whether it finished or failed, and the
end of its last reply (up to 1,000 characters), marked as another session's words. The parent wakes if it sleeps, and
answers in a turn of its own.

- A turn is reported when the brief or a message from the parent began it or joined it. A turn only Chris typed, or one
  he stopped, is not.
- No report when the sub-session already messaged the parent in that turn. **(call)**
- If background tasks still run when the turn ends, the report waits for the turn in which Claude answers them, and
  gives that one's reply. After 10 minutes without activity it goes anyway and says what still runs. From then on the
  sub-session no longer counts as working for the limit of four. **(call)**
- While the parent is busy, reports wait and arrive together in one message after its turn.
- A sub-session waiting for an approval or an answer sends no report. The status area and the notification tell Chris.
- **The brake** stops a loop, not long work. When reports and direct messages have begun more than 10 turns in one
  family within 10 minutes, without a word from Chris in any of its sessions, Shuttle pauses the family: it holds
  reports and interrupts the turn a further message begins. A line in the parent says so, with **Continue**. Writing in
  the family also lifts it. Slow overnight work isn't affected. **(call)**
- Quitting Shuttle drops nothing: waiting reports are saved and go with the parent's next message. A sub-session that was
  working is reported as cut off when Shuttle quit. Launching Shuttle never starts a turn by itself. **(call)**

The report is saved in the parent's history as a user line in a fixed form that Shuttle's reader recognizes, wrapped so
that the desktop app hides it. A sub-session's finished reply posts no macOS notification when its report reached the parent,
since the parent carries on. In every other case it does, and so do approvals, questions and errors. **(call)**

For sub-sessions the desktop app started, Shuttle shows the family but sends no reports and wakes nobody by itself. The
wake tool can open one that has no process anywhere. A session the desktop app is running is never opened a second time.

## When things go wrong

| What | Then |
|---|---|
| A sub-session can't start | The tool gives the error to Claude; no row is left behind |
| It ends unexpectedly | Its row shows Error, and the parent gets the "stopped with an error" report |
| The parent is deleted | Sub-sessions become ordinary rows; their reports are dropped |
| The CLI drops `sdkMcpServers`, the replay flag or `SendMessage` | Sessions work as before without the feature, and the CLI check fails by name |

## Checks and tests

- **Free CLI checks:** the start-up arguments with the replay flag, and Shuttle's tools listed as connected.
- **Live checks (`--live`):** one session starts a sub-session through the tool, messages it and gets its report. One
  message between two sessions arrives live and reads the same from history. One hold between mismatched modes.
- New message types go in the handled lists with recorded fixtures, and rows go in the tables of `docs/updating.md`.
- **Desktop files:** a check that this Mac's files still give links, reported as a warning, since they aren't the CLI's.
- **Unit tests:** the folding and its limits, status of a closed parent, both history forms, reminder stripping, the New
  line, who is reported and when, the brake for reports and for direct messages, names, and refusals.
- **By eye in Shuttle Dev:** the real "Claude Duet app design inspiration" family, light and dark, then a family started
  in Shuttle from first card to last report.

## Left to the builder

The names and wording of the tools, the exact form of a report, file layout, how the chevron animates (with the existing
motion rules), and the order of work. A sensible order is: reader and thread lines, sidebar, tools, reports.
