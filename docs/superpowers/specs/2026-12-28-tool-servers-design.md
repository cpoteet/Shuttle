# Tool servers: see them, and choose them per session

Date: 2026-12-28. Status: approved by Chris on 2026-12-28. Covers issue 8 (sign-in) as its second stage.
Mockup: `.superpowers/mockup/tool-servers-2.html` (clickable, not in git). Where it and this document differ, this
document counts.

**(my call)**: decided by the agent, not confirmed by Chris.

"Tool server" is Shuttle's word for an MCP server. A "connector" is one that comes from the user's claude.ai account.

## Why

MCP servers decide what an agent can do, and Shuttle shows none of them unless one fails or needs a sign-in. Chris also
wants his claude.ai connectors in Shuttle. He had turned them off for every Claude Code session because of what they add
to each one, and he wants sessions to keep starting light.

What connectors add to the first message of a new Claude session (CLI 2.1.358, Opus 5.6, 2026-12-28), measured
without his own servers and `CLAUDE.md`:

| Connectors on | Tokens | Added |
|---|---|---|
| None | 27,680 | |
| Gmail, Microsoft 365, Siolon | 33,217 | 5,537 |
| All 10 (713 tools) | 50,399 | 22,719 |

With everything he has, a session in this project starts at 39,524 from the CLI alone and 47,461 as Shuttle opens it.
The difference, 7,937, is page publishing, which Shuttle turns on for every session (`CLAUDE_CODE_ARTIFACT=1`).

Codex is different: all of its servers and ChatGPT apps together (578 tools) add about 1,300.

## Goals

1. See each server an agent can use: its state, where it comes from and how many tools it has.
2. Choose, per agent, which servers new sessions start with.
3. Turn a server on or off in one session without touching any other.
4. Sessions start light: a connector, or page publishing, is only ever on because Chris turned it on.
5. Sign in to a server from Shuttle (issue 8).
6. The same for Claude Code and Codex, except where a CLI can't.

## Non-goals

- Adding, editing or removing servers. `claude mcp` and `codex mcp` do that.
- Choices per project. Chris needs servers at random, not by project.
- Turning single tools of a server on or off.
- A plugins screen. This replaces the first design's "probably not" for servers only.
- The desktop apps' own servers (browser, simulator and so on). The CLIs don't have them.

## Anti-goals: it fails, even if it works, if...

- A session gets heavier without Chris having turned something on.
- A server that a project or Chris set up is missing and nothing says so.
- A choice in Shuttle changes what Terminal or the desktop apps load.
- An address, header or key from a server's configuration is shown, stored or logged. (Its site's name is used, in
  memory, to fetch an icon.)
- Opening Shuttle or starting a session gets slower because of the list.

## Approaches

1. **Shuttle chooses per session, at launch (chosen).** Both CLIs take the choice as a launch setting and save nothing.
   A change in an open session needs its CLI restarted between replies.
2. **Claude's own per-project switches (`mcp_toggle`).** They work at once, but are saved in Claude's settings, so they
   change Terminal too, and every new project starts with all connectors on. No Codex equivalent was found.
3. **Only show the list.** The least work, but connectors stay all or nothing.

## The rules

| Server | A new session starts with it | Can be switched |
|---|---|---|
| Claude: connector | **Off**, until turned on in Settings | Yes |
| Claude: page publishing (Artifacts, `claude-artifacts`) | **Off**, until turned on in Settings. Today it is on (Chris, 2026-12-28) | Yes |
| Claude: the user's own, a plugin's | On, until turned off in Settings | Yes |
| Either agent: a project's | On | Yes, in a session only |
| Codex: the user's own | As Codex's config has it, until changed in Settings | Yes |
| Codex: a plugin's | On | No |
| Codex: ChatGPT apps | On, until turned off in Settings | Yes, all of them as one row **(my call)** |
| Shuttle's own (`shuttle`, for sub-sessions) | On | No, and not listed |

- Only differences from these rules are stored, by server name, per agent, whatever the project. So a new server of
  Chris's own just works, and a new connector stays off. Codex keeps its servers on by default because they cost so
  little. **(my call)**
- A session copies the defaults when it is created and keeps its own from then on, also after a relaunch. Later changes
  in Settings reach new sessions only.
- A session with nothing stored (older than this feature, or started in Terminal) follows the table alone, not the
  defaults, and keeps page publishing on, so it doesn't change. **(my call)**
- A fork or an edited message keeps its session's choices. A sub-session takes those of the session that started it when
  both use the same agent, else the defaults. **(my call)**
- `/clear`, Change folder and changing the agent start a new conversation, so they take the defaults, not the old
  session's choices: a session made heavy for one task doesn't stay heavy. **(my call)**
- Side chats and title generation stay as they are. The launches that only read the command list, the defaults or a mode
  (`Purpose.catalog`, `.defaults`, `.mode`) never fetch connectors.
- A server that Claude Code or Codex itself has switched off or not yet approved shows that state. Shuttle doesn't
  override Claude's.

## The list

The first version of this was built and rejected (Chris, 2026-12-28): a table of raw names, counts, labels and notes.
What follows replaced it. Drawing: `.superpowers/mockup/tool-servers-2.html`.

**In a session:** "MCP servers" in the + menu opens beside it, as the slash commands do, and so does `/mcp`, which
Shuttle answers itself. Two groups, "On in this session" and "Available", each by name. A row is an icon, a name and a
switch. Nothing else, unless there is something to say: "Connecting…", "Needs sign-in", "Didn’t start" (the reason as a
tooltip), "Unavailable" (on, but the agent doesn't have it), "After this reply" or "After running work" for a change
that waits, and "Plugin" or "Connector" where two servers share a name. A row doesn't move to the other group while the
menu is open.

**In Settings:** a page of its own, "MCP servers", with a switch between the agents. Groups: Connectors, Servers, From
plugins, and what comes from the agent itself. Under each name stands how many tools it has and, for Claude, about how
many tokens it adds; at the top right, what all that are on add to a session. A project's servers aren't there, since
only its sessions have them.

**Names and icons** (Chris): "Artifacts", "VMPal", "OpenAI Developer Docs", never a raw id. Each server has its real
icon where there is one: the one it names itself, its Mac app's, or its own site's. Else a placeholder; no icon or
address of a connector is written into Shuttle.

**When Claude Code's settings turn connectors off,** the Connectors group is one line, "Connectors are turned off", with
"Turn On…". It asks first, and says that Terminal and other apps get them too. **(my call)**

## Changing a server in an open session

1. The switch moves at once, and the choice is saved with the session.
2. The restart waits until the session is quiet: no reply, background task, question or unsent message. Until then the
   row says "After this reply" or "After running work". Nothing is stopped for it, so a dev server left running holds
   it back until it is stopped. **(my call)**
3. A message sent meanwhile goes out as it does today, without the change. **(my call)**
4. Then Shuttle closes the CLI and resumes the session with the new choice at once, not at the next send, so the list
   can show "Connecting…" or "Sign in". Several changes make one restart. A message sent during it waits for the new
   process.

It takes the way a session already takes to a newly installed CLI (`Workspace.suspendOutdatedSessions`), which waits for
all of this and for the reply an agent still owes a finished background task. New is only that the session opens again
at once. **(my call)**

Tested with both CLIs on 2026-12-28: off, then on after a resume (the tool ran, and the conversation was remembered),
then off again. Claude reused its whole prompt cache. Its resume took up to about 3 s with the slowest connector.

## How each CLI is told

**Claude Code**
- Off: `deniedMcpServers: [{"serverName": …}]` in `--settings`. Names are as `mcp_status` gives them: `context7`,
  `plugin:mobbin:mobbin`, `claude.ai Gmail`. It must be merged into the one `--settings` value that sessions without a
  folder already pass.
- No connector on: the environment variable `ENABLE_CLAUDEAI_MCP_SERVERS=false`, so none are fetched at all. With one
  on, `launchEnvironment` removes the variable, for a Shuttle that was opened from a shell and inherited it.
- Page publishing off: leave `CLAUDE_CODE_ARTIFACT` out. Denying the server by name instead makes it worse (53,194
  tokens), because Claude then gets a longer tool in its place.
- An allow list (`allowedMcpServers`) isn't used: it would silently drop a project's own servers, and in a test a
  connector named in it didn't load.
- **A connector Shuttle hasn't seen before** can't be on the denied list. So an open with a connector on first waits
  until the CLI names its connectors. If one is there that isn't turned on, Shuttle closes that process and opens
  another with it denied, before the session counts as open and before any message goes out.
- **That wait is for a name, not a time.** `mcp_status` starts with an empty list, which `ClaudeServers.areConnecting`
  takes for "ready". The connectors were named after 0.2 s in one run and not yet after 0.6 s in another. Today's 3 s
  limit stays.
- `disableClaudeAiConnectors: true` wins over anything Shuttle passes. `get_settings` reports it under `effective`.

**Codex**
- `config` in `thread/start`, `thread/resume` and `thread/fork`: `mcp_servers.<name>.enabled`, and `features.apps` for
  the ChatGPT apps, beside today's `threadConfig`.
- **Only names that are in the config right now may be sent.** An unknown name, or a plugin's server, makes Codex refuse
  to open the thread ("invalid transport"). So stored names are checked against `config/read` at each open.
- A thread that is still loaded ignores a new `config`, so Codex needs a new process as well.
- A single ChatGPT app isn't switched: `app/list` gave the apps once and an empty list twice.

## Reading the list

- An open session answers for the servers it has: `mcp_status`, and `mcpServerStatus/list` with the thread's id. The
  servers it has off come from the agent's full list.
- The full list is read when Settings' agent pane or a session's list opens, never at launch or when a session starts.
  For Claude that takes a short-lived process with nothing denied, no hooks and no saved session, and no message, so it
  costs no tokens; it takes about 3 s. For Codex it is one request on the utility connection.
- The full list depends on the folder, so it is read and kept per agent and folder. Settings reads it in the folder that
  sessions without a project use.
- The last full list is kept on disk, so the rows show at once and refresh in place. It is read again when older than
  10 minutes. **(my call)**
- Decoders keep the name, state, source, error, number of tools, the length of the tools' names, and the token count of
  a server's instructions, not their text. Configuration is dropped while decoding, as `NarrowServersReply` does today.
  An error text is cut to one line and shown, not stored.
- **The estimate:** 0.6 tokens for each character of the tools' full names (`mcp__claude_ai_Gmail__…`, plus one each),
  plus the server's instructions once a session has reported them. Against measured sessions: Gmail +1%, Monarch −2%,
  Siolon 0%, WordPress.com +9%. Shown rounded, with "about".

## Signing in (stage 2, issue 8)

- "Sign in" stands on the server's row and on the line in the thread, which keeps one line for several servers and then
  opens the list instead. **(my call)**
- Claude: `mcp_authenticate` answered with `authUrl` and `callbackPort`, and didn't open a browser itself. Shuttle opens
  the address. Codex: `mcpServer/oauth/login` returns `authorizationUrl`, then `mcpServer/oauthLogin/completed` arrives.
- Only `https` addresses are opened, and never logged.
- **Tested on 2026-12-28** with both CLIs: the running session has the tools right after a sign-in, so nothing restarts.
  Only Codex says how a sign-in went. A connector is signed in on claude.ai; that was tried only up to its address, since
  all of them were connected. Details: `docs/notes/implementation-notes.md`, "Signing in to a tool server".

## Layers

The interface and session core know a server's name, source label, state, tool count and whether it can be switched,
plus the choices a session carries in `SessionRequest`. Flags, name formats, `claude.ai`, `features.apps` and the rules
table live in `ClaudeEngine` and `CodexEngine`.

## Chris's own settings

When stage 1 works and his own Shuttle has it, Chris removes `disableClaudeAiConnectors` from `~/.claude/settings.json`,
or asks the agent to. Not before: the Shuttle he has now would then load every connector in every session. To keep
Terminal light he adds `export ENABLE_CLAUDEAI_MCP_SERVERS=false` to his shell profile. Shuttle takes only `PATH` from
the shell, so this doesn't reach it. One check then: the desktop app doesn't list its connectors twice, which hasn't
been tested.

## Build order

1. The model and rules: choices, defaults, what a session copies. Tests: each row of the table, a new connector, a new
   server, sessions with nothing stored, forks, sub-sessions, `/clear`, Change folder.
2. Claude: launch arguments, the wait, the one-time restart, the readers. Tests with recorded fixtures without secrets.
3. Codex: the thread config, the check against the current config, the readers.
4. The restart in an open session, for both. The riskiest step: test a switch during a reply, a background task, a
   question and a queued message, several switches at once, and quitting in between.
5. The list in a session and in Settings, `/mcp`, names and icons.
6. Checks, by "When Shuttle gains a feature" in `docs/updating.md`: the new request fields and replies in the free
   suite, and one live test per agent that turns a server on after a resume. Implementation notes, performance before
   and after (launch, new session, memory), and a look at Shuttle Dev.
7. Chris's settings and the check above.
8. Stage 2: the sign-in spike, then sign-in.
9. The website: an entry in What's new, and a place on the home page. The claim to make is that Chris's connectors are
   there when wanted and cost nothing until then, with the numbers above measured again on the shipped version. Not
   before the feature works.
