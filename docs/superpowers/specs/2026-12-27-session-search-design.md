# Search inside conversations

Date: 2026-12-27. Issue: https://github.com/cpoteet/Shuttle/issues/5. Status: approved by Chris on 2026-12-27.
Mockup: `.superpowers/mockup/search.html` (layout A), not in git.

Marked **(my call)**: decided by the agent, not yet confirmed by Chris.

## Why

The sidebar field finds a session only by its title. Chris wants to find one by what was said in it, across all
conversations, for both agents.

## What it does

**The button.** The sidebar's search field goes. A magnifying glass sits at the right of the New session row, with the
tooltip "Search (⌘F)". It and ⌘F (menu: Search Sessions) open the search window. There is no other place to search, so
filtering the sidebar by title goes too.

**The window.** It floats over the main window, which dims behind it, with the cursor in its field.

- Results appear while typing.
- A result shows the session's title, date, folder and agent, then who said the matching text ("You", the agent, or
  the other session's name) and up to two lines of it. The words found are marked in gold.
- Each session appears once, with its best match.
- Up and down choose, Return or a click opens, Escape or a click outside closes. Keys never reach the thread or an
  approval card behind it.
- An empty field lists the most recent sessions. No match says `No session mentions "…"`.
- The bottom line has the number of sessions and the keys.
- **(my call)** Opened again, it still has the last search, selected, so typing replaces it. It is forgotten at quit.

**What is found.** Titles, and the text of the conversation:

- what the user wrote and what the agent replied;
- **(my call)** the rest the thread always shows as conversation: messages to and from other sessions (a sub-session's
  brief and its reports), the agent's questions and plans, and what a slash command such as `/review` or `/context`
  answered.

Not what the agent did: shell commands and their output, other tool calls, diffs, thinking, notices and subagents'
transcripts.

How it is matched:

- All words typed must be in the title, or in one message, in any order. A word matches from its start: "app" finds
  "approval", "roval" doesn't. Case and accents don't matter.
- **(my call)** Order: sessions whose title matches come first, then the others; newest
  first in both. At most 50.
- **(my call)** A session's best match is its most relevant message; of equals, the newest.
- **(my call)** It covers the sessions the sidebar lists: those in Shuttle's folders and under No folder, sub-sessions
  included. A session in a folder that was never added to Shuttle isn't found.

**Opening a result.** The session opens at the matching message, near the top of the view, with a gold outline that
fades after about 2 seconds. The thread doesn't follow a running reply until the reader goes to the end. The words
themselves aren't marked in the thread **(my call)**.

- A match in the title alone opens the session as a click in the sidebar does.
- With "Answers only", a matching reply may be hidden. Then the thread goes to the nearest row shown in the same turn.
- A match in a row that is folded, such as a long message from another session, goes to the row and leaves it folded.
- If the message is no longer in the thread, the session opens as usual.
- The same goes for the session that is open already: it moves to the message.

## Non-goals

- Finding text within the open thread, with next and previous (issue #6, still open; it will need its own shortcut).
- Filters for project, agent or date; a preview pane; finding projects or commands.
- Searching archived Codex threads.

**It fails if** Shuttle uses more memory or processor time while idle, or if a search misses text named under
"What is found" that the thread shows.

## Approaches

| | For | Against |
|---|---|---|
| **One index in Shuttle for both agents** (chosen by Chris) | Results while typing; both agents behave the same | A file of about 7 MB to keep current |
| Codex's `thread/search`, and an index for Claude only | Less to store | 0.7 to 0.9 s for most searches; it matches exact phrases, so "approval card" found nothing where "approval" found 36; two kinds of results |
| No index, search on Return | Simplest | About 8 s for each search |
| A preview beside the results (layout B) | More context | A wider window, short titles, a conversation to load at each step |

## What was measured

On this Mac, 2026-12-27, Claude Code 2.1.358 and Codex 0.180.0. A throwaway release build used Shuttle's own readers
(`AgentEngine.sessions` and `history`) and the system's SQLite 3.54.0 on Shuttle's six folders:

| | Claude | Codex |
|---|---|---|
| Sessions | 203 (1.7 GB of files) | 9 |
| Text of the conversations | 3.4 MB | 0.1 MB |
| Reading and indexing all, one at a time | 10.5 s | 0.5 s |
| The same, four at a time | 2.9 s | 0.4 s |
| One session, median and slowest | 23 ms, 0.43 s | 10 ms, 0.30 s |

- Only the user's messages and the agent's replies were indexed; questions, plans and messages between sessions add to
  that.
- The index is 6.9 MB. A search with two words takes 2 ms, a single letter 15 ms.
- The first fill peaked at 141 MB for the whole program, about 13 s of processor time over four cores.
- Codex as a whole is no obstacle: a script read all 346 of its unarchived threads in 3.5 s. Its server grew from 69 to
  about 510 MB while doing so, and Shuttle ends that server after 60 s without a call. Reading one compressed thread
  changed no file. Its `summary` view leaves out most replies, so the full view is needed.

## How it works

**Nothing runs in the background.** The index is brought up to date when the search window opens, and only then.
Shuttle at rest costs what it costs today.

1. The window opens and can be searched at once, with what the index already has. Titles always work, since they come
   from the sidebar's own list.
2. Sessions that are new, or whose `updatedAt` differs from the one indexed, are read again, whole, four at a time,
   newest first. One is dropped only when its agent has answered with a list that lacks it, never because a list
   hasn't arrived or failed.
3. Results fill in as sessions are read. The bottom line says "Reading 40 of 212 sessions…" meanwhile. An update never
   moves the selected result out from under the user.
4. Closing the window stops the reading after the sessions in hand. What was read is kept.

The first time takes about 3 seconds. Later it is only the sessions that changed.

**Known limits (my call).**

- A session that changes while the window is open is read again the next time it opens.
- After a rewind with no new message, `updatedAt` doesn't move, so the removed text can still be found until the next
  message. For the same reason a last local command's answer is found only once a message follows it.
- A session that hasn't been saved yet, such as a fork before its first message, is found by its title only.

**For the plan, from the code.** Text is stored under `ThreadItem.id`, not the raw event's id. Sessions are read by the
agent's id (`agentSessionID(of:)`), not Shuttle's. Codex gives `updatedAt` in whole seconds, so a session read in the
second it changed must be read again. A session listed under two projects shows once.

**Where things go.**

- The index belongs to ShuttleCore and knows no CLI: it reads through `AgentEngine.history(of:in:)`, so what it finds is
  what the thread shows, rewound messages left out. No engine needs a new method.
- It uses SQLite's full-text search (FTS5), which is part of macOS, so there is no third-party dependency.
- A row holds the text, the engine and session it is from, and the message's id in the thread, which is what opening a
  result scrolls to.
- The file is `search.sqlite` in the app's own Application Support folder, so Shuttle and Shuttle Dev have one each. It
  holds text from conversations, so only the user can read it, and it never leaves the Mac. It is a copy: one that is
  damaged or from another version is deleted and made again.
- Reading and searching stay off the main thread. A search that a newer one replaced shows nothing.

**When something fails.** A session that can't be read is found by its title and tried again at the next opening. If the
index can't be used at all, titles still work and the bottom line says "Searching titles only".

## What is removed

`SidebarSearchField`, `SidebarActions.focusSearch`, `Workspace.filtered`, the `isSearching` branches in the sidebar and
their tests. The implementation notes on the sidebar and `docs/superpowers/specs/2026-12-19-shuttle-design.md` (⌘F) are
brought up to date. The website's prototype and setup page still show the field; they change with the release, not
here.

## Checks

- Index: words in any order, starts of words, accents, one row per session, order, changed and removed sessions, an
  unreadable session, a damaged file, closing halfway.
- Both engines: a match's id is the id of an item in the loaded thread, for each kind of text, on recorded sessions.
- Window: keys, Escape, an approval card behind it, results that arrive while one is selected.
- Thread: opening at a message near the start, in the middle and at the end; in a short thread, in one over 400 rows,
  while a reply runs, and in each of the three densities.
- Cost on the real history: idle use the same as before, and the first fill about as measured above.
- `scripts/check-clis.sh`: no new request, field or file from a CLI is used, so no check is added. "Recent history" already
  reads saved sessions through the same calls. A row in both tables of `docs/updating.md` says so.

**Tried first, and it works:** jumping to a message in a thread over 400 rows, which is laid out lazily with guessed row
heights. On 2026-12-27 a throwaway copy landed on the exact row in threads of up to 4,000 rows. How is in the plan.

## Left to the builder

Exact sizes and spacing (from the mockup and `Corner`, `TypeSize`, `ActivityPalette`), the database's layout, how the
window is hosted, and how the thread is told where to open.
