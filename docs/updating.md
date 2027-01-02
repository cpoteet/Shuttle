# Keeping Shuttle up to date

Shuttle depends on two command line tools, `claude` and `codex`, that change often and promise no compatibility.
This page is the routine for each update. Why the checks are built the way they are is in
`docs/notes/implementation-notes.md` ("CLI checks", "Drift record", "CLI in use", "CLI assumptions").

## How Shuttle gets its CLIs

- Shuttle runs only what Homebrew installed: `/opt/homebrew/bin/claude` and `/opt/homebrew/bin/codex`. They change
  only when you run `brew upgrade`.
- Claude Code comes from the cask `claude-code@latest`, which follows each release, so new models arrive sooner and
  Shuttle meets changes sooner. Shuttle runs the stable cask `claude-code` as well, and the website suggests
  `@latest` without requiring it.
- The Claude desktop app keeps its own copy at `~/.local/bin/claude`. Shuttle never uses it. It is first on
  your shell's `PATH`, so a bare `claude` in a terminal is that copy, not Shuttle's.
- Settings shows the copy in use in each agent's pane, under "Command line tool", for example "Claude Code 2.1.352" and
  "Homebrew · Tested".
- When Homebrew has a newer version, the bottom of the sidebar and Settings say so, for example "Claude Code 2.1.355 is
  available", with a button that copies the upgrade command. Shuttle asks Homebrew's public site at most every 6 hours
  and never upgrades by itself. The routine below still comes first.

## The routine for each update

1. **Before upgrading**, try what is coming. The desktop app's copy may be ahead of Homebrew's; try it only when it
   is:

   ```bash
   scripts/check-clis.sh --claude ~/.local/bin/claude
   ```

2. Upgrade:

   ```bash
   brew upgrade --cask claude-code@latest codex
   ```

3. Run the free check. It takes under a minute and sends no message to a model:

   ```bash
   scripts/check-clis.sh
   ```

4. If it passes, sign-in, startup, the Codex methods and your saved history are fine, and you can keep working.
   Then cover approvals, background tasks and streaming with the live tests, and record the result:

   ```bash
   scripts/check-clis.sh --live --record-tested
   ```

   This uses a little of your plan (haiku, and `gpt-6-luna` at low effort). Quit Shuttle and
   run `scripts/install.sh`, and its Settings says "Tested".

5. If something fails, give the output and `build/cli-check/` to an agent. It should read the release notes, record
   the changed behavior (`scripts/cli/README.md`), write a failing test, fix the engine module and run everything
   again.
6. Commit only when Chris asks, after the Codex review `CLAUDE.md` requires.

Run the free check on every update. Run the live tests about every two weeks while the CLIs keep changing, and
before relying on a new feature.

## Reading the check's output

| Line | What a failure means |
|---|---|
| Claude startup | Claude didn't sign in with your subscription, lists no models, didn't find the scratch project's skill or command, or didn't connect a tool server that runs in the app, as Shuttle's own does. This is how a change to how `-p` starts shows up. |
| Codex schema | A method Shuttle sends or handles is gone from the server, or the comparison didn't use the installed server's own list. Added and removed methods are listed either way. A failure in `everyItemTypeIsKnown` means Codex can put something new in a thread that Shuttle wouldn't show: handle it, or add it to `ignoredItems` or `unseenItems` in `CodexWireDrift`. |
| Features that need no reply | Shuttle's own code, run against the real CLIs without sending a message, can't list models, commands, skills or plugins, can't read context, settings or the values in effect, can't ask Claude for a title or give Codex's title a thread without tools, can't open a session without a folder in a mode that asks, can't keep mods out (or keeps out their plugin's hooks as well), or a control (model, effort, mode, fast mode, folders, interrupt) was refused. `missing: …`, here and in the lines above and below, names a test that did not run, did not pass or was renamed; `not in expected_lines: …` names one the script was never told about. |
| Recent history | Shuttle's reader can't open one of your newest saved sessions, reads no message in any of them, can't read a saved session's context, or finds messages without their time (Codex: no time on any). "Nothing to check" is not a failure: no saved session was found. |
| Test suite | Shuttle's own code is broken; not about the CLI. |
| Drift record | Not a failure. Names of messages the app saw while you worked and didn't know. Settings shows the same list. |

"Server requests Shuttle doesn't handle" under the schema line is information: Codex gets a "does not handle"
answer for those, and the thread says so.

## What is checked, feature by feature

"No cost" is part of `scripts/check-clis.sh`. "Live" needs `--live` and uses the plan. "Recorded only" means the
feature is tested on sessions recorded from older versions and nothing looks at the installed CLI.

### Claude

| Feature | No cost | Live |
|---|---|---|
| Signing in with the subscription | Claude startup | every live test |
| Whether someone is signed in (`claude auth status`), and that the command the Sign in button runs exists (`claude auth login`) | `theSignInStateIsReadable` | |
| A sign-in completed with the button: not checked, since it needs the browser. Chris did one in a test folder (`scripts/setup-state.sh`); do it again when the command changes | | |
| Models and their effort levels | `catalogListsModelsCommandsSkillsAndPlugins` | `catalogArrivesBeforeFirstReply` |
| Slash menu: commands, skills, plugins listed | `catalogListsModelsCommandsSkillsAndPlugins` | |
| Mods are blocked, and their plugin's hook and command stay (`--managed-settings`, `allowManagedModsOnly`) | `modsAreBlockedAndTheRestOfTheirPluginIsNot` | |
| A folder nobody trusted keeps its own hooks and MCP servers off (`--setting-sources user`; trust read from `~/.claude.json`) | `anUntrustedFoldersOwnSettingsStayOff` | |
| A skill runs from its command | | `aProjectSkillRunsFromItsCommand` |
| Several skills in one message | | `twoSkillsInOneMessage` |
| Model, effort, permission mode, fast mode, extra folders, interrupt | `aNewSessionTakesEveryControlBeforeAMessage` | `modeModelAndEffortChangeInPlace`, `extraFolderInPlace`, `liveRemoveFolder`, `controlsBeforeStart` |
| Plan usage | `usageContextAndSettingsAreReadable` (reported, not required; that a reading skips the scan of transcripts is) | `aProjectSkillRunsFromItsCommand` |
| Context meter and its breakdown | `usageContextAndSettingsAreReadable` | `liveContextUsage` |
| The context of a saved session, before it is opened (`get_context_usage` on a `--fork-session` copy with `--no-session-persistence`) | `aSavedSessionsContextIsReadable` | |
| Starting from your own settings | `usageContextAndSettingsAreReadable` | |
| Settings: the value in effect | `defaultsInEffectAreReadable` | |
| The permission mode of a saved session, before it is opened (`--strict-mcp-config`, `disableAllHooks`, `--no-session-persistence`), and that Plan comes back | `aFoldersModeIsReadable` | `theModeShownForASavedSessionIsTheOneItOpensIn` |
| The first message waits until the MCP servers are connected | `theServersStatusIsReadable` | |
| Streaming replies | | `replyStreamsIntoOneRow`, `streamsTextInPieces` |
| Approvals and questions | | `approveDenyAndAllowForSession`, `questionAcceptsFreeText` |
| Approvals: why it asks (`decision_reason`) | | `aCardSaysWhyItAsks` |
| Approvals: what an edit would change | | `anEditCardCarriesTheChange` |
| Interrupting, and sending while it works | | `interruptStopsAForegroundCommand`, `sendWhileWorkingQueues` |
| Send now (`background_tasks`): a waiting message is read and the command goes on | `aNewSessionTakesEveryControlBeforeAMessage` (that the request is known) | `sendNowGetsAMessageReadDuringACommand` |
| Changed files card: what a command changed (`CLAUDE_CODE_BASH_EDIT_DIFF`, `bashEditDiff`) | | `aCommandsChangesAreReported` |
| Work line: commits, merges and pushes | | `aCommitAndPushAreReported`, a subagent's: `aSubagentsCommitIsReported` |
| Background tasks: start, finish, stop, quit | | `backgroundTaskEndToEnd`, `stopTaskEndsABackgroundCommand`, `terminateNowStopsClaudeAndItsBackgroundCommand` |
| Subagents: the task, its model (`message.model`, `resolvedModel`), and the brief and report in its transcript (`SubagentHandback`, when the CLI uses it) | | `subagentRunsAsATask` |
| Scheduled tasks keep their session open (the `Stop` hook's `session_crons`, `session_cron_list` in the `initialize` reply) | `aNewSessionTakesEveryControlBeforeAMessage` (that `initialize` with the hook is taken) | `aScheduledRunOutlivesTheIdleLimit` |
| Checklist (`update_checklist`, Shuttle's own tool): offered in every session, loaded from the start (`anthropic/alwaysLoad`), and used unasked | `shuttlesToolsAreConnected` (that it is offered) | `checklistAppears`, `aSkillWithStepsGetsAChecklist`, `aRequestDoneInOneMessageGetsAChecklist` |
| Compacting | | `compactKeepsTheSessionGoing` |
| A local command's output (`/context`) | | `localCommandIsOutput` |
| A title for the session | `theTitleRequestIsAccepted` | `aSessionGetsATitle`, `noFolderSessionGetsATitle` |
| Side chat, and continuing it as its own session | `theSideQuestionRequestIsKnown` | `aSideQuestionLeavesTheThreadAlone` |
| Forking from a message or a reply (`--resume-session-at`), and editing an earlier message (`rewind_conversation`) | `theRewindRequestIsKnown` | `aSessionIsForkedAndAnEarlierMessageEdited` |
| Sub-sessions: which sessions have a process, in Shuttle or elsewhere (`~/.claude/sessions/<pid>.json`) | `aRunningSessionIsFound` | |
| Cloud sessions: the tool that reads them (`mcp__claude-code-remote__list_events`), and that Claude finds one through its commit (`--append-system-prompt`). Needs an account with cloud sessions | `cloudSessionsCanBeRead` | `aCloudSessionIsFoundThroughItsCommit` |
| No folder: any permission mode, web allowed | `aNoFolderSessionTakesAnyModeAndAllowsTheWeb` | |
| No folder: research without cards | | `noFolderResearchNeverAsks` |
| Outputs: what a web search calls the pages it found (`toolUseResult.results`) | | `noFolderResearchNeverAsks` |
| No folder: runs commands and edits a file without asking where, and without cards in a mode that doesn't ask | | `noFolderRunsAndEditsWithoutAskingWhere` |
| No folder: asks, then saves where told | | `noFolderAsksThenSaves` |
| No folder: asks where also in a mode without cards | | `noFolderAsksWhereWithoutCards`, only with `SHUTTLE_LIVE_UNRESTRICTED=1` |
| No folder: after reopening | | `noFolderAsksAfterReopening` |
| No folder: save elsewhere | | `noFolderSaveElsewhere` |
| No folder: an approved plan asks before it writes | | `noFolderPlanAsksBeforeWriting` |
| Attachments: image, file | | `imageIsSeen`, `aFileAttachmentIsRead` |
| Pictures in tool results, and by the path that was read, for a picture whose file is gone | | `aToolsPictureIsShown` |
| Pictures in a reply (`--append-system-prompt`) | | `aPictureIsShownInTheReply` |
| Artifacts (`CLAUDE_CODE_ARTIFACT`): the server that publishes them is connected. Publishing is not checked, since each run would leave a page in your account | `artifactsCanBePublished` | |
| Sent files in Outputs and drawings: tested on the shapes of saved Claude app sessions, since `-p` offers no such tool | | |
| Saved history: list, read, resume, the time a message was sent | Recent history | `historyMatchesTheLiveThread`, `resumeContinuesHistory` |
| Searching conversations: reads saved history as above, and nothing else from the CLI | Recent history | |
| A session that entered a worktree stays with its project (the CLI moves its file; the first `cwd` stays), and Shuttle follows it there (`worktreePath`, `cwd`) | | `aSessionInAWorktreeStaysListed` |
| Messages removed by a rewind stay out of saved history (`parentUuid`) | | `messagesRemovedByARewindStayAway` (through `--resume-session-at`; `/rewind` itself is recorded only) |
| Sub-sessions the desktop app started, folded under their parent (its own files, not the CLI's) | Recent history (`DesktopFilesTests`, a warning only) | |
| A refused call still marked after reopening (`permissionDecision` on the saved line): not checked, free or live | | |
| Tool server questions: form, yes or no, link, and a no | `toolServerQuestionsAreAnswered` | |
| MCP servers: listed with their tools, kept out by name (`deniedMcpServers`), and Artifacts off unless chosen | `theServersCanBeListedAndKeptOut`, `publishingIsOffByDefault` | |
| MCP servers: one connector on and the others not, also one nobody has seen (`ENABLE_CLAUDEAI_MCP_SERVERS`). Needs an account with two; without the user's settings, which may turn them off | `connectorsCanBeChosen` | |
| MCP servers: a sign-in, in the running session and in another one (`mcp_authenticate`, `mcp_reconnect`). A connector's isn't covered: it needs one that is signed out | `aServerCanBeSignedInTo` | |
| MCP servers: one turned on in a conversation that goes on | | `aServerTurnedOnAfterAResumeWorks` |
| What Artifacts adds to a conversation (`publishingTokens`, a number in Shuttle): within a quarter of the real one | | `theEstimateForArtifactsStillHolds` |
| Turning connectors on in Claude Code's settings (`disableClaudeAiConnectors`): tested on made-up files only, since it would change the user's own | | |
| Shuttle's own tools (`sdkMcpServers`, `mcp_message`): connected, called without a permission card, and a call that waits for the user (`CLAUDE_CODE_SDK_MCP_TOOL_IDLE_TIMEOUT`) | Claude startup, `shuttlesToolsAreConnected` | `aSessionStartsASubSessionThroughTheTool` |
| The Mac's apps in a Claude session, through Codex: one card for an app, a titled step, a picture, and nothing running after the turn. Needs the ChatGPT app | `macAppsCanBeReached` (Codex's side) | `liveClaudeUsesAnApp` |
| A session's name for others (`--name`, `rename_session`) | `shuttlesToolsAreConnected` (that both are taken) | `aMessageBetweenSessionsReadsTheSameFromHistory` |
| Messages between sessions (`SendMessage`, `--replay-user-messages`), live and saved | | `aMessageBetweenSessionsReadsTheSameFromHistory` |
| A message on hold between permission modes (`peer_message_hold`) | | `aMessageAcrossPermissionModesIsHeld` |
| Asking when Auto mode can't run its check (`askWhenAutoModeCannotCheck`): not checked, since `initialize` takes any key and nothing here can switch the check off | | |
| The project's `CLAUDE.md` | reported by Claude startup | `projectInstructionsAreLoaded` |
| Message types Shuttle doesn't know | Drift record, as you work | |
| Open in Claude Desktop: not checked, since the link belongs to the desktop app and would add a thread to it | | |

Recorded only: a later message to a subagent (`origin.kind` `coordinator`, and the words the CLI puts around it;
tested with made-up lines, checked against 141 saved ones), thinking blocks, progress updates
(`narration_block_indexes`; on saved lines `staysIfReplyIsCut` and `thinkingDisplay`, tested with made-up lines),
PDF attachments, permission-denied notices (that they name a subagent is tested with made-up lines), running a
plugin's command, and MCP servers beyond their count. Tested with made-up lines only: the notice for servers that
failed or need a sign-in, and a switch to another model (`model_fallback`, `model_refusal_fallback`,
`model_consent_fallback`), which can't be brought about on purpose.

### Codex

| Feature | No cost | Live |
|---|---|---|
| Every method Shuttle sends or handles exists | Codex schema | |
| Whether someone is signed in (`codex login status`, else `account/read` from a new server), and that the command the Sign in button runs exists (`codex login`) | `theSignInStateIsReadable`, Codex schema | |
| A sign-in completed with the button: not checked, as for Claude | | |
| Notifications Shuttle never reads aren't sent (`optOutNotificationMethods`) | `unwantedNotificationsAreLeftOut` | |
| Models, permission modes, commands, skills, plugins listed | `catalogListsModelsModesAndCommands` | `liveListAndArchive` |
| A thread opens in the chosen mode; plan usage; mode, effort and model changes | `aNewThreadReportsUsageAndTakesSettings` | `liveOpenIsNoLooserThanShown`, `liveResumeKeepsTheStricterMode`, `livePlanOpensRestricted` |
| Settings: the value in effect | `defaultsInEffectAreReadable` | |
| Streaming, the end of a turn, context usage | | `liveTurnStreamsAndFinishes` |
| The context of a saved thread, before it is opened (the last `token_count` line of its file) | `savedThreadsHaveTheirContext` | |
| Interrupting, and background commands | | `liveInterruptLeavesTaskThenStop` |
| Compact and review | | `liveCompactAndReviewWaitForTheRunningTurn` |
| Steering a running turn, also during a command | | `liveAnswerReachesTheRunningTurn`, `liveSteeringIsReadDuringACommand` |
| Changed files card: what a command changed | | `liveCommandChangesAreFound` |
| Work line: commits, merges and pushes, also from history | | `liveCommitAndPushAreReported`, a subagent's: `liveSubagentCommitIsReported` |
| Command approvals: allow, and decline with a note | | `noFolderAsksThenSaves`, `noFolderSaveElsewhere` |
| Approvals from a subagent, and the model it runs (`model` on `subAgentActivity`) | | `liveSubagentApproval` |
| Command approvals: the exact command, and why it asks | Codex schema (`everyFieldOfACommandApprovalIsInTheSchema`) | `liveForcedDeleteSaysWhyItAsks` |
| File approvals: what an edit would change | | `liveEditCardCarriesTheChange` |
| Computer use: asking for an app, remembered for the session (needs the ChatGPT app) | Codex schema (`mcpServer/elicitation/request`) | `liveComputerUseAsksOnceForASession` |
| Computer use: what Codex calls each step (`title` in the call) and the work it finished (`::browser-complete`) | | `liveComputerUseAsksOnceForASession` |
| Computer use without a turn, for Claude (`mcpServer/tool/call`), with no other server started (`plugins`, `features.apps` in a thread's config) | `macAppsCanBeReached`, Codex schema | `liveClaudeUsesAnApp` |
| Sites: the tools are there and a deployment gives its address. Publishing is not checked, since each run would leave a site in your account | `sitesCanBePublished` | |
| Full access asks instead of refusing | `fullAccessLetsAppRequestsThrough` | |
| A permission profile shows when Auto-review answers its approvals | `aProfileSaysWhoReviews` | |
| Tool server questions: form, yes or no, link, and a no | `toolServerQuestionsAreAnswered` | |
| A tool server that can't start is reported | `aServerThatCannotStartIsReported` | |
| MCP servers: listed (`mcpServerStatus/list`), turned on and off in a thread's config, an unknown name left out | `theServersCanBeListedAndSwitched`, Codex schema | |
| MCP servers: a sign-in, refused and done, and one made outside the session (`mcpServer/oauth/login`, `mcpServer/oauthLogin/completed`, `config/mcpServer/reload`) | `aServerCanBeSignedInTo`, Codex schema | |
| MCP servers: one turned on in a conversation that goes on | | `liveAServerTurnedOnAfterAResumeWorks` |
| ChatGPT apps: there by their name (`codex_apps`), and gone once turned off (`features.apps`). Needs an account with apps | `theAppsCanBeSwitchedOff` | |
| Auto-review: a block is shown, and "Allow anyway" | `theRecordOfABlockIsReadable` (the record's fields) | `liveBlockedActionCanBeAllowed` |
| Extra folders | | `liveRemoveFolder`, `liveRemovedFolderStaysAway` |
| Image attachment | | `liveImageIsSeen` |
| Pictures in a reply (`developerInstructions`), beside the user's own instructions | `theUsersInstructionsAreReadable` | `liveAPictureIsShownInTheReply` |
| Every item type is known | Codex schema (`everyItemTypeIsKnown`) | |
| Generated images | Codex schema (that the item exists) | |
| Running skills, several in one message, and the typed `/name` in saved history | | `liveTwoSkillsInOneMessage` |
| Checklist, and that Codex makes one by itself for work in steps (`developerInstructions`) | | `liveChecklistAppears`, `liveASkillWithStepsGetsAChecklist` |
| A title for the session, from a throwaway thread | Codex schema (`thread/name/set`), `theTitleThreadIsIsolated` | `liveASessionGetsATitle`, `noFolderSessionGetsATitle` |
| Side chat, and continuing it as its own session | Codex schema (`thread/fork`) | `liveASideQuestionLeavesTheThreadAlone` |
| A thread whose worktree is gone goes on in the main folder (`cwd` in `thread/resume`) | | `liveAThreadGoesOnInTheMainFolderOnceItsWorktreeIsGone` |
| Forking from a message or a reply (`lastTurnId`), and editing an earlier message (`thread/revert`) | Codex schema (`forksAndRevertsCanEndAtATurn`) | `liveAThreadIsForkedAndAnEarlierMessageEdited` |
| No folder: opens in the mode asked for | `aNoFolderThreadOpensInItsMode` | |
| No folder: research without cards | | `noFolderResearchNeverAsks` |
| Outputs: what a web search calls the pages it found (`webSearch.results`) | | `noFolderResearchNeverAsks` |
| No folder: runs commands and edits a file without asking where, and without cards in a mode that doesn't ask | | `noFolderRunsAndEditsWithoutAskingWhere` |
| No folder: asks, then saves where told | | `noFolderAsksThenSaves` |
| No folder: asks where also in a mode without cards | | `noFolderAsksWhereWithoutCards`, only with `SHUTTLE_LIVE_UNRESTRICTED=1` |
| No folder: after reopening | | `noFolderAsksAfterReopening` |
| No folder: save elsewhere | | `noFolderSaveElsewhere` |
| Saved history: list, read, archive, the time a message was sent | Recent history | `liveClientIDSurvivesHistory`, `liveListAndArchive` |
| Searching conversations: reads saved history as above, and nothing else from the CLI | Recent history | |

Recorded only: file approvals (`record_codex.py --scenario approval` re-records them), the two list entries of a
thread after `thread/revert`, warnings, and running a plugin's
command. Generated images, images Codex looks at and pictures from a tool server are tested with made-up messages in the
schema's shape, since making an image uses a lot of the plan. Also tested with made-up messages only, because none has been seen: questions that hold up the reply
(`item/tool/requestUserInput`), approvals for network access and for input to a running command, requests from a subagent's own subagent, a review that ran out of time, and a switch
to another model (`model/rerouted`).

For both agents the interface itself (notifications, the Activity panel, menus) is tested on recorded data only.

## When Shuttle gains a feature

A feature that uses anything new from a CLI adds its check in the same change. Otherwise the next CLI update can
break it and the check still says OK.

1. **Name what the feature needs from the CLI.** A request Shuttle sends, a field it reads from a reply, a message
   the CLI sends during a turn, a launch flag, or a file on disk.
2. **Add the cheapest check that would notice it breaking.**

   | The feature needs | Add | Where |
   |---|---|---|
   | Something the CLI answers without a message: a list, a reading, a setting | An expectation that goes through Shuttle's own request builder and decoder | `RealClaudeTests`, `RealCodexTests` |
   | A new Codex method | The method in `CodexSchemaTests.sent` | `sentListMatchesTheSources` fails until you do |
   | A new message type, content block or item from the CLI | The name in the engine's handled list, and a recorded fixture | `ClaudeWireDrift`, `CodexWireDrift`; `everyFixtureLineIsClassified` fails until you do |
   | Behavior that only shows in a reply | One live test: one prompt, and an expectation on events or files | `LiveClaudeTests`, `LiveCodexTests` |
   | A new launch flag or environment variable | Nothing new if `ClaudeArguments` builds it: the no-cost suite starts the CLI with those arguments. Mirror it in `scripts/cli/claude_startup.py`, which keeps its own copy, unless only some sessions get it: then open such a session in `RealClaudeTests` | |
   | A file the CLI writes | A read through Shuttle's reader | `RealHistoryTests`, or a live history test |

   A test in `RealClaudeTests` or `RealCodexTests` ends by printing one `REAL CLI <agent> <name>: …` line. Add that
   line and the test to `expected_lines` in `scripts/check-clis.sh`: a test that is later skipped or renamed then fails
   the check by name instead of passing quietly, and so does one that was never added to the list. Use `#require` for
   what the line states, so that a failed test can't print it.

3. **Add the feature to the tables above**, so the gaps stay visible.
4. **Run it against the real CLI before calling the feature done:** `scripts/check-clis.sh`, and `--live` if you
   added a live test.

What makes a check worth having:

- It runs Shuttle's own code, not a copy of it. A check that re-implements a decoder passes while the app is broken.
- It needs no reply whenever the CLI can answer without one. Those checks run on every update at no cost.
- A live test expects events, fields and files, never the model's wording, apart from a code word it was told to
  say.
- It works in a scratch folder, reads no account value, archives the Codex thread it made and leaves no process
  running.
- If the feature can't be checked at all, say so under "Recorded only" with the reason.

Four tests catch an omission by themselves: `sentListMatchesTheSources` (a Codex method not listed),
`everyFixtureLineIsClassified` (a recorded name not listed), `everyItemTypeIsKnown` (an item type in
the schema not listed) and the Codex schema tests (a listed method the server
doesn't have). Everything else depends on following these steps.

## If a release makes `--bare` the default

Claude's documentation says a minimal mode, `--bare`, will become the default for `-p`, which is how Shuttle starts
Claude. It gives no date. In that mode Claude reads no saved login, so the startup check fails on "signed in with a
subscription".

1. Don't upgrade Homebrew's copy, or go back to the last working version. Shuttle keeps working.
2. Look in that release's notes for the way to opt out, and add it to `ClaudeArguments.swift`.
3. If there is none, stay on the last working version and decide then. An API key would work but is billed apart
   from the subscription.

## General upkeep

- **macOS and Xcode:** when a new major version reaches beta, build and run the tests there. Look hardest at the
  message box, window behavior and notifications.
- **Swift:** move to a new language version as its own change, never together with a CLI fix.
- **New CLI features:** keep them apart from repairs. A new feature is a product choice.
- **The date in the tests:** `autoModeDateStillAhead` fails from February 1, 2027, two weeks before old Claude
  versions lose auto mode. When it fires, re-check the warning in `ClaudeVersion` and move or remove the test.
