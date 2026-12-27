# Shuttle: design

Date: 2026-12-19
Status: approved by Chris 2026-12-19 (after one builder check on Fable)
Mockup: https://claude.ai/artifact/KrqmjNF3zfkhRbWo3c8GBV (four screens: main window, + menu, model picker, folder menu)
Starting material: the personal Clarc fork at `~/Documents/Claude/Clarc` (itself from `ttnear/Clarc`, Apache 2.0)

## Intent

Chris wants his own native Mac app for working with coding agents. He likes how the Claude desktop app handles a few things (the + menu, the model picker, the folder menu, the background tasks view) and wants a calm, modern window built around the task in front of him. His Clarc fork got part of the way there, but it carries a lot of upstream features he doesn't use, and its engine can't show background work. He no longer cares about pulling upstream Clarc updates, so this is a new app that borrows Clarc's good parts.

The name is **Shuttle**: the part of a loom that carries thread back and forth. Sessions are threads, and the app carries work between Chris, Claude Code and Codex.

## Goals

1. One window: a project and session sidebar, a narrow reading thread, a message box, and an Activity panel on the right. Match the mockup.
2. **Background tasks** (first section of the Activity panel). Every background command and subagent appears while it runs and after it finishes, with elapsed time, its latest activity or output, a stop control, and a link to the full transcript or output.
2a. **Usage** (second section of the Activity panel). Plan usage limits, as Clarc's status bar had and as the Claude desktop app now shows: the 5-hour limit and the weekly limit, each with a percentage, a thin bar and when it resets ("Resets at 1:00 PM", "Resets Dec 25, 10:00 AM"). Below them, **This session**: Tokens (all tokens the session used, shortened like `16.6M`), Cache hit (share of input tokens read from cache), Active (time spent in turns, not wall-clock), and Lines (`+497 −30`, the same counts the changed-files cards add up to). Sections collapse.
3. **The + menu** next to the message box: Add files or photos (⌘U), Add folder, Slash commands, and a Permission mode submenu that describes each mode.
4. **The model picker** below the message box: the current Claude models (Opus 5.5 as default, Fable 5.2, Sonnet 5.5, Haiku 5.5) and the Codex models in their own group (read from Codex's `model/list`, so it stays current; on 2026-12-19 Codex offered GPT-6.3 Astra, GPT-6.2 Sol, GPT-6.1 Terra and GPT-6 Luna, with older ones in a submenu), number keys 1–9 while it's open, an Effort submenu, a "More models" submenu for older or extra models, and a Fast mode switch.
5. **The folder menu** on the folder chip below the message box: the path, Show in Finder, Copy path, Open in Terminal (the macOS Terminal app), Change folder…, Add another folder…, and recent folders.
6. Keep from the Clarc fork: the project/session sidebar with search, the context meter with its full breakdown popover, thread density ("Show tool activity", default Summary), the folded work summary per turn, edit diffs, attachments with auto-preview (attach by + menu, paste or drag; sent images show as thumbnails in the thread and open full size on click), slash-command autocomplete, agent questions (AskUserQuestion), and permission approval prompts. Questions, permission prompts and plan approval look like the mockup and work like the Claude Code desktop app's, including a free-text "Other" answer and approving or rejecting a plan with feedback (Chris, 2026-12-19).
6a. **Changed files card.** Under each reply that edited files: one row per file with its name and lines added and removed (`+214 −38`); clicking a row opens that file's diff. An **Undo** button restores the files to how they were before that reply. If a file has changed since (by Chris or a later reply), Undo says which and asks before overwriting. Shown in every density setting. Files that commands changed are listed too, with a terminal icon, and Undo leaves them alone; of more than four files the card shows three and "Show N more" (December 2026).
7. **Settings is one page** with two groups:
   - Messages: default model, speed (fast mode), default permission mode and default effort (each for Claude and Codex), Show tool activity, Auto-preview attachments (URLs, file paths, images, long text).
   - Notifications: notify when a reply finishes, and when a background task finishes or needs approval.
8. **Agents are pluggable.** Claude Code and Codex ship in v1. Adding another agent CLI later (Gemini CLI, say) means writing one new engine module, not changing the thread, sidebar, tasks panel or settings.

## Non-goals (v1)

- Any agent besides Claude Code and Codex. The architecture leaves room (goal 8); none is built.
- Theme choice, font size, interface size, panel layout setting.
- Turning slash commands on or off. Every command the CLI offers is always available.
- Shortcuts (saved prompt buttons) and their manager.
- A plugins screen. Plugins are managed with `claude plugin enable/disable`; a new session picks up the change.
- GitHub sign-in, SSH key management, repo cloning, the GitHub button.
- A built-in terminal, file tree, file preview, notes panel, user guide, auto-updater (Sparkle), onboarding flow.
- Per-project windows or project tabs.
- Edit-and-resend and fork-from-here on earlier messages (Clarc has both). Candidates for after v1.
- Mixed Claude-and-Codex sessions.
- Importing Clarc's own app data. Sessions still appear because Shuttle reads the CLIs' own session history.
- Publishing to GitHub or distributing to others. A local git repo only, until Chris asks.

## Anti-goals: it fails, even if it works, if...

- The tasks panel misses work, or shows a task as running after it ended. A wrong panel is worse than none.
- Background work dies or its follow-up reply is lost because the app ended the turn early. That is the exact bug Shuttle exists to fix.
- The window looks busy: controls crammed into the message box, toolbars of icon buttons, settings nobody uses.
- Adding a third agent would mean editing the thread, sidebar or tasks code.
- The app quietly changes what the agent sees. Display settings stay display-only.

## Constraints

- macOS 15+, Swift and SwiftUI, one Xcode app target plus local Swift packages (same shape as Clarc). Swift 6 language mode for new code.
- Identity: bundle ID `com.siolon.Shuttle`, team `NRCW9A2622`, Developer ID signing, set in an xcconfig as the Clarc fork does.
- Folder: `~/Documents/Claude/Shuttle` (nothing there today). New git repo, branch `main`.
- License: code copied from Clarc is Apache 2.0. Keep Clarc's `LICENSE`, add a `NOTICE` that credits Clarc, and keep its copyright headers on copied files.
- No runtime dependencies beyond Apple frameworks. Sparkle is not linked.
- The CLIs are found the way Clarc finds them (login-shell `PATH`, `whence -p claude` / `codex`).
- Chris's working rules: work on `main`, never commit unless he asks, run a Codex review before any commit, end replies that changed files with a "What changed" list (`~/.claude/CLAUDE.md`).

## Approaches considered

- **A. Keep evolving the fork under its upstream rules.** Rejected: those rules exist to keep upstream merges easy, which no longer matters, and they forbid the engine rewrite that background tasks need.
- **B. Hard fork in place:** drop upstream tracking and rework the Clarc repo freely. Keeps everything, but the core rewrite would happen inside a 31,000-line codebase (a 3,400-line `AppState`) full of features Chris doesn't want.
- **C. New repo, carry over the good parts: CHOSEN.** Write a new session-shaped core with pluggable engines, and port Clarc's display pieces (markdown, diffs, syntax highlighting, work summary, context breakdown, session history reader, Codex protocol code). Recommended on 2026-12-19; Chris went ahead with it.

## Why the core is new (evidence)

Clarc starts one CLI process per message and closes its input as soon as the first `result` event arrives (`ClaudeService.closeStdin`, called from `AppState.processStream`'s `.result` case). Everything after that is skipped or dropped. A capture on 2026-12-19 (Claude Code 2.1.352, the same flags Clarc uses, a prompt that started a background command) showed the CLI keeps going after the first `result`:

```
system task_started            {task_id, tool_use_id, description, is_backgrounded: true, task_type}
system background_tasks_changed {tasks: [{task_id, task_type: "local_bash", description, start_time}]}
result success                 <- Clarc stops listening here
system task_updated            {task_id, patch: {status: "completed", end_time}}
system task_notification       {task_id, status: "completed", output_file}
system background_tasks_changed {tasks: []}
system init                    <- the CLI starts a follow-up turn on its own
assistant "The background command finished…"
result success
```

The same happened with input closed immediately: the CLI finishes background work before it exits. Clarc's decoder also keeps only `subtype`, `session_id` and `model` from system events, so even if it listened, the task details would be gone. Shuttle's core must treat a session, not a turn, as the unit that stays alive.

## Architecture

### Layers

1. **Engines** (one module per agent): each turns an agent CLI's protocol into Shuttle's common events and accepts Shuttle's commands. v1: `ClaudeEngine`, `CodexEngine`.
2. **Session core** (agent-neutral): one live session object per open conversation. Holds the message list, live turn, task list, pending approvals and questions, context reading and settings. It knows nothing about any CLI's wire format.
3. **Interface** (SwiftUI): sidebar, thread, message box, menus, tasks panel, settings. Reads the session core only.

The test for goal 8: a new engine module plus one line registering it is all a third agent needs. If the interface or session core has to change, a capability is missing from the engine contract below.

### The engine contract

Each engine declares what it can do, so the interface hides what an agent doesn't support instead of special-casing names:

- **Identity:** id, display name ("Claude", "OpenAI"), the CLI it runs, how to find it, installed or not, and version.
- **Models:** a list of model groups (current models, "more models"), each model with display name, id, whether it's the default, which effort levels it accepts, and whether it supports fast mode.
- **Capabilities:** permission modes it supports (with name and one-line description each), background tasks yes/no, stop a task yes/no, context breakdown yes/no, mid-session model change yes/no, attachments (images, files) yes/no.
- **Lifecycle:** start a new session in a folder (with model, effort, fast, permission mode), resume an existing one by id, send a user message (text plus attachments), interrupt the current turn, stop a background task, change model / effort / permission mode, undo one turn's file changes, end the session.
- **Answers:** approve or deny a permission request (once, or always for the session), answer an agent question.
- **History:** list past sessions for a folder and load a past session's messages, read from the CLI's own session files.
- **Events out** (one async stream per session): session started (with id), assistant text and thinking deltas, tool call started, tool result, turn finished (with usage, cost, duration, context percentage), task started, task updated, task finished (completed, failed or stopped, with output location), plan usage limits updated, permission request, agent question, model or mode changed, error, process ended.
- **Plan usage:** whether the agent reports plan limits, and its limit windows (name, percent used, reset time). Usage is per account, not per session, so the session core keeps one latest reading per engine, app-wide.

Events carry stable ids (message, tool call, task) so the session core can update rows in place.

### ClaudeEngine

- **One long-lived CLI process per open session:** `claude -p --input-format stream-json --output-format stream-json --verbose --include-partial-messages` plus `--session-id`/`--resume`, `--model`, `--effort`, `--permission-mode`. Each user message is written to stdin as one JSON line. Stdin stays open after `result`; a `result` ends a turn, not the session. The process ends when the session is closed, the app quits, or after a long idle period with no running tasks (builder picks the timeout; resuming later uses `--resume`).
- **Background tasks:** decode the `task_started`, `task_updated`, `task_notification` and `background_tasks_changed` system events with all their fields, and treat any assistant output after a `result` (the follow-up turn the CLI starts itself) as a new turn in the same session. The capture above is the first decoding fixture. Before building the panel, capture a subagent run (Agent tool in the background) and a failed and a stopped command, and save them as fixtures too.
- **Permissions:** Clarc used a local HTTP server that the CLI calls through a `PreToolUse` hook. The current CLI also offers `--permission-prompts host`, which sends permission prompts to the program driving it, over the same stdin/stdout stream. Prefer that if a short spike shows it works for approve, deny and "always allow"; otherwise port Clarc's `PermissionServer`. Builder's call after the spike; record which and why.
- **Mid-session changes** (model, effort, permission mode, stop a task, interrupt): use the CLI's control messages on stdin if the spike shows them; otherwise end the process and `--resume` with new flags between turns, and only offer "stop a task" if a control message exists. Builder's call after the spike.
- **Undo a turn's file changes:** the CLI has file checkpointing built in (the 2.1.352 binary contains `fileCheckpointingEnabled` and `rewindFiles`, which the Agent SDK exposes as rewinding files to a user message). Spike it alongside permissions. If it works over the stream, use it. If not, Shuttle keeps its own copy of each file the first time a turn is about to edit it (it sees the Edit or Write tool call before it runs when it answers permission prompts; in modes that skip prompts, from the tool-call event) and restores from that. Builder's call after the spike; record which.
- **Context meter:** port Clarc's `/context` breakdown (`ContextBreakdown`, `ContextBreakdownStore`, the popover). Clarc runs a separate `claude -p /context --resume <id>`; keep that unless the live process can answer it.
- **Plan usage:** the CLI already reports it in the stream. The 2026-12-19 capture has a `rate_limit_event` whose `rate_limit_info.unifiedWindows` holds `five_hour` and `seven_day`, each with `utilization` (a 0–1 fraction: 0.05 is 5%), `resetsAt` (Unix seconds) and `status`. Use that as the source while any Claude session is live, and save the last reading so the panel has numbers at launch (marked with when it was read). Clarc instead read the CLI's OAuth token and called Anthropic's usage endpoint, refreshing the token itself (`RateLimitService`). Don't port the token refresh: two programs rotating one refresh token can sign the CLI out. A read-only fetch with an unexpired token, for when no session has run yet, is the builder's call.
- **Models:** a bundled list (the four in goal 4, plus older ones under "More models"), easy to edit in one file. The CLI is the authority if it can report models; builder checks.

### CodexEngine

- Port Clarc's `codex app-server` JSON-RPC code (`CodexService`), but keep one connection open per session instead of one per turn: `initialize`, then `thread/start` or `thread/resume`, then a `turn/start` per message on the same connection.
- Models from `model/list`. Effort and permission modes as Clarc maps them today.
- Context meter: Clarc hid it for Codex. The app-server sends `thread/tokenUsage/updated` with token totals and `modelContextWindow`, so Codex sessions show the meter too: the percentage from those numbers, and a popover with the totals (no category breakdown, which only Claude's `/context` gives).
- History is new work, not a port: Clarc kept Codex sessions in its own app data. Codex 0.179.0's app-server has `thread/list` (filterable by `cwd`) and `thread/read`; use those.
- Approvals through the app-server's request messages (Clarc's `CodexRequestView` already renders them).
- Background tasks: show them if the app-server reports them; if it doesn't, Codex sessions declare "background tasks: no" and the panel says the agent doesn't report them. Builder checks what the app-server sends.
- Undo: use the app-server's own undo if it has one; otherwise the same Shuttle-side file copies as Claude's fallback. Builder checks.
- Plan usage: if the app-server reports ChatGPT plan limits, show them in the Usage section under an "OpenAI" heading; if not, Codex declares "plan usage: no". Builder checks.

### Session core

- **Projects** are folders Chris adds. Each lists its sessions from both engines' history, newest first, merged with Shuttle's own small metadata (title overrides, last opened) in `~/Library/Application Support/Shuttle/`.
- **A session** has an engine, a folder (plus extra folders), model, effort, fast mode, permission mode, messages, the live turn, tasks, pending approvals and questions, and the context reading. Its live engine connection is separate from its UI, so switching sessions never stops work, and a session that's still running or has running tasks shows a dot in the sidebar.
- **Tasks** are keyed by task id with: kind (command, subagent, other), description, start and end time, status (running, completed, failed, stopped), latest activity line, output location or transcript. The panel lists background commands and all subagents, including ones that run inside a turn without being backgrounded (those arrive as Agent tool calls, not task events, so the task list has two sources). *(Builder-check call.)*
- **Session stats** for "This session": add up each finished turn's token usage (Claude's `result` event carries input, output, cache-creation and cache-read tokens and the turn's duration; Clarc already sums these in `SessionStreamState`; Codex's `thread/tokenUsage/updated` carries totals, and the builder checks it includes cached input) and the changed-files line counts. Tokens = all four token kinds together; Cache hit = cache-read ÷ (input + cache-creation + cache-read); Active = the sum of turn durations. Saved with the task list so they survive relaunch. For a session opened from history, rebuild them from the CLI's session file where it records usage; otherwise show "—" rather than a wrong number.
- **Task list lifetime:** Shuttle saves each session's task list in its own metadata, so it survives an idle shutdown and a relaunch. Sessions from before Shuttle show an empty list. *(Builder-check call.)*
- **Quitting with work running:** if any session has a running turn or task, quitting asks first ("2 tasks still running. Quit and stop them?"). Quitting anyway stops them. The idle shutdown never fires while a turn or task is running. Letting the CLI finish unattended after quit is not in v1. *(Builder-check call.)*
- **Folders:** a session's main folder is fixed once it has messages, because Claude Code files sessions under their folder. "Change folder…" before the first message just switches; after that it starts a new session in the chosen folder. A folder that isn't a project yet becomes one in the sidebar. "Add folder" in the + menu and "Add another folder…" in the folder menu are the same action: give the agent access to an extra folder (`--add-dir` for Claude; Codex's equivalent if it has one). On a live Claude session that means ending the process and resuming with the new flag between turns, unless the spike finds a control message for it. *(Builder-check call.)*
- **Switching models within an agent** (Opus 5.5 to Fable 5.2, Astra to Sol) happens in place: the same session and history continue, and the next turn uses the new model. The same goes for effort and fast mode. If a turn is running, the change applies from the next turn. Claude: a control message if the spike finds one, otherwise end the process and `--resume` with the new `--model` between turns. Codex: `turn/start` takes a model per turn.
- **One agent per session.** A new, empty session's picker lists both agents' models, and the first message fixes the agent. After that the picker shows only that agent's models. Chris doesn't switch between Claude and OpenAI mid-conversation (2026-12-19). Clarc's "mixed" sessions (replaying history to the other agent) are not carried over.
- **Sending while it's working:** the message box stays usable during a turn. A message sent mid-turn goes to the live process if the engine accepts it (Claude reads stdin as it goes; Codex can steer a running turn), otherwise it queues and goes when the turn ends. Engine capability: "accepts input mid-turn". *(Call made for Chris.)* A message that waits behind a command has a **Send now** button, which moves the command to the background and doesn't stop it (December 2026).
- **Deleting a session** removes it from the sidebar and deletes its CLI history file, after a confirmation. Renaming uses Shuttle's title overrides. *(Call made for Chris.)*
- **Text streaming** is buffered (Clarc flushes every 50 ms) so SwiftUI doesn't redraw on every token.
- **Notifications** use `UserNotifications` when the app isn't frontmost: reply finished, background task finished or failed, approval or question waiting.

## Interface

Follow the mockup. Details that matter:

- **Window:** sidebar 256 pt, thread column max about 680 pt centered, Activity panel 312 pt and toggled from a button in the title bar that shows the running-task count.
- **Activity panel:** two collapsible sections. Background tasks: Running (cards) then Finished (rows). Usage: "Plan usage limits" with the plan name if known, then one row per limit window (name, percent, thin bar, reset time), grouped by agent when both report usage, then "This session" (Tokens, Cache hit, Active, Lines) as label-and-value rows. Numbers older than a few minutes show when they were read. Title bar shows the session title with the project name beside it.
- **Sidebar:** New session (⌘N), a search button (⌘F, see `2026-12-27-session-search-design.md`), projects that expand to show sessions with relative times, a dot on running sessions, Settings at the bottom.
- **Thread:** "You" label over plain user text (no bubbles). Every reply stays visible; each stretch of tool work between them folds into one line ("Worked 4m 12s · Edited 3 files +214 −38 · 6 commands · 2 subagents") that expands, per the density setting. Running tasks appear as small chips in the reply that started them.
- **Message box:** only +, the text field and Send live inside it. Below it, left: the folder chip (opens the folder menu) and the current permission mode. Right: the context meter and the model chip ("Opus 5.5 · High", "· Fast" when on).
- **Menus:** native-feeling popovers as in the mockup. Permission modes show a one-line description each; the current one has a check. Model picker groups by agent; the group header is the agent's display name.
- **Look:** one theme, light and dark following the Mac's appearance, system font, one blue accent for "running" and selection, hairline borders, no gradients. The warm look (`2026-12-24-warm-look-design.md`) replaces the accent, the borders and the ring spinner; one light and one dark look stays.
- **Settings:** one window, one page, the two groups in goal 7.

## Carried over from Clarc (ported, renamed, trimmed)

Markdown rendering, syntax highlighting, file diff view, tool result rows, the work summary and density grouping, thinking blocks, the context breakdown and popover, the session history reader (`CLISessionStore` and its line-to-blocks mapper), stream-event decoding (extended), attachments and auto-preview, slash-command autocomplete and catalog, the AskUserQuestion view, the permission modal, the Codex request view, CLI discovery and environment setup, notification service, and the project sidebar. Each port drops Clarc's terminal, shortcut, theme-picker and focus-mode branches.

## Left behind

GitHub service, SSH key manager, keychain helper (unless permissions need it), Sparkle and the update service, terminal views and stubs, file tree, file inspector, markdown file preview, notes panel, slash-command manager, shortcuts and their manager, user manual, onboarding, project windows, the OAuth token refresh in `RateLimitService` (usage now comes from the stream; see ClaudeEngine), the theme store and its themes.

## Testing

- swift-testing in the packages, as Clarc does.
- Decoding tests from real captured NDJSON and JSON-RPC fixtures (the capture above first), never hand-written events alone.
- A fake engine that replays fixtures, used to test the session core and tasks list: tasks appear, update, finish; a follow-up turn after `result` lands in the same session; switching sessions keeps work running.
- Before calling a milestone done, run the real app against the real CLIs and watch a background command and a subagent go through the panel.

## Order of work (for the plan)

1. Repo, identity, empty window, CLI discovery.
2. Engine contract, ClaudeEngine with the long-lived process and the spikes (permissions, control messages), session core, a plain thread.
3. Port the thread display (markdown, diffs, work summary, density), sidebar and history.
4. Message box, + menu, model picker, folder menu, permissions and agent questions.
5. Activity panel (background tasks, usage) and notifications.
6. CodexEngine on the same contract.
7. Context meter, Settings page, light/dark polish.

## Left to the builder

Idle timeout for live processes; the permission mechanism and mid-session control after the spikes; file and module names; whether the session core is one package or two; exact Codex task support; the "More models" contents.

## Open questions for Chris

None blocking. A builder check (Fable, 2026-12-19) raised eight points; they are settled in this document and marked "Builder-check call" or "Call made for Chris". Calls he may want to change:

- Keep sending while it's working and deleting sessions; leave edit-and-resend and fork for later.
- Quitting with work running asks first, and quitting anyway stops the work.
- The notes panel is gone (the Activity panel takes the right side).
- The git status view in the sidebar is gone.
- Notifications also fire for finished tasks and waiting approvals, not only finished replies.
