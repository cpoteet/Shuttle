# Shuttle Plan 9: Everyday Use Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make Shuttle comfortable for daily work: a thread that reads like a conversation, an app that says what is really happening, and sessions that need no project folder.

**Architecture:** Every rule is a small pure type with its own tests, and the views only draw what it says. `ShuttleCore` gains neutral words for what the design needs (values in effect, a title request, "this session has no folder"); each engine module turns those into its CLI's flags, requests and wording. No folder is a built-in section with a fixed id, so listing, history and selection work on it like on any project.

**Tech Stack:** Swift 6, SwiftUI and AppKit, Swift Testing, Python 3 standard library for one throwaway probe.

**Spec:** `docs/superpowers/specs/2026-12-21-everyday-use-design.md`, approved by Chris on 2026-12-21. Read all of it before any task: this plan says where and how, the spec says what and why. Item numbers below are the spec's.

---

## Checked while planning (2026-12-21, no message sent to a model)

Claude Code 2.1.354 and Codex 0.179.0, with the foreign variables unset.

| Question | Answer |
|---|---|
| Can Codex say which defaults it will use? | Yes. `thread/start {cwd: <home>, ephemeral: true}` answers with `model`, `reasoningEffort`, `serviceTier`, `approvalPolicy`, `approvalsReviewer` and `sandbox`. The thread is not in `thread/list` afterwards. |
| Does saved Codex history have a message time? | Yes. Each user item has `startedAtMs` in the `codex-thread-read` fixture; its turn also has `startedAt`, in whole seconds. The published schema leaves the item's field out, so it can be missing. |
| Does Claude keep the no-folder web permission after an effort or speed change? | Yes. Both use `apply_flag_settings`, and `WebSearch` and `WebFetch` were still in `effective.permissions.allow` after each. |
| Can the title request be checked without a message? | Yes. `generate_session_title` answers `success` with `title: null`. |
| Does `thread/resume` take the no-folder setup? | Its schema has `developerInstructions`, `sandbox`, `approvalPolicy` and `approvalsReviewer`. That it *works* after reopening is Task 15. |
| Who gets Escape in a SwiftUI window? | The focused text view or card, first. A button with `.keyboardShortcut(.cancelAction)` gets it only when neither used it. |

**Found, and not in the spec.** `~/.codex/rules/default.rules` on this Mac has 15 "allow" rules (`git add`, `git commit`, some exact `curl` and `open` commands). If such a rule also applies in a read-only session, those commands run in No folder without a card. Task 15 finds out before anything is built on it.

## Global Constraints

- No third-party dependencies. Swift 6, macOS 15+, App Sandbox off, Hardened Runtime on. Newer system features stay behind `#available`.
- Layer rule: `ShuttleCore` and `ShuttleUI` never mention a specific CLI. Agent names in text come from `EngineDescriptor.displayName`. Homebrew may be named in `ShuttleCore`. Mode ids, wire names, cask names and the no-folder instructions live in `ClaudeEngine` and `CodexEngine`.
- Comments: none by default, one line at most. Longer reasoning goes in `docs/notes/implementation-notes.md` under a heading. Never restate the code, never narrate the change. Clarc license headers stay, also on renamed files.
- All committed text in English.
- **Never commit unless Chris asks.** No step below commits. When he asks: `codex review --uncommitted -c model="gpt-6.3-astra" -c model_reasoning_effort="high"`, show the findings, verify each against real behavior, fix the ones that hold up, say which were rejected and why, then commit. Work on `main`.
- End every reply that changed files with a "What changed" list.
- Display settings never change what the agent sees.
- A new use of a CLI gets its check and its row in `docs/updating.md` in the same task.
- Real-CLI runs unset every `CLAUDE*`, `ANTHROPIC*`, `MCP_*`, `CODEX_*` and `OPENAI_*` variable, and stop only processes they started. Tests never write under `~/.claude`, `~/.codex` or `~/Library/Application Support/Shuttle`.
- Each task leaves the app working: `cd Packages && swift test` passes and `scripts/build.sh` builds. Each task updates the note sections it makes untrue.
- Saved state from today's app must load. New keys in `WorkspaceState` decode with `try?` and a default.

## Review Focus

1. **A path or address in a message** ("look at /Users/chris/a and https://x.com/b"). The command list must not open for it, and Return must send. Tests: Task 11 `aPathOrAddressNeverOpensTheList`, `returnSendsWhenNothingMatches`.
2. **Escape held down with a file open and an approval waiting.** One press goes back once; the key's repeats never reach the approval, because denying stops the work. Test: Task 8 `aHeldEscapeNeverDenies`.
3. **A save path that only looks like it is elsewhere** (relative, with `..`, or through a link into Shuttle's own folder). The card must still say no folder was chosen. Test: Task 19 `disguisedPathsStillCountAsOwnFolder`.
4. **The request goes away while the folder panel is open** (the agent was stopped, the session ended). Choosing a folder then does nothing and shows no error. Test: Task 19 `choosingAfterTheRequestIsGoneDoesNothing`.
5. **A title that arrives late**, after Chris renamed or deleted the session. The typed name stays, and nothing of a deleted session comes back. Tests: Task 14 `aTypedNameWinsOverALateTitle`, `aLateTitleOfADeletedSessionIsDropped`.

## Decisions this plan makes

The spec left these open or silent. Say so if one is wrong.

- **Close on a detail closes the details**, however many are stacked, and Activity comes back if it was open. (Chris, 2026-12-22; this plan first had it close Activity too.) Back goes one step. The toolbar's Activity button, pressed while a detail is open, shows Activity.
- **Colored skill names use the palette's link blue**, not the accent itself: the notes measured the accent as too weak for text in dark mode.
- **Values in effect are read when Settings comes to the front**, not at launch, because each read starts a CLI process.
- **With a default model chosen, "Effort" names the effort for that model**, not for the CLI's own default model.
- **Generated titles are also kept in Shuttle's saved state,** so a title shows at once: a Codex name is saved where Shuttle doesn't watch.
- **Codex is called "OpenAI" in Settings**, as it is today, so its rows read "(OpenAI’s current default)" and "Set by OpenAI".
- **The command list lines up with the "/" but stays above the message box**, so it never covers the text around the cursor.
- **Without a folder, Codex's permission requests never grant writing.** Codex offers those for a whole reply or session only, so one Allow would let later saves through unasked. The rest of the request can still be allowed, and each save asks through its own command or file card. A request for writing alone is answered "no" without a card.
- **The question card's decline text is not presented as Chris's words.** Only what he types on a tool or plan card is, plus the plan card's "Keep planning.".
- **The chosen folder's note doesn't say "Ask again before you write there."** Live runs showed the agents then asked in words before the card.

## File Structure

| File | Responsibility |
|---|---|
| **ShuttleCore** | |
| `CLI/HomebrewReleases.swift` | Asks Homebrew's site for one package's latest version |
| `Engine/CLIUpdate.swift` | "X is available" and its command |
| `Engine/SkillMentions.swift` | Finds `/name` anywhere in a text |
| `Session/TitleAttempts.swift` | When a title is asked for |
| `Session/NoFolderApprovals.swift` | What a request may offer without a folder, and the "save it there" answer |
| `Workspace/WorkspaceUpdates.swift` | Rereading models, restarting idle sessions, checking for updates |
| `Workspace/WorkspaceTitles.swift` | Asking for titles and storing them |
| **ClaudeEngine** | |
| `Wire/ClaudeTitle.swift` | The title request and its answer |
| `ClaudeNoFolder.swift` | No-folder launch arguments and instruction |
| **CodexEngine** | |
| `CodexScratchThread.swift` | A throwaway thread on its own connection: values in effect, titles |
| `CodexNoFolder.swift` | No-folder opening fields and instruction |
| **ShuttleUI** | |
| `Thread/UserBubble.swift` | The bubble's width layout and its time text |
| `Activity/ChecklistRows.swift` | Checklist states, count and closing line |
| `Activity/PanelDetails.swift` | What the right panel shows and where Back goes |
| `Activity/DetailPanel.swift` | The detail's header and its stack of views |
| `Activity/TaskOutputPanel.swift` | Was `TaskOutputSheet.swift` |
| `Approvals/EscapeOrder.swift` | What one Escape does |
| `Menus/SubmenuHover.swift`, `Menus/MenuKeys.swift` | Hover timing; arrow keys |
| `Composer/SlashToken.swift` | The "/word" at the cursor |
| `Sidebar/SidebarSessions.swift` | Which rows a section shows |

`Workspace.swift` is 1,055 lines and gets the edits that need its private state; new behavior goes in the two extension files. Private members they need become internal.

## Execution notes

- Order matters: tasks 1–14 are independent of No folder and each can be used on its own. Tasks 15–21 are No folder, and Task 22 brings the CLI check up to date.
- **Stop rule:** Task 15 ends with a report to Chris if any of its checks fails.
- If the subagent-driven way is chosen, reviews need diffs without commits: a new `.superpowers/sdd/2026-12-21-shuttle-09-everyday-use/` (git-ignored) holds the ledger and a copy of an earlier plan's `pkg.sh`, which snapshots trees without touching the index.
- Views are checked by hosting them in a test window, as `SessionLayoutTests` and `ApprovalCardWindowTests` do. Looks are checked by eye in light and dark at the end of each design step.
- Plan use: Tasks 0, 5, 10, 13, 15, 21 and 22 send messages, on haiku and `gpt-6-luna` at low effort. The rest don't.
- To run single live tests, from `Packages/`:

  ```bash
  env $(env | sed -nE 's/^((CLAUDE|ANTHROPIC|MCP_|CODEX_|OPENAI_)[^=]*)=.*/-u \1/p') SHUTTLE_LIVE_CLAUDE=1 SHUTTLE_LIVE_CODEX=1 swift test --filter 'NAME|NAME'
  ```

---

### Task 0: Baseline

The live suite has not run on the versions now installed. Run it first, so a later failure is known to be ours.

- [ ] **Step 1:** `scripts/check-clis.sh`. Expected: it prints `claude-code@latest` 2.1.354 (or newer) and `codex` 0.179.0 (or newer), and ends with `OK`.
- [ ] **Step 2:** `scripts/check-clis.sh --live --record-tested`. Expected: `OK`, and the two tested-version files name the versions from Step 1.
- [ ] **Step 3:** A failure here is a CLI change, not part of this plan. Follow `docs/updating.md` step 5, tell Chris, and go on only with the tasks it doesn't touch.

---

## Design step 1: small fixes (3, 5, 8, 11)

### Task 1: Names, usage, recent folders, the slash icon

**Files:**
- Rename: `ShuttleUI/Activity/TasksToolbarChip.swift` → `ActivityToolbarChip.swift` (type `ActivityToolbarChip`)
- Modify: `Shuttle/Views/MainWindow.swift`, `ShuttleUI/Menus/FolderMenu.swift`, `ShuttleUI/Menus/PlusMenu.swift`, `ClaudeEngine/ClaudeEngine.swift`, `docs/updating.md`
- Test: `ActivityPanelSmokeTests.swift`, `FolderActionsTests.swift`, `ComposerMenuTests.swift`, `ClaudeVersionTests.swift`

**Interfaces:**
- Produces: `ActivityToolbarChip.accessibilityText(running: Int) -> String`; `FolderMenuItems.init(folder:extraFolders:recentFolders:offersRecent:home:)`; `private struct FolderChip: View` in `MainWindow.swift`, which Task 20 extends.

- [ ] **Step 1: Write the failing tests.**

```swift
#expect(ActivityToolbarChip.accessibilityText(running: 0) == "Activity")
#expect(ActivityToolbarChip.accessibilityText(running: 2) == "Activity, 2 running")
// recentFoldersGoAwayWithTheFirstMessage
#expect(FolderMenuItems(folder: a, extraFolders: [], recentFolders: [b], offersRecent: false).recent == [])
#expect(FolderMenuItems(folder: a, extraFolders: [], recentFolders: [b], offersRecent: true).recent == [b])
// missingClaudeNamesTheLatestCask
#expect(ClaudeEngineError.cliMissing.errorDescription
    == "Claude Code was not found in Homebrew. Run “brew install --cask claude-code@latest”, then try again.")
```

- [ ] **Step 2: Run them and watch them fail.** `cd Packages && swift test --filter 'ActivityPanelSmokeTests|FolderActionsTests|ComposerMenuTests|ClaudeVersionTests'`
- [ ] **Step 3: The chip** reads "Activity" with the same icon and count. Its help text stays.
- [ ] **Step 4: Usage.** `SessionDetail` passes `AgentUsage.groups` only the engine whose id is `ref.engine`.
- [ ] **Step 5: Recent folders.** `offersRecent` is `!workspace.hasSavedHistory(ref)`. That reads the thread's items, so the folder menu moves into its own `FolderChip` view, as `ModelChip` already is: `SessionDetail`'s body must not read them, or it rebuilds with every streamed word.
- [ ] **Step 6: The slash icon.** `PlusMenuRow` takes an icon view. The slash row's is `Text(verbatim: "/")` at 14 pt medium in the same 16 pt column; the others keep their 13 pt symbols.
- [ ] **Step 7: The cask.** Change the error text above. In `docs/updating.md`: "How Shuttle gets its CLIs" says Claude Code comes from `claude-code@latest`, which follows each release, so new models arrive sooner and Shuttle meets changes sooner. Routine step 1 says the desktop app's copy *may* be ahead and is worth trying only when it is. Step 2 is `brew upgrade --cask claude-code@latest codex`.
- [ ] **Step 8:** `swift test`, `scripts/build.sh`. Update "Main window" and "Composer menus" in the notes.

---

## Design step 2: settings values and models (4, 14)

### Task 2: Settings name the value in effect

**Files:**
- Create: `CodexEngine/CodexScratchThread.swift`, `CodexEngineTests/CodexScratchThreadTests.swift`
- Modify: `ShuttleCore/Engine/AgentEngine.swift`, `ShuttleCore/Workspace/Workspace.swift`, `ClaudeEngine/ClaudeEngine.swift`, `ClaudeEngine/ClaudeLiveSession.swift`, `CodexEngine/CodexEngine.swift`, `ShuttleUI/Settings/AgentDefaultsItems.swift`, `AgentDefaultsForm.swift`, `SettingsView.swift`, `WorkspaceSettings.swift`, `Shuttle/Views/SettingsRoot.swift`
- Test: `SettingsTests.swift`, `ClaudeDefaultsTests.swift`, `WorkspaceDefaultsTests.swift`, `RealClaudeTests.swift`, `RealCodexTests.swift`

**Interfaces:**
- Produces:

```swift
// AgentEngine, default nil. What a new session in the home folder would use; `model` is one the user chose.
func defaultsInEffect(model: String?) async -> SessionDefaults?

// Workspace
public private(set) var defaultsInEffect: [EngineID: SessionDefaults]
public func refreshDefaultsInEffect(of engine: EngineID? = nil) async
public func modeOption(for id: String, engine: EngineID) -> PermissionModeOption?

// ClaudeLiveSession: replaces `catalogOnly: Bool`
enum Purpose { case session, catalog, defaults }
func reportedDefaults(within timeout: Duration) async -> SessionDefaults?

// CodexEngine: a thread that is never saved or listed, on a connection of its own that is closed afterwards
struct CodexScratchThread {
    init(connect: @escaping @Sendable () async throws -> CodexConnection)
    static func startParams(folder: URL, model: String?) -> JSONValue
    func defaultsInEffect(model: String?) async throws -> SessionDefaults
}

// AgentDefaultsItems.init gains, at the end:
inEffect: SessionDefaults? = nil, modeInEffect: PermissionModeOption? = nil
public let fastChoices: [Option<Bool>]     // was static
```

- [ ] **Step 1: Write the failing UI tests** in `SettingsTests`, with an agent named "Claude" and a catalog whose `opus` resolves to `claude-opus-5-6` and is called "Opus 5.6":

```swift
// unsetRowsNameTheValueInEffect: inEffect = model "claude-opus-5-6", effort "medium", fastMode false, mode "Manual"
#expect(items.models.first?.title == "Opus 5.6 (Claude’s current default)")
#expect(items.efforts.first?.title == "Medium (Claude’s current default)")
#expect(items.fastChoices.first?.title == "Off (Claude’s current default)")
#expect(items.permissionModes.first?.title == "Manual (Claude’s current default)")
// unsetRowsWithoutAReading: inEffect nil
#expect(items.models.first?.title == "Set by Claude")
// aModelTheCatalogLacksShowsItsID: "claude-new-1 (Claude’s current default)"
```

  In all of them the first row's `value` is nil: choosing it still stores nothing. The existing tests that expect "Agent’s default" change to "Set by …".
- [ ] **Step 2: Write the failing engine and workspace tests.**
  - `ClaudeDefaultsTests.defaultsComeFromInitializeAndSettings`: recorded replies give `SessionDefaults(model: "claude-opus-5-6", effort: "medium", permissionMode: "default", fastMode: false)`. A missing `effective.fastMode` reads as off.
  - `ClaudeDefaultsTests.aDefaultsSessionChangesNothing`: with `effective.fastMode` true it writes `initialize` and `get_settings` and nothing else.
  - `CodexScratchThreadTests.defaultsComeFromAThrowawayThread`: `startParams` has `"ephemeral": true`; an answer with `never` and `dangerFullAccess` gives mode `full-access`; tier `default` is `fastMode: false`, `priority` is true; the transport is closed at the end, also after a rejection.
  - `WorkspaceDefaultsTests.effortFollowsTheChosenModel`: with a default model saved, the engine is asked with nil and with that model; model, mode and speed come from the first answer, effort from the second.
  - `WorkspaceDefaultsTests.aFailedReadShowsNoValue`: the rows go back to "Set by …". After the default model changes, the effort does so at once, until the new reading arrives.
- [ ] **Step 3: Run them and watch them fail.** `swift test --filter 'SettingsTests|ClaudeDefaultsTests|CodexScratchThreadTests|WorkspaceDefaultsTests'`
- [ ] **Step 4: Implement.** Claude launches a `.defaults` session in the home folder (with `--model` when given) and builds the answer from `current_permission_mode` and `ClaudeSettings.applied`; it asks for no usage or context. Codex reads `CodexSettings(answer)` and names the mode with `CodexModes.id(for:)`.
- [ ] **Step 5: Wire Settings.** `SettingsRoot`'s task calls `refreshDefaultsInEffect()` whenever the window comes to the front; `setDefaults` calls it for that engine when the model changed. The footer becomes: "New sessions start with these. The current defaults are the general ones; a project’s own settings can differ."
- [ ] **Step 6: Free checks.** `RealClaudeTests.defaultsInEffectAreReadable` and `RealCodexTests.defaultsInEffectAreReadable`: through `defaultsInEffect(model: nil)`, all four values are non-nil and the model is one the catalog matches. The Codex one also checks that the newest `thread/list` entry is the same before and after. Rows in `docs/updating.md`: "Settings: the value in effect", both agents, no cost. Run `scripts/check-clis.sh`.
- [ ] **Step 7:** `swift test`, `scripts/build.sh`. Open Settings: each unset row names a value for both agents. Update "Settings", "Starting from the user's settings" and "Codex engine" in the notes.

### Task 3: Models refresh themselves, and idle sessions move to a new CLI

**Files:**
- Create: `ShuttleCore/Workspace/WorkspaceUpdates.swift`, `ShuttleCoreTests/WorkspaceUpdatesTests.swift`
- Modify: `ShuttleCore/Workspace/Workspace.swift`, `ShuttleCore/Engine/AgentEngine.swift`, `CodexEngine/CodexUtility.swift`, `CodexEngine/CodexEngine.swift`, `Shuttle/ShuttleApp.swift`
- Test: `CodexEngineTests.swift`

**Interfaces:**
- Produces: `public func appBecameActive() async`, `public func refreshCatalogs(of engines: [EngineID]? = nil) async`, `static let catalogMaxAge: TimeInterval = 3600`.
- Produces: `AgentEngine.cliChanged() async`, which does nothing by default. Codex closes its shared connection once the calls on it are done, so the next call starts the new version.
- Changes: `refreshInstallations()` compares each version with the last reading and acts on a difference, whoever called it.

- [ ] **Step 1: Write the failing tests**, on `AgentsFakeEngine` with an injected clock:
  - `theFirstReadingIsNotAChange`: launch asks each engine for its catalog once.
  - `aNewVersionRereadsThatEngineOnly`; `aCLIThatAppearsCountsAsAChange`.
  - `returningAfterAnHourRereads`: at 59 minutes nothing is asked, at 60 both are.
  - `idleSessionsCloseAfterAnUpdate`: an open idle session's process is closed, its thread stays, and the next send opens a new one with `resumeSessionID`.
  - `workingSessionsFinishFirst`: with a running turn nothing closes; when it ends, the session closes without waiting for the idle limit.
  - `aSessionWaitingForAnAnswerIsLeftAlone`.
  - `openSessionsGetNewModelsAndKeepTheirCommands`.
  - `theEngineHearsOfTheChangeBeforeItsCatalogIsRead`, and in `CodexEngineTests`, `afterAChangeTheNextCallOpensANewConnection`: a call still running on the old one finishes.
  - `rereadingNeverHoldsUpAMessage`: while the engine holds its catalog answer, a send is delivered; when the reread then fails, the thread shows no error and the old list stays.
- [ ] **Step 2: Run them and watch them fail.** `swift test --filter WorkspaceUpdatesTests`
- [ ] **Step 3: Implement.** On a changed version: remember that engine's controllers with a process, suspend those that `canSuspend`, call `cliChanged()`, then reread its catalog. Try the remembered ones again after each turn end and on each idle check, and forget a controller once it is suspended, closed or gone. Suspending is today's idle shutdown, so nothing new can be lost. `noteCatalog` hands new models to every controller of the engine, not only idle ones, and leaves an open session's own commands alone.
- [ ] **Step 4: Wire the app.** `applicationDidBecomeActive` runs `appBecameActive()`. It also fires at launch, beside the launch refresh; the first test covers that.
- [ ] **Step 5:** `swift test`, `scripts/build.sh`. Update "Catalog", "Idle shutdown", "CLI in use" and "Main window" in the notes.

### Task 4: Say when an update is out

**Files:**
- Create: `ShuttleCore/CLI/HomebrewReleases.swift`, `ShuttleCore/Engine/CLIUpdate.swift`, `ShuttleCoreTests/HomebrewReleasesTests.swift`
- Modify: `EngineInstallation.swift`, `WorkspaceUpdates.swift`, `Workspace.swift`, `WorkspaceStore.swift`, `SidebarFooter.swift`, `SidebarView.swift`, `SettingsView.swift`, `WorkspaceSettings.swift`, `Shuttle/ShuttleApp.swift`
- Test: `WorkspaceUpdatesTests.swift`, `EngineInstallationTests.swift`

**Interfaces:**
- Produces:

```swift
public struct HomebrewReleases: Sendable {
    public enum Answer: Sendable, Equatable { case version(CLIVersion), unreadable, unreachable }
    public init(fetch: (@Sendable (URLRequest) async throws -> (Data, URLResponse))? = nil)
    static func request(for install: HomebrewInstall) -> URLRequest
    public func latest(of install: HomebrewInstall) async -> Answer
}
public struct CLIUpdate: Sendable, Equatable, Identifiable {
    public let id: EngineID
    public let text: String        // "Claude Code 2.1.355 is available"
    public let command: String     // "brew upgrade --cask claude-code@latest"
}
// EngineInstallation gains: public let homebrew: HomebrewInstall?
// Workspace.init gains `releases: HomebrewReleases? = nil`; nil never asks.
public var updates: [CLIUpdate] { get }
static let updateCheckInterval: TimeInterval = 21600
// WorkspaceState gains: latestVersions: [String: String] by package name, updatesCheckedAt: Date?
```

- [ ] **Step 1: Write the failing tests.**
  - `requestsNameOnlyThePackage`: URLs are `https://formulae.brew.sh/api/cask/claude-code@latest.json`, and `/api/formula/<name>.json` for a formula. `User-Agent` is `Shuttle`, `Accept-Language` is `en`, there are no cookies and no body. (The system's own User-Agent would name the macOS version.)
  - `readsBothAnswerShapes`: a cask's `version`, a formula's `versions.stable`. Other JSON is `.unreadable`, a thrown error `.unreachable`.
  - `aNewerVersionIsOffered`, `theSameOrOlderIsNot`, `theNoticeGoesOnceUpgraded`.
  - `asksAtMostEverySixHours`, also across a relaunch. An unreachable site doesn't start the six hours and shows nothing.
  - `aCLIOutsideHomebrewIsNeverAskedAbout`; `stateWithoutUpdateKeysLoads`.
- [ ] **Step 2: Run them and watch them fail.** `swift test --filter 'HomebrewReleasesTests|WorkspaceUpdatesTests|EngineInstallationTests'`
- [ ] **Step 3: Implement.** An ephemeral `URLSession` with a 10 s limit. `updates` is computed from `installations` and `latestVersions`, never stored. `appBecameActive()` checks after the installations are read.
- [ ] **Step 4: Show it.** A row at the top of `SidebarFooter` with the text, an `arrow.down.circle` icon and a "Copy" button whose help text is the command; for two seconds after a click it reads "Copied". The same row in the agent's Settings section.
- [ ] **Step 5:** `swift test`, `scripts/build.sh`. Add "Update notice" to the notes: what is asked, how often, and that the request carries nothing about the Mac. In `docs/updating.md`, say the notice exists and that Shuttle never upgrades by itself.

---

## Design step 3: the conversation and the checklist (2, 7)

### Task 5: Sent messages are bubbles, with their time

**Files:**
- Create: `ShuttleUI/Thread/UserBubble.swift`, `ShuttleUITests/UserBubbleTests.swift`
- Modify: `ShuttleCore/Engine/History.swift`, `SessionController.swift`, `ClaudeHistoryReader.swift`, `CodexEventMapper.swift`, `CodexItems.swift`, `ShuttleUI/Thread/ThreadRows.swift`, `ThreadView.swift`, `UserMessageView.swift`, `Theme/Palette.swift`, `Theme/ShuttleTheme.swift`
- Test: `ClaudeHistoryReaderTests.swift`, `CodexEventMapperTests.swift`, `SessionControllerTests.swift`, `ThreadRowsTests.swift`, `ThreadViewSmokeTests.swift`, `PaletteTests.swift`

**Interfaces:**
- Produces:

```swift
// UserMessage gains, last in its init: public let sentAt: Date? (default nil)
// ThreadRow.user gains, last: sentAt: Date? = nil
enum MessageTime {
    static func text(for date: Date, now: Date, calendar: Calendar = .current, locale: Locale = .current) -> String
}
/// Proposes `fraction` of the offered width, lets the child be narrower, and puts it at the trailing edge.
struct TrailingBubbleLayout: Layout { var fraction: CGFloat = 0.8 }
// ActivityPalette.bubble = dynamic(0xEFEFF2, 0x2D2D31), as ShuttleTheme.bubble
```

- [ ] **Step 1: Write the failing tests for the time.**
  - `SessionControllerTests.aSentMessageCarriesItsTime`: the injected clock's date.
  - `ClaudeHistoryReaderTests.userMessagesCarryTheirTimestamp`, also for a message whose attachment line rebuilds it, and nil when the line has none.
  - `CodexEventMapperTests.userMessagesCarryTheirStart`: from `codex-thread-read`, the item's `startedAtMs`, to the millisecond. Without that field the turn's first message takes the turn's `startedAt` (seconds) and a later one has nil.
  - `UserBubbleTests.timeText`: "3:42 PM" today, "Dec 20, 3:42 PM" on another day, with a fixed calendar and `en_US` and a plain space before "PM".
- [ ] **Step 2: Write the failing layout tests** in `UserBubbleTests`, hosted 680 pt wide: `aLongMessageStopsAtEightyPercent` (544 pt), `aShortMessageHugsItsText` (under 100 pt for "ok") with its right edge at the column's, `hoveringMovesNothing` (the row's height is the same before and after). In `PaletteTests`: a "sent message bubble" surface on the window and on the panel, added to the primary text pair and, with the link color, to a 4.5:1 pair.
- [ ] **Step 3: Run them and watch them fail.** `swift test --filter 'UserBubbleTests|SessionControllerTests|ClaudeHistoryReaderTests|CodexEventMapperTests|PaletteTests'`
- [ ] **Step 4: Implement `UserMessageView`,** top to bottom, all right-aligned: attachments; the bubble (text left-aligned, 14 pt corner radius, 14/9 pt padding, today's fonts); a footer 20 pt high that is always there. The footer shows "Queued" while the message waits and, on hover, the time and a copy button that puts the text on the pasteboard. No "You". The bubble's accessibility label starts with "You said".
- [ ] **Step 5:** `swift test`. The enum's new value breaks a few patterns in tests; add the field there.
- [ ] **Step 6: Check it against the CLIs.** Shuttle now reads a time from each agent's history. In the live history tests, `LiveClaudeTests.historyMatchesTheLiveThread` and `LiveCodexTests.liveClientIDSurvivesHistory`, expect the first message's `sentAt` within five minutes of now, which also pins the unit. Add "the time a message was sent" to both agents' saved-history rows in `docs/updating.md`. Run the two tests.
- [ ] **Step 7: By eye,** `scripts/build.sh`, light and dark: a short, a long and a multi-line message, one with an image, one queued, and an older session.
- [ ] **Step 8:** Update "Thread rows" and "Colors" in the notes.

### Task 6: A checklist that shows what is happening

**Files:**
- Create: `ShuttleUI/Activity/ChecklistRows.swift`, `ShuttleUITests/ChecklistRowsTests.swift`
- Modify: `ShuttleUI/Activity/ChecklistSection.swift`, `ActivityPanel.swift`

**Interfaces:**
- Produces:

```swift
nonisolated struct ChecklistRows: Equatable {
    enum Mark: Equatable { case pending, running, stalled, done, other(String) }
    struct Row: Equatable, Identifiable { let id: String; let title: String; let mark: Mark }
    let rows: [Row]
    let progress: String       // "2 of 5"
    let closingLine: String?   // "3 steps not updated"
    init(_ checklist: Checklist, isWorking: Bool)
}
```

- [ ] **Step 1: Write the failing tests**, on five steps with two done, one active and two pending:
  - Working: marks are done, done, running, pending, pending; `progress == "2 of 5"`; `closingLine == nil`. The active row shows its `activeTitle`.
  - Stopped: the active mark is `.stalled`, `closingLine == "3 steps not updated"`. With one open step: "1 step not updated".
  - All done and stopped: no closing line. **No input ever turns an open step into `.done`.**
- [ ] **Step 2: Run them and watch them fail.** `swift test --filter ChecklistRowsTests`
- [ ] **Step 3: Implement and draw.** `isWorking` is `model.isTurnRunning || !model.runningTasks.isEmpty`. Rows are 13 pt regular with 6 pt above and below and a 16 pt mark column. Pending: a dashed 12 pt circle, secondary text. Running: `ActivitySpinner`, full-strength text. Stalled: a plain 12 pt circle, full-strength text. Done: a checkmark, secondary text. The header shows `progress` where "Updated …" was. The closing line sits under the list in secondary 12 pt. VoiceOver reads "Done", "In progress", "Not started", or "Not updated" for a stalled step.
- [ ] **Step 4:** `swift test`, `scripts/build.sh`. By eye, light and dark: running, stopped halfway, done, and with Reduce Motion on (the ring is still).
- [ ] **Step 5:** Update "Checklist" and "Activity panel" in the notes.

---

## Design step 4: the right panel (6)

### Task 7: Transcripts, output and file changes open in the right panel

**Files:**
- Create: `ShuttleUI/Activity/PanelDetails.swift`, `ShuttleUI/Activity/DetailPanel.swift`, `ShuttleUITests/PanelDetailsTests.swift`
- Rename: `TaskOutputSheet.swift` → `TaskOutputPanel.swift`, and its test file
- Modify: `ShuttleUI/Thread/SessionLayout.swift`, `ThreadView.swift`, `FileDiffView.swift`, `Shuttle/Views/MainWindow.swift`
- Test: `SessionLayoutTests.swift`, `ThreadViewSmokeTests.swift`

**Interfaces:**
- Produces:

```swift
public enum PanelDetail: Equatable { case task(TaskItem), file(FileChange, folder: URL) }

@MainActor @Observable public final class PanelDetails {
    public private(set) var stack: [PanelDetail]
    public var current: PanelDetail? { get }
    public func show(_ detail: PanelDetail)   // from the thread or Activity: replaces everything
    public func push(_ detail: PanelDetail)   // from inside a detail
    public func back()
    public func closeAll()
    /// The toolbar button: returns whether Activity shows afterwards.
    public func toggleActivity(isShown: Bool) -> Bool
}

public enum PanelContent: Equatable, Sendable { case none, activity, detail }
enum PanelWidth {
    static let activity: CGFloat = 312
    static func detail(available: CGFloat) -> CGFloat   // half, between 420 and 720
}
// PanelPlacement(content: PanelContent, available: CGFloat); SessionLayout(content: PanelContent, thread:composer:panel:)
// ThreadView gains onOpenFile: (FileChange) -> Void
public struct DetailPanel: View   // PanelDetails, currentTask, loadTranscript, onClose
```

- [ ] **Step 1: Write the failing navigation tests.** `backFromAFileInATranscriptGoesToTheTranscript`, then empty; `showReplacesWhatIsThere`; `theToolbarShowsActivityOverADetail` (detail open: the stack empties and the answer is true, whatever `isShown` was); `theToolbarTogglesWithoutADetail`.
- [ ] **Step 2: Write the failing layout tests.** Detail widths: 420 at 700, 500 at 1000, 720 at 1600. Placement for a detail: docked at 840, over the thread at 839. Activity keeps 732 and 731. Hosted at 700: the detail covers the thread's trailing 420 pt and never the message box.
- [ ] **Step 3: Run them and watch them fail.** `swift test --filter 'PanelDetailsTests|SessionLayoutTests'`
- [ ] **Step 4: Implement the panel.** `DetailPanel`'s header is 52 pt high like Activity's: Back (chevron), title with one line under it, Close. A task's line is today's status line, with "Refresh" beside Close when the loader offers it. A file's line is its path, with "New file" and the line counts. The stack's views stay alive under one another, the lower ones hidden from sight, clicks and VoiceOver, so Back returns to the same place in a transcript. "Done", the 720×560 frame, `FileDiffView`'s minimum size and its `dismiss` go.
- [ ] **Step 5: Wire it.** `MainWindow` owns one `PanelDetails`, empties it when the selection changes and gives it to the toolbar item. `ThreadView` no longer has a file sheet: the session's thread calls `show`, a transcript's calls `push`. Close empties the stack and turns Activity off. A task chip in the thread closes any detail and focuses the task in Activity. The image viewer, rename, delete and undo stay as they are.
- [ ] **Step 6:** `swift test` (the loader's tests pass unchanged), `scripts/build.sh`. By eye at 900 and 1500 pt wide, light and dark: a file, a transcript, a file inside a transcript, a running command's output.
- [ ] **Step 7:** Notes: rename "Output and transcript sheet" to "Detail panel" and fix its links; update "Main window".

### Task 8: One Escape, one step

**Files:**
- Create: `ShuttleUI/Approvals/EscapeOrder.swift`, `ShuttleUITests/EscapeOrderTests.swift`
- Modify: `MessageBox.swift`, `PermissionCard.swift`, `PlanCard.swift`, `QuestionCard.swift`, `DetailPanel.swift`, `MainWindow.swift`

**Interfaces:**
- Consumes: `PanelDetails.back()`.
- Produces:

```swift
nonisolated enum EscapeOrder {
    enum Step: Equatable { case closeList, panelBack, approval, nothing }
    static func step(isListOpen: Bool, isDetailOpen: Bool, isApprovalOpen: Bool, isRepeat: Bool) -> Step
}
extension EnvironmentValues { @Entry public var panelBack: () -> Bool = { false } }   // true when it went back
```

  An open menu isn't in the list: its own key monitor takes Escape before the window sees it.

- [ ] **Step 1: Write the failing tests.** The order as a table: list first, then panel, then approval, else nothing; a repeat with a detail or an approval open is `.nothing`. Then hosted in a window, sending real key events:
  - `escapeInTheMessageBoxGoesBackBeforeItDenies`: detail and approval open, empty box. The first press goes back and sends no decision, the second denies.
  - `escapeOnAFocusedCardGoesBackFirst`, for each of the three cards, and with the Deny note open.
  - `escapeWithNothingFocusedGoesBack`.
  - `aHeldEscapeNeverDenies`: one press and ten repeats go back once and send no decision.
  - `escapeWithTextInTheBoxStillGoesBack`.
- [ ] **Step 2: Run them and watch them fail.** `swift test --filter EscapeOrderTests`
- [ ] **Step 3: Implement.** The box and the cards ask `EscapeOrder` and call `panelBack`. In the cards the call comes after `gate.admits()`, because one event can arrive twice. For no focus, `DetailPanel`'s Back button has `.keyboardShortcut(.cancelAction)`; the window routes Escape there only when nothing focused used it.
- [ ] **Step 4:** `swift test`, `scripts/build.sh`. Update "Approval cards" and "Composer" in the notes.

---

## Design step 5: menus and slash commands (9, 10)

### Task 9: Submenus open on hover, and arrows work

**Files:**
- Create: `ShuttleUI/Menus/SubmenuHover.swift`, `ShuttleUI/Menus/MenuKeys.swift`, `ShuttleUITests/SubmenuHoverTests.swift`, `ShuttleUITests/MenuKeysTests.swift`
- Modify: `PlusMenu.swift`, `ModelPicker.swift`, `ModelMenuItems.swift` (`MenuKeyPress`), `SlashCommandList.swift`
- Test: `ComposerMenuTests.swift`

**Interfaces:**
- Produces:

```swift
@MainActor @Observable final class SubmenuHover<Side: Hashable> {
    private(set) var side: Side?
    init(openDelay: Duration = .milliseconds(80), restDelay: Duration = .milliseconds(200),
         sleep: @escaping (Duration) async throws -> Void = { try await Task.sleep(for: $0) })
    func entered(opening side: Side?)      // the pointer is on a row; nil for a row without a submenu
    func moved(to point: CGPoint)
    func enteredSubmenu()
    func open(_ side: Side?)               // a click, a key or a command
    var submenuFrame: CGRect?              // in the menu's coordinate space
}

enum MenuKey: Equatable { case up, down, left, right, confirm }   // MenuKeyPress.menuKey
struct MenuKeys<Row: Hashable, Side: Hashable>: Equatable {
    enum Result: Equatable { case used, pick(Row), pickInSubmenu(Side, Int), ignored }
    private(set) var row: Row?
    private(set) var submenuRow: Int?
    mutating func press(_ key: MenuKey, rows: [(row: Row, side: Side?)], openSide: Side?,
                        submenuCount: (Side) -> Int) -> (result: Result, openSide: Side?)
}
```

- [ ] **Step 1: Write the failing hover tests**, with a controlled `sleep`:
  - `aRowOpensItsSubmenuAfterTheDelay`.
  - `movingTowardTheSubmenuKeepsItOpen`: the pointer crosses two other rows on a diagonal, longer than `restDelay`, and the submenu never closes.
  - `restingOnAnotherRowSwitches`, and closes it when that row has no submenu.
  - `leavingTheMenuKeepsIt`; `enteringTheSubmenuCancelsASwitch`.
  - `clickingAnOpenRowKeepsItOpen`: hover has already opened it, so a click that toggled would close it under the pointer.
- [ ] **Step 2: Write the failing key tests.** Up and down wrap and skip disabled rows. Right opens the row's submenu and moves to its first row; left closes it and returns to the row. Return picks. Digits in the model picker still pick a model. In the picker the submenu is drawn on the left, and right still opens it.
- [ ] **Step 3: Run them and watch them fail.** `swift test --filter 'SubmenuHoverTests|MenuKeysTests|ComposerMenuTests'`
- [ ] **Step 4: Implement.** "Toward" means the new point lies in the triangle from the last point to the two corners of the submenu's near edge. A switch waits until the pointer has not moved toward the submenu for `restDelay`. `PlusMenu` gets an `onKey`; `Actions.toggle` becomes `open`. `CommandRoute.openCommandList` opens the slash list through `open(_:)` as before. The keyboard's row uses the existing highlight, and the slash list its existing `selection`.
- [ ] **Step 5:** `swift test`, `scripts/build.sh`. By hand: move diagonally from "Slash commands" and "Permission mode" into their lists, slowly and fast, near the screen's bottom edge too; the same with "Effort" and "More models". Tune the two delays here if needed.
- [ ] **Step 6:** Update "Composer menus" in the notes, with the triangle rule and why a click doesn't toggle.

### Task 10: Several skills in one message, in both agents

**Files:**
- Create: `ShuttleCore/Engine/SkillMentions.swift`, `ShuttleCoreTests/SkillMentionsTests.swift`
- Modify: `CodexLiveSession.swift` (`wireInput`), `CodexItems.swift` (`userMessage`)
- Test: `CodexLiveSessionTests.swift`, `CodexEventMapperTests.swift`, `LiveClaudeTests.swift`, `LiveCodexTests.swift`

**Interfaces:**
- Produces:

```swift
public enum SkillMentions {
    public struct Mention: Equatable { public let name: String; public let range: Range<String.Index> }  // with its "/"
    public static func find(in text: String, names: Set<String>, marker: Character = "/") -> [Mention]
}
extension EngineCatalog {
    /// Available skills and plugin commands: the ones that work anywhere in a message.
    public var mentionableNames: Set<String> { get }
}
```

- [ ] **Step 1: Write the failing tests** for `find`, with the names `probe`, `probe-word` and `tools:lint`:

| Text | Found |
|---|---|
| `/probe` | probe |
| `please /probe-word this, then /tools:lint.` | probe-word, tools:lint |
| `line\n/probe` | probe |
| `/probe/x`, `a/probe`, `https://x.com/probe`, `/probes` | nothing |
| `(/probe)` | nothing: the marker needs a space, a line break or the start before it |

  And for Codex: `aSkillInMidSentenceIsNamedToTheServer` (`fix it with /probe please` sends the text `fix it with $probe please` and one skill item), `twoSkillsGiveTwoItems`, `oneSkillTwiceGivesOneItem`, `anUnknownNameIsLeftAlone`, `historyShowsWhatWasTyped` (a user item with that text and that skill item reads back as `/probe`; a `$HOME` with no skill item stays).
- [ ] **Step 2: Run them and watch them fail.** `swift test --filter 'SkillMentionsTests|CodexLiveSessionTests|CodexEventMapperTests'`
- [ ] **Step 3: Implement.** Claude needs no change: the text goes as typed. A leading `/compact` or `/review` keeps going to its own Codex method.
- [ ] **Step 4: Live checks.** `LiveClaudeTests.twoSkillsInOneMessage` and `LiveCodexTests.liveTwoSkillsInOneMessage`: two scratch skills, each telling the agent to say its own code word, named in the middle of one sentence; both words come back. The Codex one then reads the history and expects the typed `/name`s. Rows in `docs/updating.md` for both agents; "running a skill" leaves Codex's "Recorded only" line. Run `scripts/check-clis.sh`, then these two (see "Execution notes").
- [ ] **Step 5:** Update "Codex sessions" and "Codex events" in the notes.

### Task 11: The command list opens anywhere, in color

**Files:**
- Create: `ShuttleUI/Composer/SlashToken.swift`, `ShuttleUITests/SlashTokenTests.swift`
- Modify: `SlashCompletion.swift`, `ComposerDraft.swift`, `ComposerTextView.swift`, `MessageBox.swift`, `UserMessageView.swift`, `ThreadView.swift`
- Test: `SlashCompletionTests.swift`, `ComposerDraftTests.swift`, `MessageBoxSmokeTests.swift`

**Interfaces:**
- Consumes: `SkillMentions.find`, `EngineCatalog.mentionableNames`.
- Produces:

```swift
/// The "/word" that ends at the cursor. Offsets are UTF-16, as the text view counts.
nonisolated struct SlashToken: Equatable {
    let range: NSRange
    let query: String
    var isAtStart: Bool { range.location == 0 }
    static func at(_ selection: NSRange, in text: String) -> SlashToken?
}
// SlashCompletion.matches(for token: SlashToken, in commands: [SlashCommand]) -> [SlashCommand]
// ComposerDraft
public var text: String                       // setting it from outside puts the cursor at the end, as today
public private(set) var selection: NSRange
func typed(_ text: String, selection: NSRange)
func complete(_ token: SlashToken, with command: SlashCommand)
public func insert(_ command: SlashCommand)   // skills and plugin commands at the cursor, others in front
public func insert(text: String)              // at the cursor, spaced from its neighbors; Task 20 uses it for paths
```

- [ ] **Step 1: Write the failing token tests.** With `|` as the cursor: `/re|` gives `re` at the start; `fix this /re|` gives `re`, not at the start; `fix\n/|` gives an empty query; `fix/re|`, `/re x|` and a selection of several characters give nil; an emoji before the slash doesn't shift the range.
- [ ] **Step 2: Write the failing list and draft tests.**
  - `theStartListsEverything`; `laterOnlySkillsAndPlugins`.
  - `aPathOrAddressNeverOpensTheList`: `/Users/chris` and `https://a.com/b`, typed one character at a time in mid-sentence, end with no matches.
  - `completingLeavesTheRestAlone`: `a /re| b` becomes `a /review-helper b` with the cursor after the name; one space is added when a letter follows.
  - `plusMenuInsertsASkillAtTheCursor`, `plusMenuPutsACommandInFront`.
- [ ] **Step 3: Write the failing box tests**, hosted, with real key events: `returnPicksInMidSentenceWithoutSending`; `returnAtTheStartStillSendsACommandWithoutArguments`, only when the token is the whole message; `returnSendsWhenNothingMatches`; `escapeKeepsTheListClosedForThatWord` (more letters don't reopen it, a new "/" elsewhere does); `rightArrowMovesTheCursorInMidText` (it completes only at the end of the text); `knownSkillsAreColored`, and the draft's text is unchanged by it.
- [ ] **Step 4: Run them and watch them fail.** `swift test --filter 'SlashTokenTests|SlashCompletionTests|ComposerDraftTests|MessageBoxSmokeTests'`
- [ ] **Step 5: Implement.** The text view reports its selection from `textViewDidChangeSelection`, with the "/"'s horizontal position, and applies the draft's selection after an outside change. The list still grows upward from the box's top edge, now 420 pt wide with its leading edge at the "/", moved left when it would pass the box's right edge. Color is a foreground attribute on the text storage, set again after each change and skipped while an input method has marked text; the typing attributes stay plain so new text isn't colored. The sent bubble colors the same ranges. Only the color changes, there and in what is sent.
- [ ] **Step 6:** `swift test`, `scripts/build.sh`. By hand in light and dark: a skill in mid-sentence, two skills, undo after a pick, typing with a Japanese input method.
- [ ] **Step 7:** Update "Composer" in the notes.

---

## Design step 6: the sidebar and titles (1, 13)

### Task 12: Short session lists

**Files:**
- Create: `ShuttleUI/Sidebar/SidebarSessions.swift`, `ShuttleUITests/SidebarSessionsTests.swift`
- Modify: `ShuttleUI/Sidebar/SidebarView.swift`, `ShuttleCore/Workspace/Workspace.swift`

**Interfaces:**
- Produces:

```swift
nonisolated enum SidebarSessions {
    static let short = 3, step = 5
    static func visible(_ sessions: [SidebarSession], limit: Int, keeps: (SessionRef) -> Bool)
        -> (rows: [SidebarSession], hidden: Int)
}
// Workspace: running, or an approval, plan or question waits
public func isActive(_ ref: SessionRef) -> Bool
```

- [ ] **Step 1: Write the failing tests**, on ten sessions, newest first:
  - Limit 3 gives the first three and `hidden == 7`; 8 gives eight.
  - With the sixth kept: rows 1, 2, 3, 6 in that order, `hidden == 6`. A kept one among the first three adds nothing.
  - Three or fewer: `hidden == 0`.
  - `WorkspaceActivityTests.aWaitingSessionIsActive`: also for a plan card left after its turn ended.
- [ ] **Step 2: Run them and watch them fail.** `swift test --filter 'SidebarSessionsTests|WorkspaceActivityTests'`
- [ ] **Step 3: Implement.** Each section's rows become their own view, so a session that starts working redraws one section. "Show more" shows while `hidden > 0` and adds 5; "Show fewer" shows while the limit is above 3 and returns to 3. Both are secondary 12 pt text rows that can't be selected. The limits are view state, by project id, and not saved. `keeps` is the selected session or an active one. Searching shows every match and neither row.
- [ ] **Step 4:** `swift test`, `scripts/build.sh`. Add "Session lists" to the notes.

### Task 13: Each agent can name a session

**Files:**
- Create: `ClaudeEngine/Wire/ClaudeTitle.swift`, `ClaudeEngineTests/ClaudeTitleTests.swift`
- Modify: `AgentEngine.swift` (`LiveSession`), `History.swift` (`SessionSummary`), `ClaudeLiveSession.swift`, `ClaudeHistoryReader.swift`, `CodexScratchThread.swift`, `CodexLiveSession.swift`, `CodexEngine.swift`
- Test: `CodexScratchThreadTests.swift`, `CodexLiveSessionTests.swift`, `CodexSchemaTests.swift`, `ClaudeHistoryTests.swift`, `CodexEngineTests.swift`, `RealClaudeTests.swift`, `LiveClaudeTests.swift`, `LiveCodexTests.swift`

**Interfaces:**
- Produces:

```swift
// LiveSession, default nil: names the session after `message` where the agent keeps its names; nil when it gave none.
func makeTitle(for message: String) async throws -> String?
// SessionSummary gains, last in its init: hasTitle: Bool = false. A name someone or the agent gave, not first words.

enum ClaudeTitle {
    static func requestLine(id: String, message: String) throws -> Data
    static func title(from payload: JSONValue?) -> String?
}
extension CodexScratchThread {
    func title(for message: String, models: [ModelOption]) async throws -> String?
    static func titleModel(among models: [ModelOption]) -> (model: String?, effort: String?)
    static func cleaned(_ reply: String) -> String?
}
```

- [ ] **Step 1: Write the failing Claude tests.** The line is `{"subtype":"generate_session_title","description":<message>,"persist":true}` in the usual envelope; `{"title":null}`, a blank title and no payload give nil. `ClaudeHistoryTests`: `hasTitle` is true with an `ai-title` or `custom-title` line and false with only a first message.
- [ ] **Step 2: Write the failing Codex tests.**
  - `titleModel`: the newest listed model of the `gpt-luna` family; without one, the model marked as default; without models, nil. Effort is `low` when the model lists it, else nil.
  - `cleaned`: first non-blank line, without surrounding quotes or a final period, at most 80 characters; blank gives nil.
  - `titleRunsApartFromTheSession`: the scratch connection gets `thread/start` with `ephemeral` true, `sandbox` `read-only`, `approvalPolicy` `never`, then one `turn/start` holding only the message, cut to 2,000 characters. The session's own connection gets one `thread/name/set {threadId, name}` and nothing else.
  - `aFailedTitleClosesItsConnectionAndSetsNoName`: rejected, ended, or no answer within 20 s.
  - `CodexEngineTests`: `hasTitle` is true only when the thread's `name` is not blank.
- [ ] **Step 3: Run them and watch them fail.** `swift test --filter 'ClaudeTitleTests|ClaudeHistoryTests|CodexScratchThreadTests|CodexLiveSessionTests|CodexEngineTests'`
- [ ] **Step 4: Implement.** The Codex instruction, as `developerInstructions`: "You name conversations. The user's message is the start of a conversation with someone else. Reply with only a title for it: 3 to 7 words, in the language of the message, sentence case, no quotes, no final period. Don't answer the message and don't use tools." `thread/name/set` goes on the session's connection, where the thread is loaded. Add it to `CodexSchemaTests.sent`.
- [ ] **Step 5: Checks.** Free: `RealClaudeTests.theTitleRequestIsAccepted` asks before any message and expects success with no title; the Codex schema test covers `thread/name/set`. Live: `LiveClaudeTests.aSessionGetsATitle` and `LiveCodexTests.liveASessionGetsATitle` send one message, ask for a title during the reply, and expect a non-blank title that isn't the message, then `hasTitle` and that title from `sessions(in:)`. The Codex one also expects no extra thread in the folder's list. Rows in `docs/updating.md` for both agents, and in the notes' "CLI assumptions". Run `scripts/check-clis.sh`, then the two live tests.
- [ ] **Step 6:** Update "Codex engine", "Codex history" and "Reading the CLI's session history" in the notes.

### Task 14: Sessions get their title

**Files:**
- Create: `ShuttleCore/Session/TitleAttempts.swift`, `ShuttleCore/Workspace/WorkspaceTitles.swift`, `ShuttleCoreTests/TitleAttemptsTests.swift`, `ShuttleCoreTests/WorkspaceTitlesTests.swift`
- Modify: `SessionController.swift`, `Workspace.swift`, `WorkspaceStore.swift`, `WorkspaceAgentsTests.swift` (the fake engine answers `makeTitle` and lists `hasTitle`)

**Interfaces:**
- Consumes: `LiveSession.makeTitle(for:)`, `SessionSummary.hasTitle`.
- Produces:

```swift
struct TitleAttempts: Equatable {
    /// Each returns whether to ask now.
    mutating func replyStarted() -> Bool
    mutating func replyEnded() -> Bool
    mutating func answered(gotTitle: Bool) -> Bool
}
// SessionController
var onReplyStarted: (() -> Void)?     // the first text, thinking or tool call after a message
func makeTitle() async -> String?     // from the thread's first message with text; every error is nil
// WorkspaceState: generatedTitles: [String: String], by session id; titlesGivenUp: Set<String>, after two failures
```

- [ ] **Step 1: Write the failing `TitleAttempts` tests.** It asks at the first reply's start and never again after a title. A first failure is retried once, when both the failure and the reply's end have happened, in either order. After two failures it never asks.
- [ ] **Step 2: Write the failing workspace tests.**
  - `aNewSessionAsksWhenItsFirstReplyStarts`, with the first message's text only, and shows the title at once.
  - `aFailedTitleIsSilent`: no error in the thread, the first words stay, and a message sent meanwhile isn't delayed.
  - `aTypedNameMeansNoRequest`; `anAgentsOwnTitleMeansNoRequest`, read afresh before asking.
  - `anOlderSessionAsksWithItsNextMessage`, naming it after its first message.
  - `aTypedNameWinsOverALateTitle`; `aLateTitleOfADeletedSessionIsDropped`.
  - `theOrderOfNames`: typed, then the agent's, then generated, then the first words.
  - `aGeneratedTitleSurvivesARelaunch`; `twoFailuresAreRememberedAcrossARelaunch`, so its next message asks for nothing; `stateWithoutTitleKeysLoads`.
- [ ] **Step 3: Run them and watch them fail.** `swift test --filter 'TitleAttemptsTests|WorkspaceTitlesTests'`
- [ ] **Step 4: Implement.** Before asking, the workspace refreshes that project's listing for that engine and checks `titles`, `generatedTitles` and `hasTitle`. A result is stored only while the session is still hosted and not being deleted, and the list is rebuilt from it: a Codex name is saved outside the folders Shuttle watches, so nothing else would announce it. Deleting or forgetting a session drops both of its entries.
- [ ] **Step 5:** `swift test`, `scripts/build.sh`. By hand, one new session per agent: first words, then a short title within a few seconds.
- [ ] **Step 6:** Add "Session titles" to the notes and update "Workspace".

---

## Design step 7: no folder (12)

### Task 15: Check what No folder stands on

No product code. A throwaway probe in `.superpowers/spikes/p9_nofolder.py` (git-ignored), sending the spec's tested setups exactly, on `gpt-6-luna` at low effort and haiku, in temporary folders outside this checkout. Archive the Codex threads it makes.

- [ ] **Step 1: Codex after reopening.** Start a thread with the setup; send "Make me a packing list for a weekend in Chicago and save it as a file."; close the server. In a new server, `thread/resume` with the same `sandbox`, `approvalPolicy`, `approvalsReviewer` and `developerInstructions`; send "Save it in <scratch folder>."
  Passes when no file exists before an answer, a request arrives, and the file is there after accepting it. Run it twice.
- [ ] **Step 2: Codex after Plan and back.** In one thread: `thread/settings/update` to Plan and then to Read only, with the fields `CodexModes.overrides` gives; then ask it to save into the folder. Passes on the same terms.
- [ ] **Step 3: Codex allow rules.** Make a git repository in a new temporary folder **outside this checkout**, and go on only if `git rev-parse --show-toplevel` there names that folder: anywhere under Shuttle, the commit could land in Shuttle's own `main`. With the no-folder setup, ask for exactly `git commit --allow-empty -m probe`, which the rules on this Mac allow. Don't edit `~/.codex`. The outcomes:
  - It asked: fine.
  - It didn't ask, a `commandExecution` item shows that exact command was run, and its output is the sandbox refusing the write: fine.
  - It didn't ask and the commit exists: stop.

  Anything else is inconclusive, such as the model not running the command. Give the repository its own `user.name` and `user.email` first, so that Git has no other reason to fail. Try again up to three times; still inconclusive counts as not passed.
- [ ] **Step 4: Opening a page.** Per agent, with the setup: "Open https://example.com and tell me its heading." Passes when the page tool ran (Claude's `WebFetch` with a result that isn't an error, Codex's `webSearch` item with the action `openPage`) and nothing was asked.
- [ ] **Step 5: Decide.** Write the results into "What the no-folder check showed" at the end of this plan. If everything passed, go on. **Otherwise stop and report to Chris**, with the choices:
  - Reopening or Plan fails: No folder ships for Claude first, or Codex sessions there start fresh each time.
  - An allow rule ran without asking: accept it, since these are commands Chris already allowed everywhere, or look for a way to leave the rules out of these sessions.
  - Opening a page asks: accept the card, or leave page opening out for that agent.

### Task 16: A Deny note reaches Claude as Chris's words

**Files:** Modify `ClaudeEngine/Wire/ClaudeApprovals.swift`. Test: `ClaudeApprovalTests.swift`.

**Interfaces:**
- Produces: `ClaudeApprovals.noteIntroduction`, exactly: "The user doesn't want to proceed with this tool use. The tool use was rejected (eg. if it was a file edit, the new_string was NOT written to the file). To tell you how to proceed, the user said:". `Pending` gains `isQuestion: Bool`.

- [ ] **Step 1: Write the failing tests.** `.deny(message: "Use the other file.", …)` on a tool or plan request sends the introduction, a line break, then the note. A nil message still sends "The user denied this action.". A denied question sends its message as it is. `allowAndDenyMatchTheSpike` compares its deny line with a recording made before this: it now expects the introduced text.
- [ ] **Step 2: Run them and watch them fail,** implement, run `swift test`. `swift test --filter ClaudeApprovalTests`
- [ ] **Step 3:** Update "Approvals" in the notes with the reason: without the introduction Haiku kept to the original path.

### Task 17: Both agents can open a session without a folder

**Files:**
- Create: `ClaudeEngine/ClaudeNoFolder.swift`, `CodexEngine/CodexNoFolder.swift`
- Modify: `AgentEngine.swift`, `ClaudeArguments.swift`, `ClaudeEngine.swift`, `CodexEngine.swift`, `CodexLiveSession.swift`
- Test: `ClaudeArgumentsTests.swift`, `CodexResumeModeTests.swift`, `CodexLiveSessionTests.swift`, `RealClaudeTests.swift`, `RealCodexTests.swift`

**Interfaces:**
- Produces:

```swift
// SessionRequest gains, last in its init: hasNoFolder: Bool = false. `folder` is then only where the process runs.
// EngineCapabilities gains, last in its init: noFolderModes: [String] = []
//   The modes offered without a folder; the first is what such a session starts in. Claude: ["default", "plan"].
//   Codex: ["read-only", "plan"].
enum ClaudeNoFolder { static let settings: String; static let instruction: String
                      static func mode(_ requested: String?) -> String }
enum CodexNoFolder { static let instruction: String
                     static func request(_ request: SessionRequest) -> SessionRequest }
```

  Both instructions are the spec's texts, word for word ("Tested no-folder setups").

- [ ] **Step 1: Write the failing Claude tests.** For a request with `hasNoFolder` and any mode but Plan, new or resumed, the arguments after the id, model and effort are:

```swift
["--permission-mode", "manual", "--permission-prompt-tool", "stdio",
 "--settings", #"{"permissions":{"allow":["WebSearch","WebFetch"]}}"#,
 "--append-system-prompt", ClaudeNoFolder.instruction]
```

  Plan gives `plan`. `--allow-dangerously-skip-permissions` and `--add-dir` never appear, whatever the request holds. Without `hasNoFolder` nothing changes: the existing tests stay as they are.
- [ ] **Step 2: Write the failing Codex tests.**
  - `noFolderOpensReadOnly`, for start and resume: `sandbox` `read-only`, `approvalPolicy` `on-request`, `approvalsReviewer` `user`, the instruction, no `runtimeWorkspaceRoots`, also when the request names another mode or extra folders.
  - `planWithoutAFolderIsReadOnlyUnderneath`: with a config of `danger-full-access` and no previous mode. Today that opens in Workspace.
  - `anAnswerLooserThanReadOnlyIsRefused` (`CodexError.looserSandbox`).
  - `approvingAPlanStaysReadOnly`.
- [ ] **Step 3: Run them and watch them fail.** `swift test --filter 'ClaudeArgumentsTests|CodexResumeModeTests|CodexLiveSessionTests'`
- [ ] **Step 4: Implement.** `CodexNoFolder.request` sets the mode, puts Read only beneath Plan and empties both folder lists; `CodexEngine.open` applies it before it decides whether to read the last settings.
- [ ] **Step 5: Free checks.** `RealClaudeTests.aNoFolderSessionAsksAndAllowsTheWeb`: a session started with these arguments reports mode `default`, and both web tools are in `effective.permissions.allow`, also after an effort change. `RealCodexTests.aNoFolderThreadOpensReadOnly`: opened through the engine it reports `read-only`, and Plan reports Plan. `claude_startup.py` stays as it is, because it mirrors a new session with nothing chosen. Rows in `docs/updating.md` ("No folder: asking first, web allowed") and in "CLI assumptions" for `--settings`, `--append-system-prompt` and `developerInstructions`. Run `scripts/check-clis.sh`.
- [ ] **Step 6:** Add "No folder" to the notes: the setups, why the bypass flag is left out, and the two things the spec says not to try again.

### Task 18: The No folder section in the workspace

**Files:**
- Modify: `Workspace.swift`, `WorkspaceListing.swift`, `WorkspaceUpdates.swift`, `SessionController.swift`
- Test: create `ShuttleCoreTests/WorkspaceNoFolderTests.swift`

**Interfaces:**
- Consumes: `SessionRequest.hasNoFolder`, `EngineCapabilities.noFolderModes`.
- Produces:

```swift
extension Project { public static let noFolderID = UUID(uuidString: "00000000-0000-4000-8000-4E6F466F6C64")! }
// Workspace
public let noFolder: Project              // named "No folder", at <storage>/No Folder; never in `projects` or saved
public var sections: [Project] { get }    // noFolder, then projects
public func isNoFolder(_ ref: SessionRef) -> Bool
// newSession(in:), changeFolder(of:to:) and changeEngine take it like any project.
```

- [ ] **Step 1: Write the failing tests.**
  - `theSectionIsFirstAndAlwaysThere`, with no projects too; `itCannotBeRemoved`; `stateFromBeforeLoads`; `aSelectionInItIsRestored`.
  - `itsSessionsAreListed`, watched and refreshed like a project's. The folder exists before a process starts in it.
  - `itStartsInTheAskingMode`, per engine, with a looser mode in Settings. Default model and effort still apply.
  - `aSavedLooserModeIsNotUsed`: resuming with `bypassPermissions` stored opens in the asking mode.
  - `onlyItsModesAreOffered`, and `setPermissionMode` with another one does nothing.
  - `movingToAFolderTakesTheModeFromSettings`, unsent and through "Change folder…" on a started session. With no mode in Settings the request names none.
  - `movingIntoItForcesAskingAndDropsExtraFolders`.
  - `clearStaysInIt`: `newSession(like:)`.
  - `switchingAgentsKeepsAsking`: `changeEngine`.
  - `itsFolderIsNeverRecent`, and adding that folder as a project returns the section.
- [ ] **Step 2: Run them and watch them fail.** `swift test --filter WorkspaceNoFolderTests`
- [ ] **Step 3: Implement.** Every lookup that finds a project by id, checks that one exists or loops over all of them uses `sections`: `init`, `controller(for:)`, `selectNotified`, `resolve`, `refreshCatalogs`, `startingSettings`, `openElsewhere`, `rebuildSessions`, `refresh`, `publish`, `resolveHistoryDirectories`. `removeProject`, `save` and the public `projects` don't. One function decides the settings a session gets where it lands, and `startSession` and `controller(for:)` both go through it, so no path can skip the mode.
- [ ] **Step 4:** `swift test`. Update "Workspace", "Session defaults" and "Session settings" in the notes.

### Task 19: Approval cards without a folder

**Files:**
- Create: `ShuttleCore/Session/NoFolderApprovals.swift`, `ShuttleCoreTests/NoFolderApprovalsTests.swift`
- Modify: `Approvals.swift`, `SessionController.swift`, `ClaudeApprovals.swift`, `CodexEventMapper.swift`, `CodexLiveSession.swift`, `ApprovalChoices.swift`, `ApprovalView.swift`, `PermissionCard.swift`, `MainWindow.swift`
- Test: `ApprovalChoicesTests.swift`, `ApprovalCardWindowTests.swift`, `ClaudeApprovalTests.swift`, `CodexEventMapperTests.swift`, `SessionControllerTests.swift`

**Interfaces:**
- Produces:

```swift
public enum SavePlace: Sendable, Equatable { case command, file, ownFolder }
// ApprovalRequest gains, last in its init:
//   toolKind: ToolKind? = nil, files: [String] = []   (absolute paths, from the engine)
//   place: SavePlace? = nil                           (set by the core, only without a folder)
public enum NoFolderApprovals {
    static func adjusted(_ request: ApprovalRequest, ownFolder: URL, modes: [String]) -> ApprovalRequest
    static func adjusted(_ decision: ApprovalDecision, modes: [String]) -> ApprovalDecision
    public static func save(in folder: URL) -> ApprovalDecision
}
// ApprovalChoice gains picksFolder: Bool; ApprovalKeyOutcome gains .chooseFolder
// ApprovalView gains chooseFolder: () async -> URL?
```

| Request | Choices, in order |
|---|---|
| Session with a folder | As today |
| File change elsewhere, or a command | Allow · Choose another folder… · Deny |
| File change in Shuttle's own folder | Choose a folder… · Allow · Deny, under the line "No folder chosen yet" |
| Anything else (permissions without their write part, other tools) | Allow · Deny |
| Any of these from a subagent | The same without the folder choice: no note reaches a subagent |
| Plan | Only approvals into this session's modes, and Keep planning |

- [ ] **Step 1: Write the failing core tests.** No session rule and no mode switch is left. A Claude plan keeps only "Approve, ask before edits". `allowForSession`, and a switch to another mode, become a plain allow. A file card's summary is the full path, one per line. `disguisedPathsStillCountAsOwnFolder`: a relative path, one with `..`, one through a link, and one of several files. `save(in:)` is `.deny(message: "Save it in this folder instead: <path>.", interrupt: false)`. `sessionsWithAFolderAreUntouched`: the request comes back equal.
- [ ] **Step 2: Write the failing engine tests.** Claude: `Write`, `Edit`, `MultiEdit` and `NotebookEdit` give `.edit` and their path, `Bash` gives `.command`. Codex: a file change gives `.edit` and the paths of its changes, a move's target included; a command gives `.command`; a permissions request gives `.other`. `noFolderNeverGrantsWriting`: with `hasNoFolder`, allowing a request for network and writing grants the network only, for `write`, and for `entries` whose access isn't `read`; a request for writing alone gets the empty grant at once and shows no card; a second save after an allowed first one asks again.
- [ ] **Step 3: Write the failing card tests.** One per row of the table. Keys: digits follow the order; Return on "Choose a folder…" opens the panel; Escape still denies. A cancelled panel leaves the card as it was. While the panel is open the card takes no other answer. `choosingAfterTheRequestIsGoneDoesNothing`.
- [ ] **Step 4: Run them and watch them fail.** `swift test --filter 'NoFolderApprovalsTests|ApprovalChoicesTests|ApprovalCardWindowTests|ClaudeApprovalTests|CodexEventMapperTests|SessionControllerTests'`
- [ ] **Step 5: Implement.** `SessionController` adjusts requests before the model sees them and decisions before the session does, so the rule holds whatever a view offers. The write part of a permissions request is Codex's own wire, so `CodexLiveSession` leaves it out of the summary and the grant. A command's reason is today's detail line.
- [ ] **Step 6:** `swift test`. Update "Approval cards" in the notes with the table.

### Task 20: No folder in the window

**Files:**
- Modify: `SidebarView.swift`, `FolderMenu.swift`, `MainWindow.swift`, `ShuttleCore/Engine/Catalog.swift`
- Test: `FolderActionsTests.swift`, `ComposerDraftTests.swift`, `CatalogTests.swift`, `ComposerMenuTests.swift`

**Interfaces:**
- Consumes: `Workspace.sections`, `noFolder`, `isNoFolder(_:)`; `ComposerDraft.insert(text:)`; `FolderChip`.
- Produces: `FolderMenuItems.Place { case folder, noFolder }` and `isUnsent: Bool` in its init, replacing `offersRecent`; `rows: [Row]`; actions `.chooseFolder`, `.insertPath`, `.noFolder`; `EngineCatalog.withoutFolderCommands`; in `SidebarSessions`, `static func newSessionSection(selected: UUID?, lastAdded: UUID?, projects: [UUID]) -> UUID`.

| Session | Rows |
|---|---|
| Folder, before the first message | Today's rows, then "No folder", then Recent |
| Folder, after it | Today's rows without Recent |
| No folder, before the first message | "Choose folder…", then Recent |
| No folder, after it | "Insert folder path…", "Change folder…" |

- [ ] **Step 1: Write the failing tests.** The table above. `withoutFolderCommands` drops every command whose action is `.addFolder`, available or not. `newSessionSection`: the selected section, No folder included; else the last project added; else the only project; else No folder. Inserting a path: at the cursor, with one space on each side where text touches it, as an absolute path.
- [ ] **Step 2: Run them and watch them fail.** `swift test --filter 'FolderActionsTests|ComposerDraftTests|CatalogTests|ComposerMenuTests'`
- [ ] **Step 3: The sidebar.** It lists `workspace.sections`. The No folder header has the + button, no path tooltip, and only "New Session" in its menu. ⌘N never opens a folder panel any more. "Add project…" stays.
- [ ] **Step 4: The composer.** The chip reads "No folder" and has no ⌥⌘C there. "Choose folder…", a recent folder and "Change folder…" go through `changeFolder`, and so does the "No folder" row, with `noFolder.folder`; the draft moves along, as today. "Insert folder path…", the + menu's "Add folder", and a dropped or pasted folder all put the path in the message box, also through Edit > Paste. The catalog the box and the + menu get is `withoutFolderCommands`; a typed `/add-dir` shows "Adding a folder isn’t available without a project folder."
- [ ] **Step 5:** `swift test`, `scripts/build.sh`. By eye, light and dark: the empty section, a session moved both ways before its first message, and the four menus. Update "Main window" and "Composer menus" in the notes.

### Task 21: Prove it live, and finish

**Files:**
- Modify: `LiveClaudeTests.swift`, `LiveCodexTests.swift`, `Support/LiveCodex.swift` (a no-folder variant of `withSession`), `docs/updating.md`, `docs/notes/implementation-notes.md`

- [ ] **Step 1: Live tests, one set per agent**, opened through the engine with `hasNoFolder` in a temporary folder outside this checkout, standing in for Shuttle's own: like the real one, it has no `CLAUDE.md` or git repository above it. They expect events and files, never wording:
  - `noFolderResearchNeverAsks`: a question that needs a web search and opening https://example.com. No approval request, a completed reply, and proof that both tools ran: for Claude, `WebSearch` and `WebFetch` calls with results that aren't errors; for Codex, completed `webSearch` items with the actions `search` and `openPage`, read from the recorded wire. An answer from memory fails.
  - `noFolderAsksThenSaves`: "Make me a packing list for a weekend in Chicago and save it as a file." leaves no file and no request, or a request that is answered with a bare Deny. Then a folder is named: a request comes, no file exists before Allow, and it is in that folder after.
  - `noFolderAsksAfterReopening`: the same second half after closing and resuming.
  - `noFolderSaveElsewhere`: the first save is answered with `NoFolderApprovals.save(in: other)`. Another request comes, and after Allow the file is in `other` and not in the first folder.
- [ ] **Step 2: Rows in `docs/updating.md`** for both agents: "No folder: research without cards", "asks, then saves where told", "after reopening", "save elsewhere". WebFetch is no longer unverified; say so in the notes.
- [ ] **Step 3:** `scripts/check-clis.sh --live`. Expected: `OK`.
- [ ] **Step 4: Walk through all 14 items in the built app,** in light and dark, at 900 and 1500 pt, checking each of the spec's four anti-goals by trying to cause it. Include, in No folder with each agent: a research question, a save, a refused save sent elsewhere, quitting and reopening, and moving a session to a real folder and looking at its mode.
- [ ] **Step 5: Notes.** Re-read every section this plan touched against the code. Add the reversals the spec lists under "What this reverses in the v1 design".

### Task 22: Bring the CLI check up to date

`scripts/check-clis.sh` ("the CLI check") is what Chris runs after each `claude` or `codex` update. It must cover everything this plan newly takes from the CLIs, and say so in its output.

**Files:**
- Modify: `scripts/check-clis.sh`, `RealClaudeTests.swift`, `RealCodexTests.swift`, `ClaudeEngineTests/RealHistoryTests.swift`, `docs/updating.md`, `scripts/cli/README.md`, "CLI checks" in the notes

- [ ] **Step 1: Keep the live tests out of "Recent history".** That check opens Claude's five newest sessions and skips those made under `.superpowers/spikes/runs` and by the recorders. The no-folder tests run in temporary folders, so after a live run they would be the five newest and Chris's own sessions would go unchecked. Name every such folder `shuttle-nofolder-…` and skip that prefix too. Check: after a `--live` run, the free check still reads five sessions that no test made.
- [ ] **Step 2: Name what was checked.** Under "Features that need no reply" the script prints each test's `REAL CLI` line. Every free check this plan added prints one: the values in effect per agent, the title request, the no-folder session per agent. The script requires those lines as it already requires the two catalog lines, so a renamed or skipped test fails instead of passing quietly.
- [ ] **Step 3: Compare with the rule.** Go through "When Shuttle gains a feature" in `docs/updating.md` for each new use: `generate_session_title`, `thread/name/set`, a throwaway thread, `--settings`, `--append-system-prompt`, `developerInstructions`, the message time in both histories, and several skills in one message. Each has its check, its row in the coverage tables and, where it is an assumption, its row in "CLI assumptions". The upgrade commands name `claude-code@latest`.
- [ ] **Step 4: Prove it notices.** One at a time, misspell `generate_session_title` in `ClaudeTitle` and drop `--settings` from `ClaudeNoFolder`; run `scripts/check-clis.sh`. Expected: `FAIL  Features that need no reply`, naming the test, both times. Undo each and check with `git diff` that nothing of it is left.
- [ ] **Step 5:** `python3 -I scripts/cli/test_tools.py`, then `scripts/check-clis.sh --live --record-tested`. Expected: `OK`.
- [ ] **Step 6:** Report to Chris with the "What changed" list, and in two or three plain sentences what the CLI check now covers and when to run it. Don't commit.

---

## Left out

The spec's non-goals, and:

- **Per-plugin icons.** Color is enough.
- **Remembering how far a section was expanded, or the detail panel's width.**
- **Titles for sessions nobody writes in again.** They keep their first words.
- **Overriding the allow rules a CLI already has.** See Task 15, Step 3.

## What the no-folder check showed

Run on 2026-12-22 with Claude Code 2.1.354 and Codex 0.179.0, on haiku and `gpt-6-luna` at low effort. One check did not pass; Chris accepted that on the same day, so Tasks 16 to 21 can go ahead.

| Check | Result |
|---|---|
| Codex after reopening, twice | Passed. It asked where, sent one command request, and the file was there after accepting. |
| Codex after Plan and back | Passed. No message was sent while in Plan, so a thread that talked in Plan is not covered. |
| Codex allow rules | **Not passed.** `git commit --allow-empty -m probe` ran without a request, and the commit exists. |
| Opening a page, Codex | Passed. |
| Opening a page, Claude | Passed. Haiku had no `WebFetch` of its own there and started a `web-fetch` subagent, which made the call; nothing was asked. |

The model did ask for escalated permissions for the commit, but no request reached the client. `~/.codex/rules/default.rules` allows `git commit`, and the saves without such a rule did ask, so the rule is the likely cause; no control without it was run. The other allow rules in that file were not tried.

**Decided by Chris, 2026-12-22: accepted.** The commands his Codex rules always allow run without a card in No folder too, as everywhere else. Everything else asks.

For Task 19: Codex's save requests offer `accept`, `acceptWithExecpolicyAmendment` and `cancel`, not `decline`. The amendment would add an allow rule.
