# Shuttle Plan 18: tool servers, stage 1

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans
> to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Chris sees which tool servers an agent has, sets which ones new sessions start with, and turns them on or off
in one session, with Claude's connectors and page publishing off until he wants them.

**Architecture:** An engine describes its servers and the rule for each (`ToolServer.startsOn`). The core stores only
Chris's differences from those rules (`ToolServerChoices`), for new sessions and per session, and hands them to the
engine in `SessionRequest`. The engine turns them into launch settings. A change in an open session marks its process
outdated, as a CLI update does, so the existing suspend waits until it is quiet; then it opens again at once.

**Tech Stack:** Swift 6, SwiftUI, Swift Testing, the installed `claude` 2.1.358 and `codex` 0.180.0.

**Spec:** `docs/superpowers/specs/2026-12-28-tool-servers-design.md`

**Not in this plan:** signing in from Shuttle (stage 2, issue 8). It starts with a spike whose answers decide its
interfaces, so it gets its own plan. Until then the "Sign in" state is shown without a button and the thread's line
keeps its Terminal hint.

## Global Constraints

- No commit until Chris asks. Build, open and test only Shuttle Dev; never open or change Shuttle or its data.
- Never change `~/.claude/settings.json`, `~/.claude.json`, `~/.codex/config.toml` or a shell profile before Task 8.
- No third-party dependencies. macOS 15+, Swift 6. Core and interface name no CLI, connector prefix or flag.
- Comments: none by default, one line at most; longer notes in `docs/notes/implementation-notes.md`.
- Nothing about servers is read at launch or when a session starts, except Claude's wait when a connector is on.
- From a server's data keep only: name, source, state, tool count, estimate, one line of error text. Never a URL,
  header, argument or environment value. Errors and states are never written to disk.
- Exact words: `Tool servers`, `this session only`, `Applies when running work ends`, `Publish pages`,
  `Part of a plugin`, `Adds about 5,000 tokens to a new session`; sources `Yours`, `Plugin`, `Project`, `Claude Code`,
  `claude.ai`, `ChatGPT`; states `Connecting…`, `Sign in`, `Didn’t start`, `Not loaded`, `Off in Claude Code`.

## Seen with the real CLIs, 2026-12-28

- `mcp_status` gives `source` as `user`, `plugin`, `project`, `claudeai` or `dynamic` (`claude-artifacts`). It is empty
  at first; connectors were named together, after 0.2 s once and later than 0.6 s another time. A full list took 4 s.
- `deniedMcpServers` in `--settings` keeps out own servers, plugins' and connectors, by the name `mcp_status` gives.
- After a process that got no message closes, `--session-id` with the same id opens again.
- `CLAUDE_CODE_ARTIFACT` can change between opens of one session, on and off, with the prompt cache kept.
- Codex takes `mcp_servers.<name>.enabled` beside `tools`, on for a server the config has off as well. An unknown name
  or a plugin's server fails the open with "invalid transport". `mcpServerStatus/list` doesn't say which servers are off
  or failed; `config/read` and `mcpServer/startupStatus/updated` (`starting`, `ready`, `failed`, `cancelled`) do.
- While `disableClaudeAiConnectors` is in Chris's settings, a connector loads only with
  `--setting-sources project,local`, which leaves out his own servers.

## Review Focus

- An old session whose model is changed must not lose page publishing: "nothing stored" stays nothing. (Task 1)
- A name Shuttle has stored is gone from Codex's config: the thread still opens. (Task 4)
- A first message typed while Claude restarts for an unseen connector arrives once, not twice and not never. (Task 2)
- A switch while the session is opening or suspending, or two switches in a row: one restart, with the last choice.
  (Task 5)
- A background task ends and the agent still owes its follow-up: the restart must not cut it off. (Task 5)

### Task 1: Servers, choices and what a session starts with

**Files:** Create `Packages/Sources/ShuttleCore/Engine/ToolServer.swift`,
`Packages/Tests/ShuttleCoreTests/ToolServerChoicesTests.swift`,
`Packages/Tests/ShuttleCoreTests/WorkspaceServersTests.swift`. Modify `AgentEngine.swift` (`SessionRequest`),
`WorkspaceStore.swift`, `Workspace.swift`; create `Packages/Sources/ShuttleCore/Workspace/WorkspaceServers.swift`.

**Interfaces, produced:**

```swift
public struct ToolServer: Sendable, Equatable, Identifiable {
    public enum Source: String, Sendable, Codable { case user, plugin, project, agent, account }
    public enum State: Sendable, Equatable { case ready, connecting, needsSignIn, failed(String?), offInAgent }
    public let id: String            // the agent's own name for it
    public let name: String          // as shown
    public let source: Source
    public let sourceLabel: String
    public var toolCount: Int?
    public var estimatedTokens: Int?
    public let startsOn: Bool        // the rule, without a choice
    public let staysOnUnchosen: Bool // on in a session that has nothing stored
    public let canSwitch: Bool
    public var state: State
}
public struct ToolServerChoices: Sendable, Equatable, Codable {
    public init()
    /// For the first change in a session that has nothing stored.
    public init(keepingUnchosen servers: [ToolServer])
    public subscript(id: String) -> Bool? { get }
    public mutating func set(_ server: ToolServer, on: Bool)   // equal to the rule: removed
}
extension ToolServer { public func isOn(in choices: ToolServerChoices?) -> Bool }

// SessionRequest and SessionSettings
public var toolServers: ToolServerChoices?      // nil: nothing stored
// SessionRequest only, set while opening, never stored
public var offToolServers: Set<String>
// Workspace
public func serverDefaults(for engine: EngineID) -> ToolServerChoices
public func setServerDefault(_ server: ToolServer, on: Bool, for engine: EngineID)
```

- [ ] Write `ToolServerChoicesTests`:
  - `theRuleHoldsWithoutAChoice`: `startsOn` true and false, choices empty: on and off.
  - `aChoiceBackToTheRuleIsForgotten`: set on, set off again on a `startsOn: false` server: equals
    `ToolServerChoices()`.
  - `nothingStoredKeepsPublishing`: `staysOnUnchosen` server: on for nil, off for an empty value.
  - `theFirstChangeKeepsTheRest`: `init(keepingUnchosen:)`, then another server set on: publishing is still on.
  - `emptyIsNotNothing`: `SessionSettings` with an empty value encodes and decodes to an empty value, and with nil to
    nil; a file from before the field decodes to nil.
- [ ] Write `WorkspaceServersTests` on a real `Workspace` with `AgentsFakeEngine`:
  - `aNewSessionCopiesTheDefaults`, and a later `setServerDefault` leaves its request alone.
  - `clearStartsFromTheDefaults` (`newSession(like:)`) and `changingTheFolderStartsFromTheDefaults`, both from a session
    with messages and its own choices.
  - `anUnusedSessionKeepsItsChoicesInAnotherFolder`: no message yet, so nothing Chris just set is lost.
  - `aForkKeepsTheChoices`, `anEditKeepsTheChoices`, `aSubSessionTakesItsParents`, each also with nil.
  - `changingTheAgentTakesThatAgentsDefaults`.
  - `aModelChangeStoresNothingAboutServers`: a listed session with nothing stored, `setModel`, then the saved
    `sessionSettings` entry has `toolServers == nil`.
  - `defaultsSurviveARelaunch`, and `setDefaults(_:for:)` for the model leaves them alone.
- [ ] Run `cd Packages && swift test --filter "ToolServerChoicesTests|WorkspaceServersTests"`: fails to compile.
- [ ] Implement. Defaults are their own `WorkspaceState.serverDefaults: [String: ToolServerChoices]`, not part of
  `SessionDefaults`, which Settings writes back whole. `startingSettings` sets the defaults; `newSession(like:)` and
  `changeFolder` replace what `settingsToCopy` returned, except for a session without messages.
- [ ] Run the filter, then `WorkspaceDefaultsTests`, `WorkspaceForkTests`, `WorkspaceFamilyTests`: pass.

### Task 2: Claude opens with the choices

**Files:** Create `Packages/Sources/ClaudeEngine/ClaudeServerChoices.swift`,
`Packages/Tests/ClaudeEngineTests/ClaudeServerChoicesTests.swift`. Modify `ClaudeArguments.swift`,
`ClaudeNoFolder.swift`, `ClaudeEngine.swift`, `ClaudeLiveSession.swift`, `ClaudeArgumentsTests.swift`.

**Interfaces, consumed:** `SessionRequest.toolServers`, `.offToolServers`. **Produced:**

```swift
struct ClaudeServerChoices {
    static let publishing = "claude-artifacts"
    static let connectorPrefix = "claude.ai "
    init(_ request: SessionRequest, alsoDenied: Set<String> = [])
    let publishes: Bool
    let wantsConnectors: Bool
    let denied: [String]                       // sorted, without `publishing`
    func isUnwanted(connector name: String) -> Bool
}
// ClaudeLiveSession
func connectorNames(within limit: Duration) async -> [String]   // returns once one is named, or at the limit
```

- [ ] Write the tests:
  - `oneSettingsValue`: without a folder and with two denied servers, `--settings` appears once and its JSON holds both
    `permissions.allow == ["WebSearch", "WebFetch"]` and
    `deniedMcpServers == [{"serverName": "claude.ai Siolon"}, {"serverName": "context7"}]`; nothing denied and a folder:
    no `--settings`.
  - `noConnectorMeansNoneFetched`: `ENABLE_CLAUDEAI_MCP_SERVERS == "false"` for nil, for empty choices and for every
    purpose but `.session`; with `claude.ai Gmail` on and `"false"` inherited, the variable is gone.
  - `publishingFollowsTheChoice`: `CLAUDE_CODE_ARTIFACT == "1"` for nil and for on; absent for empty choices, also when
    inherited, and for `.catalog`, `.defaults`, `.mode`. This replaces `sessionsAndTheCommandListGetArtifacts`.
  - `anUnseenConnectorIsDeniedInASecondProcess`, with the fake CLI script the live-session tests use, which names
    `claude.ai Gmail` and `claude.ai New` on its second `mcp_status` answer: `open` starts two processes, the second
    denies `claude.ai New`, and one message sent right after `open` is written exactly once, to the second.
  - `noConnectorNamedInTime`: only empty lists: `open` returns after the limit with one process.
- [ ] Run `swift test --filter "ClaudeServerChoicesTests|ClaudeArgumentsTests"`: fails.
- [ ] Implement. `open` does the waiting (3 s) and the one reopen before it returns, so the controller never sees the
  first process and nothing has been sent to it. It reopens once at most. Unwanted names are kept for the app's run and
  denied from the start next time. `launchEnvironment` takes the choices beside the purpose.
- [ ] Run the filter, then `ClaudeLiveSessionTests` and `ClaudeFamilySessionTests`: pass.

### Task 3: Claude says which servers it has

**Files:** Modify `ClaudeServers.swift`, `ClaudeControl.swift` (`payload(of:requestID:)`), `ClaudeContext.swift`,
`ClaudeLiveSession.swift`, `ClaudeEngine.swift`, `AgentEngine.swift`. Create
`Packages/Tests/ClaudeEngineTests/ClaudeServersTests.swift` and the fixture `Fixtures/claude-mcp-status.json`.

**Interfaces, produced:**

```swift
public struct ToolServerList: Sendable, Equatable {
    public var servers: [ToolServer]
    public var note: String?                                   // the agent's settings keep some out
}
// AgentEngine, default: throws ToolServersUnknown()
func toolServers(in folder: URL) async throws -> ToolServerList
// LiveSession, default: nil
func toolServers() async throws -> [ToolServer]?
// ClaudeLiveSession.Purpose
case servers
```

- [ ] Record the fixture from a scratch project with one stdio server in `.mcp.json`, and replace every value of
  `config`, `serverInfo` and `error` by hand. Add one server each that is `failed`, `needs-auth`, `pending`, `disabled`.
- [ ] Write the tests:
  - `eachSourceHasItsRule`: `user`, `plugin` and `project` start on; `claudeai` starts off; `claude-artifacts` starts
    off and `staysOnUnchosen`; `shuttle` isn't listed. Names: `plugin:mobbin:mobbin` is `mobbin`, `claude.ai Gmail` is
    `Gmail`, `claude-artifacts` is `Publish pages`.
  - `eachStatusHasItsState`: the five statuses; `disabled` gives `.offInAgent` and `canSwitch == false`.
  - `nothingElseIsKept`: the decoded payload's text contains neither `http`, `Authorization`, `command` nor `args`.
  - `anErrorIsOneSafeLine`: `"401 from https://x.test/?token=abc\nstack"` becomes `"401 from …"`.
  - `theEstimate`: tools `a` and `bb` of `claude.ai Gmail` count as `mcp__claude_ai_Gmail__a` and
    `mcp__claude_ai_Gmail__bb`, each plus one character, times 0.6, rounded; with 59 instruction tokens, 59 more.
  - `connectorsTurnedOffIsSaid`: `effective.disableClaudeAiConnectors == true` gives the note
    `The settings of Claude Code turn claude.ai connectors off (disableClaudeAiConnectors).`
  - `aListWithoutPublishingStillOffersIt`.
- [ ] Run `swift test --filter ClaudeServersTests`: fails to compile.
- [ ] Implement. `Purpose.servers` launches with `{"disableAllHooks":true}`, `--no-session-persistence`, nothing denied,
  no `ENABLE_CLAUDEAI_MCP_SERVERS`, and `CLAUDE_CODE_ARTIFACT=1`. It asks `mcp_status` every 100 ms until a connector is
  named (skipped when the note applies) and none is `pending`, at most 10 s, then closes. Instruction tokens come from
  `mcpInstructions` in a session's `get_context_usage`, by server name. `Publish pages` uses the measured 7,900.
- [ ] Run the filter, then `ClaudeContextTests` and `ClaudeControlTests`: pass.

### Task 4: Codex, both ways

**Files:** Create `Packages/Sources/CodexEngine/CodexServers.swift`,
`Packages/Tests/CodexEngineTests/CodexServersTests.swift`. Modify `CodexLiveSession.swift` (`openParams`, `CodexLists`),
`CodexUtility.swift`, `CodexEngine.swift`, `CodexEventMapper.swift` (`serverStatus`), `CodexSchemaTests.swift`.

**Interfaces, produced:**

```swift
enum CodexServers {
    static let apps = "codex_apps"
    /// `config`: the servers of `config/read` with their `enabled`; nil when it couldn't be read.
    static func config(for choices: ToolServerChoices?, config: [String: Bool]?) -> JSONValue
    static func list(status: [JSONValue], config: [String: Bool], home: Set<String>,
                     states: [String: ToolServer.State]) -> [ToolServer]
}
```

- [ ] Write the tests:
  - `onlyNamesInTheConfigAreSent`: choices off for `vmpal` and `gone`, config `["vmpal": true]`: exactly
    `["tools": ["update_plan": ["enabled": true]], "mcp_servers": ["vmpal": ["enabled": false]]]`.
  - `appsAreTheirOwnSwitch`: `codex_apps` off gives `"features.apps": false`, and no `mcp_servers` entry for it.
  - `nothingChosenSendsTodaysConfig`: nil, empty, or an unread config gives `CodexLiveSession.threadConfig`.
  - `aPluginsServerIsFixed`: with a `pluginId`: `canSwitch == false`. `codex_apps` is `ChatGPT apps`, from `ChatGPT`.
  - `theConfigDecidesTheRule`: `enabled: false` gives `startsOn == false`, still switchable.
  - `aProjectsServerIsNotInTheHomeConfig`: source `.project`.
  - `startupDecidesTheState`: `starting`, `ready`, `failed`, and `failed` with `reauthenticationRequired`.
  - `openSendsIt`: `thread/start`, `thread/resume` and `thread/fork` each carry the merged config.
- [ ] Run `swift test --filter CodexServersTests`: fails to compile.
- [ ] Implement. `CodexLists` keeps each server's name and `enabled` only. The full list asks `config/read` for the
  folder and for the home folder, and `mcpServerStatus/list` with `detail: "toolsAndAuthOnly"`, on the utility
  connection. The live session remembers the last startup status by name. Codex gives no estimate.
- [ ] Add `mcpServerStatus/list` to `CodexSchemaTests.sent`. Run the filter, `CodexLiveSessionTests` and
  `CodexSchemaTests`: pass.

### Task 5: The list in the workspace, and a change in an open session

**Files:** Create `Packages/Sources/ShuttleCore/Workspace/ToolServerStore.swift`. Modify `WorkspaceServers.swift`,
`Workspace.swift` (`Hosted`, `suspendSessions`, `observe`), `SessionController.swift`. Tests:
`WorkspaceServersTests.swift`, `Packages/Tests/ShuttleCoreTests/ToolServerStoreTests.swift`.

**Interfaces, produced:**

```swift
// Workspace
public func toolServers(of engine: EngineID, in folder: URL?) -> ToolServerList?    // nil folder: sessions without one
public func refreshToolServers(of engine: EngineID, in folder: URL?) async   // nothing when read in the last 10 min
public func setToolServer(_ server: ToolServer, on: Bool, in ref: SessionRef) async
public func waitsToRestart(_ ref: SessionRef) -> Bool
// SessionController
func setToolServers(_ choices: ToolServerChoices)
var offToolServers: (() -> Set<String>)?     // asked at every open, as `family` is
var onOpened: (() -> Void)?
public func liveToolServers() async -> [ToolServer]?
```

- [ ] Write `ToolServerStoreTests`: `tool-servers.json` by engine and `FolderPath.key` comes back; an error text and a
  state never reach the file; an unreadable file is set aside, as in `CatalogStoreTests`.
- [ ] Write in `WorkspaceServersTests`, with `SuspendFakeSession`:
  - `anIdleSessionOnlyStoresIt`: no process: none starts, the next open's request has the choice.
  - `aQuietSessionOpensAgainAtOnce`: one close, a second open that resumes the same id with the choice, without a send.
  - `aRunningReplyIsLeftAlone`: `waitsToRestart` is true, no close until the turn ends, then one.
  - `aBackgroundTaskHoldsIt`, and its end without a turn starts the restart a minute later, not at once.
  - `anOpenCardHoldsIt`.
  - `twoSwitchesMakeOneRestart`, the last choice in the request.
  - `aSwitchWhileOpening` and `aSwitchWhileSuspending`: the session ends up open with the choice, one extra open at
    most.
  - `aMessageDuringTheRestartIsSentOnce`, to the second process.
  - `aSwitchBackBeforeTheRestartCancelsIt`: the request equals what the process opened with: no close.
  - `aFailedReopenIsShown`: `lastError` is set and the session can still send.
  - `quittingWhileItWaits`: the stored settings have the choice.
  - `theListIsNotReadOnItsOwn`: making a workspace and starting a session asks the engine for no list.
- [ ] Run `swift test --filter "ToolServerStoreTests|WorkspaceServersTests"`: fails.
- [ ] Implement. `setToolServer` changes the request (so it is saved) and, with a process, sets `outdatedOpen` and a new
  `Hosted.reopens = openCount`, then calls `suspendOutdatedSessions()`. That is also called from `onOpened` and
  `onTasksChanged` while a session waits. After a suspend, a session whose `reopens` matched gets `beginStart()`. The
  follow-up wait in `canMoveToInstalledCLI` stays as it is. `offToolServers` are the listed servers that
  `isOn(in:)` calls off.
- [ ] Run the filter, then `SessionSuspendTests`, `WorkspaceUpdatesTests`, `SessionControllerTests`: pass.

### Task 6: The list on screen

**Files:** Create `Packages/Sources/ShuttleUI/Menus/ToolServerRows.swift`, `ToolServersMenu.swift`,
`Packages/Sources/ShuttleUI/Settings/ToolServersCard.swift`, `Packages/Tests/ShuttleUITests/ToolServerRowsTests.swift`.
Modify `PlusMenu.swift`, `ComposerMenuPanel.swift`, `CommandRouting.swift`, `Catalog.swift` (`CommandAction`),
`ClaudeBundledCatalog.swift`, `CodexCatalog.swift`, `AgentPane.swift`, `SettingsView.swift` (`AgentSettings`),
`WorkspaceSettings.swift`, `Shuttle/Views/MainWindow.swift`, `Shuttle/Views/SettingsRoot.swift`. Look:
`.superpowers/mockup/tool-servers.html`.

**Interfaces, produced:**

```swift
nonisolated struct ToolServerRows: Equatable {
    struct Row: Identifiable, Equatable {
        let server: ToolServer
        let isOn: Bool
        let trailing: String
        let help: String?
    }
    init(list: ToolServerList?, live: [ToolServer]?, choices: ToolServerChoices?, inSettings: Bool)
    let rows: [Row]
    let title: String      // "5 of 12 on"
    let cost: String?      // nil when no server has an estimate
}
// ComposerMenu.toolServers, PlusMenuItem.toolServers, CommandAction.openToolServers, CommandRoute.openToolServers
```

- [ ] Write `ToolServerRowsTests`:
  - `theOrder`: user, plugin, project, agent, account; by name without regard to case within each.
  - `theLiveStateWins`, `offServersComeFromTheFullList`, `onButMissingIsNotLoaded` (only once the live list has no
    `.connecting`).
  - `trailingText`: `1 tool`, `152 tools`, and each state's words; a failure's reason is in `help`.
  - `settingsLeavesProjectsOut`.
  - `theCost`: the servers that are on, rounded to the nearest 500 from 1,000 up, else to 100; Codex: nil.
- [ ] Write in `CommandRoutingTests`: `/mcp` routes to `.openToolServers` for both agents' catalogs, also when Claude's
  own list has a command `mcp`; `/mcp list` too. In `ComposerMenuTests` and `MenuKeysTests`: the new row after Add
  folder, with `/mcp` at its end, by keyboard. In `SettingsPaneTests`: the card is on both agents' panes.
- [ ] Run `swift test --filter
  "ToolServerRowsTests|CommandRoutingTests|ComposerMenuTests|MenuKeysTests|SettingsPaneTests"`: fails.
- [ ] Implement. The menu opens where the + menu does, stays open while switching, and closes with Esc or a click
  outside. Switches are real `Toggle`s with the server's name for VoiceOver; Up, Down and Space work. More rows than fit
  scroll. While the menu is open and a server is `.connecting`, the live list is asked every 500 ms; closed, nothing
  runs. Opening the menu or the pane calls `refreshToolServers`; without a saved list it shows a spinner.
- [ ] Run the filter: passes. Run `swift test`: all pass. Run `scripts/build.sh`: builds.

### Task 7: Checks, notes and performance

**Files:** Modify `RealClaudeTests.swift`, `RealCodexTests.swift`, `LiveClaudeTests.swift`, `LiveCodexTests.swift`,
`scripts/check-clis.sh` (`expected_lines`), `scripts/cli/claude_startup.py`, `docs/updating.md`,
`docs/notes/implementation-notes.md`, `docs/superpowers/specs/2026-12-19-shuttle-design.md` (the plugins non-goal).

- [ ] Free tests, each with its `REAL CLI` line:
  - Claude `theServersCanBeListedAndKeptOut`: a scratch project's stdio server is listed as `.project`, and denied it is
    gone. `artifactsCanBePublished` turns `Publish pages` on; a new `publishingIsOffByDefault` finds no such server.
  - Claude `connectorsCanBeChosen`, with `--setting-sources project,local`: two connectors of the account, one on: only
    that one is there. Without two connectors it prints that it had nothing to check.
  - Codex `theServersCanBeListedAndSwitched`: `CODEX_HOME` with one stdio server; listed, then off, then a thread that
    opens although a stored name is unknown.
- [ ] Live tests: `aServerTurnedOnAfterAResumeWorks` (Claude) and `liveAServerTurnedOnAfterAResumeWorks` (Codex): one
  word to remember, a restart with a scratch server on, one call to its tool, and the word comes back.
- [ ] Mirror `ENABLE_CLAUDEAI_MCP_SERVERS=false` and the missing `CLAUDE_CODE_ARTIFACT` in `claude_startup.py`. Add the
  coverage rows. Update the notes: Publishing pages, The first message waits for the tools, Idle shutdown, and a new
  "Tool servers" section.
- [ ] Run `scripts/check-clis.sh`, then `scripts/check-clis.sh --live`: no failure, nothing under `missing:`.
- [ ] Measure Shuttle Dev built from `main` and from this work, three runs each: launch to window, ⌘N to the first
  reply's start, memory of the app and of one idle Claude session, and the first request's tokens. Expect about 7,900
  fewer tokens and no other number worse beyond the runs' own spread. Write the numbers in the notes.
- [ ] In Shuttle Dev, with a real session of each agent: the mock-up's steps, a switch during a reply, a switch with a
  `sleep 60` running in the background, `/mcp`, Settings, light and dark, VoiceOver on the switches.

### Task 8: Chris's own settings (only with his yes, one by one)

- [ ] Ask whether to update his copy with `scripts/install.sh`. **It comes first:** once the setting below is gone, the
  Shuttle he has now would load all ten connectors in every session.
- [ ] With his yes, remove `"disableClaudeAiConnectors": true` from `~/.claude/settings.json`, and add
  `export ENABLE_CLAUDEAI_MCP_SERVERS=false` to his shell profile, after showing him both lines.
- [ ] Check: `claude mcp list` in a new Terminal lists no connector; a new session in Shuttle Dev has none, and Gmail
  works once switched on beside his own servers; a new session in the desktop app lists each connector once. If it lists
  them twice, put the setting back and tell him.

### Task 9: The website (only after Task 8, and only with his yes)

**Files:** Modify `website/whats-new.html`, `website/index.html`, `website/docs/1-content-strategy.md` ("Which features
lead"), `website/docs/4-process.md`.

- [ ] Measure the three numbers again on the installed version: nothing on, three connectors, all of them.
- [ ] Write the What's new entry and a place on the home page by the voice rules. The claim: the connectors are there
  when wanted and add nothing until then. Name the version, date and account the numbers come from.
- [ ] Look at both pages at 1440 and 390 wide, light and dark. Show Chris before anything is published.
