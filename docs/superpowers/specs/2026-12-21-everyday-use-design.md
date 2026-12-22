# Shuttle: changes after first real use

Date: 2026-12-21
Status: approved by Chris 2026-12-21 (after one builder check)
Source: Chris's list of 13 changes, plus the model list question (14), and three reference screenshots
Builds on: `docs/superpowers/specs/2026-12-19-shuttle-design.md` (the v1 design)

## Intent

Chris has used Shuttle for real work and listed what gets in the way. Most items come down to three things: the thread should read like a conversation, the app should say what is really happening (the real default, the real model list, whether a step is moving), and starting to talk to an agent shouldn't require a project folder first.

The references Chris likes: Claude Code desktop's conversation view and task list, ChatGPT's inline plugin names, and Shuttle's own Background tasks section.

## Goals

The numbers are Chris's items.

| # | Chris's item | What changes |
|---|---|---|
| 1 | Long session lists | 3 newest per project, "Show more" adds 5 |
| 2 | Threads don't look like conversations | Sent messages become bubbles on the right; no "You" label |
| 3 | "Tasks" is more than tasks | The button says "Activity" |
| 4 | "Agent's default" says nothing | Settings show the value in effect |
| 5 | The other agent's usage shows | Only the open session's agent |
| 6 | Transcripts and file changes open in modals | They open in the right panel |
| 7 | The checklist gives no feedback and looks poor | New look, a moving indicator, an honest ending |
| 8 | A started session lists recent folders | It no longer does |
| 9 | Submenus need a click | They open on hover |
| 10 | Slash commands only work at the start | Skills work anywhere in a message, in color |
| 11 | The slash commands icon | A plain "/" |
| 12 | Every session needs a folder | A "No folder" section, where saving always asks first |
| 13 | Titles are the first words of the first message | Short summaries |
| 14 | New models are missing | Newest Claude Code release, a list that refreshes itself, a notice when an update is out |

## Non-goals

- Editing and resending a message, and forking a session. Both icons are in the conversation screenshot; both were v1 non-goals and stay that way.
- Moving a started session into a folder. Both CLIs file a session's history under the folder it started in.
- Shuttle running `brew upgrade` itself.
- Built-in commands (`/compact`, `/model`, `/clear` and the like) in the middle of a sentence. The CLIs only accept them as a whole message.
- An icon per plugin. Chris: "it's not the biggest deal, I just like that it shows that something's being pulled in."

## Anti-goals: it fails, even if it works, if...

- The checklist marks a step done that the agent didn't mark done.
- A no-folder session saves a file Chris asked for without asking where.
- A title or a model refresh ever delays a message or shows an error in the thread.
- Hover menus close while the pointer is on its way to the submenu.

## Constraints

Those of v1 and `CLAUDE.md` hold: no third-party dependencies, macOS 15+, Swift 6, and no CLI named in the interface or session core. Display settings never change what the agent sees. Every new use of a CLI gets its check and its row in `docs/updating.md` in the same change.

## Approaches

**Sessions without a folder (12).** Neither CLI can run without a folder, so Shuttle has to supply one.

1. *Enforced asking (Chris's pick).* The session starts in a mode where writing needs approval, and is also told to ask where to save. Costs one extra click per saved file.
2. *Instruction only.* Smoother, but in testing Codex saved the file without asking.

**Transcripts and file changes (6).**

1. *The right panel (Chris's pick).* The thread stays readable beside it. Costs thread width while it's open.
2. *Expanding inside the thread.* Nothing covers anything, but a long diff or transcript pushes the conversation out of view.

**Titles (13).**

1. *Ask the agent for a title (picked).* Claude Code has a request for this. Codex doesn't, so Shuttle asks a small model in a throwaway thread. Costs one small call per session.
2. *Trim the first message on the Mac.* Free, but it's still the first words, which is the complaint.

**Models (14).** `claude-code@latest` instead of Homebrew's stable `claude-code`, which was two versions behind and didn't have the new models. Chris picked this on 2026-12-21 and it is installed. The cost is less time between a release and Shuttle meeting it, which is what `scripts/check-clis.sh` is for. Hard-coding new models in Shuttle was rejected: the CLI has to support them anyway.

## The design

### Sidebar (1, 12, 13)

```
 New session
 Search

 ▾ No folder                    +
     Packing for Chicago
     Compare two routers
 ▾ Shuttle                      +
     Sidebar and thread redesign
   ● Codex approval bug
     Usage panel polish
     Show more
 ▸ Siolon
```

**Length.** Each section shows its 3 most recent sessions. "Show more" adds 5 at a time. Once a section is expanded past 3, "Show fewer" returns it to 3. Sessions that are working or waiting for an answer, and the selected one, always show, in their normal date position, even if that makes more than 3. Searching shows every match. How far a section was expanded isn't remembered between launches.

**No folder.** This section is always first, with the same + button projects have. It can't be removed. New session (⌘N) keeps its rule of using the selected session's section, so it stays in No folder when a no-folder session is selected. Where it would have opened a folder panel because it couldn't pick a project, it now starts a no-folder session.

**Titles.** A new session gets a short summary as its title:

- It's requested once, when the agent starts its first reply. If that fails, it's tried once more when the reply ends. After that the first words stay, as today, with no error.
- Until it arrives, the sidebar shows the first words.
- A name Chris typed always wins, and no title is requested for that session. None is requested either when Claude Code already saved a title of its own, which it sometimes does.
- A session from before this change gets a title the next time a message is sent in it.
- Claude: the `generate_session_title` request, saved by Claude Code itself.
- Codex: one low-effort call to a small model in a throwaway read-only thread that is never saved, then `thread/name/set`. The name also shows in Codex's own app. The call sees only the first message.

### Thread (2)

- A sent message is a rounded grey bubble on the right, at most 80% of the column, with its text left-aligned. No "You" label. The bubble's grey works in light and dark.
- The agent's reply stays plain, full-width text.
- Attachments sit above the bubble, right-aligned.
- Under the bubble, right-aligned: "Queued" while it waits. On hover, the time it was sent and a copy button. The space for them is always there, so nothing moves. If the saved history has no time, only copy shows.
- VoiceOver still announces the message as Chris's.

### Right panel (3, 5, 6)

- The toolbar button says "Activity" and keeps its running count.
- Usage shows only the open session's agent.
- A subagent transcript, a task's output, or a file's changes opens in the same right-hand panel, in place of Activity and wider: half the space beside the sidebar, between 420 and 720 points. When the window is too narrow to leave the thread its minimum width, the panel covers the thread, as Activity does today.
- Its header has Back, the title, and Close. Back goes one step: from a file opened inside a transcript to the transcript, then to Activity if that was open, otherwise it closes. Escape does the same as Back, once any open menu or list is closed. If an approval is waiting, the first Escape only goes back in the panel; Escape denies the approval only when no detail is open, because denying stops the agent's work. Opening something else from the thread replaces what's there.
- Switching sessions closes the detail view.
- These stay as they are: the full-size image viewer, renaming, and the confirmations for delete and undo. They're short, and the last two need an answer before anything else happens.

### Checklist (7)

```
 Checklist                    2 of 5
  ✓  Read the current sidebar code
  ✓  List the open questions
  ◐  Checking how titles are saved
  ◌  Write the design
  ◌  Review it
```

- Laid out like Claude Code's list: one roomy row per step, regular weight, no numbers. Sizes, colors and spinner match Background tasks.
- Not started: dashed circle, dimmed text. In progress: a small turning ring, full-strength text. Done: a checkmark, dimmed text. The section header shows "2 of 5".
- The ring turns only while the agent or one of its background tasks is running. With Reduce Motion on, it's still.
- When everything has stopped and steps are still open, the ring becomes a plain still circle and a line under the list says "3 steps not updated". This isn't a rare case: in one of Chris's research sessions the agent created two steps and never touched them again. Shuttle showed exactly what it was told, which looked broken.

### Menus (8, 9, 11)

- Every row that opens a submenu opens it on hover, in the + menu and the model picker. Clicking still works. Up and down arrows move through rows, right opens, left closes.
- Moving diagonally toward an open submenu doesn't close it. Resting on another row does.
- The slash commands row uses a plain "/" drawn at the weight and size of the other icons.
- After a session's first message, its folder menu has no recent folders. Change folder… stays, and starts a new session in the chosen folder, as now. Before the first message, recent folders stay.

### Slash commands anywhere (10)

- Typing "/" at the start of the message or after a space or line break opens the command list at the cursor. At the start it lists everything, as now. Later in the text it lists skills and plugin commands only.
- Picking one replaces only what was typed after the "/", and leaves the rest alone. Escape closes the list and it stays closed for that word. Something like `/Users/chris` matches nothing, so the list goes away.
- The + menu's list inserts skills and plugin commands at the cursor. Other commands still go to the front.
- Known skill and plugin names appear in the accent color in the message box and in the sent bubble. Only the color changes; the text sent is what Chris typed.
- A message can hold several skills. Codex needs each one named separately in what Shuttle sends; Claude takes the text as is. After a relaunch, a Codex message still shows the `/name` Chris typed.

### No-folder sessions (12)

Chris can open one, type and send, and never hear about a folder. The agent asks where only when it's about to save something. Some commands also need a click.

- They run in one folder Shuttle owns, inside its Application Support folder. It isn't a recent folder, and nothing is saved there unless Chris allows it on a card.
- The folder chip says "No folder". Before the first message, its menu can pick a folder or a recent one, which moves the unsent session there. Any unsent session's menu also offers "No folder".
- After the first message the menu has two rows: "Insert folder path…", which opens a folder panel and puts the chosen path in the message box, and "Change folder…", as above. The rows about showing, copying and adding folders are gone.
- **Asking is enforced.** The session ignores the default permission mode in Settings and offers only modes that ask or don't write: Manual and Plan for Claude, Read only and Plan for Codex. The agent is also told that there's no project folder and to ask where before creating a file.
- Searching the web and opening web pages never ask. Without that exception, Claude asked before every search in a simple research question.
- Everything else that would normally ask in these modes shows a card, with Allow and Deny: saves, most commands, and permission requests. None of them offers "Allow for this session" or a switch to a looser mode, because one click could let later saves through unasked.
- Cards for file changes and commands also have "Choose another folder…". It tells the agent to save there instead, and the agent asks again with the new path.
- A file change shows its full path. A command shows the command and the agent's reason, because Shuttle can't reliably tell where a command writes. Codex usually saves this way: in testing its requests all came as commands.
- If a file change points into Shuttle's own folder, the card says "No folder chosen yet" and puts "Choose a folder…" first. Allow is still there, for an agent's harmless working files.
- The forced mode belongs to No folder and is never copied. A session that moves to a real folder, or a new one started from it with "Change folder…", gets the mode from Settings, like any new session there. One that moves into No folder gets the asking mode, whatever it had.
- Extra folders don't exist here. "Add folder" in the + menu, and dropping or pasting a folder, put its path in the message box instead. `/add-dir` isn't listed, and typing it says it isn't available without a folder.

What testing showed on 2026-12-21, with the setups at the end of this document:

| Test | Claude | Codex |
|---|---|---|
| A research question using the web | No cards (Opus) | No cards (Astra) |
| "Save it as a file", no place given | Didn't write; Opus asked where, Haiku only showed the list (Haiku, Opus) | Asked where (Luna, Astra) |
| Then given a folder | Card, then saved there (Haiku, Opus) | Card, then saved there (Luna, Astra) |
| The same, after closing and reopening the session | Same result (Haiku, Opus) | Not tested |
| Save refused, another folder named | Second card, then saved there (Haiku, Opus) | Second card, then saved there (Astra) |

Two things don't work and shouldn't be tried again:

- Codex told only to ask where. Once given a folder, it refused to write because the session is read-only. It has to be told to request approval.
- Sending Claude a Deny note as bare text, which is what Shuttle does today. Haiku couldn't tell that Chris wrote it and kept to the original path. Introduced as the user's words, it was followed every time. So every note Chris types on a Claude approval card will be sent that way, in all sessions.

Each result is one or two runs, and the research question used web search only, not opening a page. The live checks repeat them, and Codex after reopening is checked before the feature is built on it.

### Settings (4)

- Each unset choice names the value in effect: "Opus 5.6 (Claude's current default)", "Medium (Claude's current default)". Same for speed and permission mode, and for Codex.
- It's still "not set": if the CLI's own setting changes, Shuttle follows and shows the new value.
- The values are read in the home folder, so they're the general ones. A line under the group says a project's own settings can differ.
- They come from the value the CLI says it will use, not from its settings file. On this Mac the file says effort `high`, while Claude Code reports `medium` for Opus 5.6. That's also why the label doesn't say "from your settings".
- While loading, or if a CLI can't be asked, the choice reads "Set by Claude" with no value.

### Models and updates (14)

- Shuttle rereads each agent's models when it launches, when its CLI's version changes, and when Chris returns to the app after an hour or more. The version is checked whenever Shuttle comes to the front. No relaunch needed.
- After a CLI update, sessions that are idle restart on the new version with their next message. Sessions that are working finish first.
- At most every 6 hours, Shuttle asks Homebrew's public site for the latest version of each installed CLI. The request carries nothing about Chris or the Mac. If there's a newer one, the bottom of the sidebar and Settings say "Claude Code 2.1.355 is available" with a button that copies the upgrade command. No connection means no notice.
- The message for a missing Claude Code names `claude-code@latest`, and `docs/updating.md` describes that cask.
- A new model can still arrive a little after its announcement: Claude Code has to ship it, then Homebrew has to pick up that version.

Chris's Claude setting is `opus`, not a fixed version, so new sessions already moved to Opus 5.6 with the update.

## What this reverses in the v1 design

- "'You' label over plain user text (no bubbles)": now bubbles.
- The folder menu's recent folders: now only before the first message.
- Every session belongs to a project folder Chris added: now there's also No folder.
- Plan 8's move to the stable `claude-code` cask: now `claude-code@latest`. Shuttle still uses only Homebrew's copies.

## Testing

- Package tests for the rules: which sessions show, when a title is requested, checklist states, where a "/" opens the list, what each folder menu holds, which modes and choices a no-folder session offers and which mode it gets when it moves, what Escape does with a panel and an approval both open, the panel's Back order, when models are reread.
- New free checks: the resolved defaults and the title request's existence in both CLIs.
- New live checks: a title for each agent, two skills inside one message, and for each agent in No folder: a web question without cards, then the ask, choose a folder, save sequence, also after reopening.
- By eye, in light and dark: bubbles, checklist, panel at narrow and wide window sizes, hover menus.

## Order of work

Each step leaves the app working.

1. Small fixes: 3, 5, 8, 11, and the `claude-code@latest` wording.
2. Settings values and model refresh: 4, 14.
3. Thread bubbles and checklist: 2, 7.
4. The right panel: 6.
5. Hover menus, then slash commands anywhere: 9, 10.
6. Sidebar length and titles: 1, 13.
7. No folder: 12. Last, because it touches the sidebar, folder menu, approvals and both engines.

## Left to the builder

Exact spacing, greys and hover delays; how the owned folder is represented in saved state, as long as existing state still loads; which small Codex model writes titles, chosen from the installed list with a fallback; the wording of the no-folder instruction, starting from the tested versions; type and file names.

## Calls made after the builder check

A fresh reviewer raised five points on 2026-12-21. All were settled here rather than asked:

1. Commands and permission requests follow the no-folder rules too, not only file changes.
2. The tested setups are written down below.
3. The asking mode never follows a session into a real folder.
4. Escape closes the panel before it can deny an approval.
5. Adding a folder to a no-folder session inserts its path as text.

## Tested no-folder setups

Run with every `CLAUDE*`, `ANTHROPIC*`, `MCP_*`, `CODEX_*` and `OPENAI_*` variable unset, as Shuttle's own checks are. (The Codex save tests ran before that was done.) An earlier round inside a Claude Code session gave misleading results, because Claude had a temporary folder there it could write to without asking.

Claude Code 2.1.354, at every launch, including when a session is reopened: `--permission-mode manual`, `--settings '{"permissions":{"allow":["WebSearch","WebFetch"]}}'`, `--permission-prompt-tool stdio`, and `--append-system-prompt` with:

> This conversation has no project folder. Before you create or change any file, ask the user where to save it and wait for the answer; then use the absolute path they give. Do not save files the user asked for in the current directory or in a temporary or scratch directory.

Codex 0.179.0, in `thread/start`: `sandbox: read-only`, `approvalPolicy: on-request`, `approvalsReviewer: user`, and `developerInstructions` with:

> This conversation has no project folder. Before you create or change any file, ask the user where to save it and wait for the answer; never pick a place yourself. The sandbox starts read-only. Once the user has given a folder, write there by requesting escalated permissions for that command or edit, so the user can approve it. Do not refuse because the sandbox is read-only.

Its requests arrived as `item/commandExecution/requestApproval`.

The Deny note that worked began: "The user doesn't want to proceed with this tool use. The tool use was rejected (eg. if it was a file edit, the new_string was NOT written to the file). To tell you how to proceed, the user said:", then the note on its own line.
