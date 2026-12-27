# Fork a session, and edit an earlier message

Date: 2026-12-27. Issue: https://github.com/cpoteet/Shuttle/issues/4. Agreed with Chris in conversation; he asked for
the doc and the build in one go.

## Why

A reply often goes wrong because of how the question was put. Today the only way on is to pile corrections on top. Two
things are missing: fixing the question, and trying another direction without losing this one.

## What it does

**Fork** keeps the session and carries on in a copy.

| Where | What the new session has |
|---|---|
| Under a reply | Everything up to and including that reply; an empty message box |
| Under your message | Everything before that message; its text and attachments wait in the message box, unsent |
| Right-click a session in the sidebar | The whole conversation. While a reply runs: everything before the message it answers, which waits in the message box |

- The original stays as it was and is never interrupted, also while it works.
- The fork goes under the original in the sidebar, is selected, and has the original's name until its own first message
  has a reply; then it is named after that message.
- Where the copied part ends the thread says "Forked from <original>", with a link.
- Files are never touched: both sessions work in the same folder.

**Edit** replaces a message of yours, and everything after it, in the same session.

- A pencil under the message opens it for editing in its own place. What is typed in the message box stays there.
- What comes after is dimmed. Nothing is lost until Send. Escape or Cancel closes the edit. Return sends, Shift-Return
  makes a new line, as in the message box. Attachments stay and can be removed.
- The edit says how much goes: "Replaces 3 later messages".
- When the agent changed files since that message, a box above Send offers "Also undo changes to 4 files". It is off;
  files stay unless it is ticked. It restores what Undo restores, so not what a command changed.
- With it ticked, files that changed after the agent's last edit are named before a file or a message goes back, and Send
  asks once more. A running reply is stopped by then. So it does when Shuttle can't tell, after a session was reopened.
- While a reply runs, the edit can be written, and Send stops the reply first. Background tasks go on, and the edit
  says so.
- If something fails, the edit stays open and says why, and the thread shows what the agent still knows. A step that is
  done stays done: files already put back stay so.

**Icons**, all on hover only. Your message: time, fork, edit, copy. A reply, wherever the pointer is on it: copy, which
takes the reply's last text, and fork. A message sent while a reply was running has only copy: it is in the middle of a reply, and Codex can go back
only to where one begins.

## Non-goals

- A "go back" icon: that is an edit that hasn't been sent.
- Any change to Side chat, "Continue as its own session" included.
- Bringing removed messages back. Both agents keep them on disk; neither offers them again.
- Slash command completion in the edit. A command Shuttle runs itself belongs in the message box, and the edit says so.
- Editing a Claude message from before a compaction once the session was reopened: Claude no longer loads it. The edit
  says so, with nothing lost, and a fork from there works.

## Approaches

1. **Decide at Send:** one pencil, with Send and Send as new session. Turned down by Chris: forking is an act of its own.
2. **Four icons under each message**, as in the Claude desktop app. The circular arrow adds nothing the pencil doesn't do.
3. **Fork and edit as two actions, fork from a message or a reply.** Chosen.

Forks go under the original (Chris, from the desktop app), not beside it. Shuttle already shows forks made there so.

## What the agents do

Tested 2026-12-27 on Claude Code 2.1.358 and Codex 0.180.0 with code words.

| | Claude | Codex |
|---|---|---|
| Fork | `--resume <id> --fork-session --resume-session-at <line>`; also while the original answers, and to before a compaction. The line may be of any kind | `thread/fork` with `lastTurnId`, also while a reply runs |
| A fork's title | The original's, and asking for another gives the same one, so the fork gets its message's first line | The original's, but another can be set |
| Go back | `rewind_conversation` takes the latest message only, else `stale_target`. A message sent mid-reply and a reply the agent began by itself don't count as later ones. Step by step it reaches any message, the first included, also after reopening and past a compaction | `thread/revert` with `beforeTurnId`, in one step |
| While a reply runs | Refused (`turn_running`), and for about half a second after | Taken, and it cuts the reply off |
| Background tasks | Go on, and report into the conversation as it then is | Not tested |

A cut is always "before this message of the user's", since that is the one id both agents and Shuttle share. A fork from
a reply is a fork before the next message that began a reply, or of everything when there is none.

## Order of an edit

Stop the reply, then files, then the conversation, then the new message. Files come first because Claude has no
checkpoint left for a message it has gone back past.
