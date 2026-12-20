# Shuttle Plan 4: Message Box and Menus Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The designed message box (+, text field, Send; folder chip, permission mode, context meter placeholder and model chip below it), the + menu, model picker and folder menu, attachments by menu, paste and drag, slash commands with autocomplete, and permission, question and plan cards that work like Claude Code's own prompts. These replace Plan 2's dev controls bar, approval card and plain message field. The sidebar also refreshes when the CLI's session files change.

**Architecture:** `ShuttleCore` gains agent-neutral types for models, commands, attachments, user messages, command output, fast mode and extra folders, plus richer approval kinds and decisions. A `Workspace` catalog caches each engine's models and commands. `ClaudeEngine` sends `initialize` when a process opens and maps its reply, encodes attachments as content blocks, and maps local-command output and the three history shapes of slash commands. `ShuttleUI` holds the message box, menus, approval cards and attachment views, with their choices in pure, tested types. The app wires them into `MainWindow`.

**Tech Stack:** Swift 6.4 toolchain, SwiftUI with AppKit where SwiftUI falls short (the text view, paste, FSEvents), macOS 15+, local Swift package (tools 6.2), swift-testing, ImageIO, CoreServices. Apple frameworks only.

**Spec:** `docs/superpowers/specs/2026-12-19-shuttle-design.md` (goals 3–6, "Interface", "Folders", "Switching models"). Mockup: https://claude.ai/artifact/KrqmjNF3zfkhRbWo3c8GBV, saved locally as `.superpowers/mockup/Main.dc.html` (git-ignored; colors, sizes and copy for the composer and the three menus are in it). Earlier plans: `docs/superpowers/plans/2026-12-19-shuttle-0{1,2,3}-*.md`. Captures: `docs/spikes/2026-12-claude-control-channel.md` **Q12 is this plan's capture section**; terminal prompt behavior: `docs/spikes/2026-12-claude-terminal-prompts.md`. Why the code is the way it is: `docs/notes/implementation-notes.md`. Clarc source: `~/Documents/Claude/Clarc` (`Packages/Sources/ClarcChatKit/InputBarView.swift`, `SlashCommandBar.swift`, `SlashCommandCatalog.swift`, `AttachmentPreviewItem.swift`, `ClarcCore/Models/Attachment.swift`).

## Global Constraints

- Folder `~/Documents/Claude/Shuttle`, git branch `main`. macOS 15.0 minimum; Swift 6 language mode; App Sandbox off; Hardened Runtime on. No third-party dependencies.
- **Layer rule:** `ShuttleCore`, `ShuttleUI` and the app never mention a specific CLI, its tool names, its flags or its wire format. Views may display names that came from an engine, never branch on them.
- **Comment rule (Chris):** no comment by default; add one only when naming and structure can't make the code clear. One line at most. Anything longer goes in `docs/notes/implementation-notes.md` under a heading, and the code may point at it in one line (`// See docs/notes/implementation-notes.md#attachments`). Never restate what the code does. Never narrate the change or the conversation ("new", "fixed", "as requested", "ported"). `// MARK: -` labels are fine. The Clarc origin header is exempt.
- **Clarc files:** a file copied or adapted from Clarc starts with `// Copied from Clarc (https://github.com/ttnear/Clarc), <Clarc path>, Apache License 2.0. Changed: <what, in a few words>.` Drop Clarc's terminal, shortcut, theme, focus-mode, Codex, GitHub, localization and font-size branches, and its slash-command manager (custom/hidden/modified commands).
- **No commits:** never commit, never change git state. Each task ends with "Report".
- **Real CLI data is off limits to tests:** no test reads, writes or deletes anything under the real `~/.claude`. Every history path takes an injectable root. Task 11's perf test reads only a copy under `.superpowers/` named by an env var.
- Real-CLI runs unset every `CLAUDE*`, `ANTHROPIC*` and `MCP_*` variable and run in scratch folders under `.superpowers/spikes/runs/`, on `--model haiku`.
- Display settings never change what the agent sees.
- Never pass the CLI's `permission_suggestions` back unchanged. Replies carry only rules rebuilt from known keys (`toolName`, optional `ruleContent`) with `behavior: "allow"` and `destination: "session"`, and only `setMode` entries Shuttle builds itself.
- Copy (mockup): placeholder "Ask for a change, or type / for commands"; + menu "Add files or photos" (⌘U), "Add folder", "Slash commands", "Permission mode"; modes "Manual" / "Asks before edits and most commands", "Accept edits" / "Edits project files without asking", "Plan" / "Explores and proposes a plan before editing", "Auto" / "A safety check reviews each action", "Bypass permissions" / "Runs everything without asking"; model chip "Opus 5.5 · High", "· Fast" when on; Fast row "Fast mode" / "Faster output, same model"; folder menu "Show in Finder", "Copy path" (⌥⌘C), "Open in Terminal", "Change folder…", "Add another folder…", "Recent".
- Parked as plausible but unverified, not findings unless reproduced: SIGKILL escalation hitting only the CLI; pipe readers held by a grandchild; a turn left open after a failed stdin write; a partly unreadable background-task list; a control that times out but is written later; a control overtaking a queued message; the interrupt flag not cleared on a rejected interrupt; the Plan 3 parked items in its rulings file.

## Review Focus

1. **What a card sends.** "Allow for session" sends only rebuilt allow rules with `destination: "session"`; a plan approval sends exactly one `setMode`; a deny with no note also interrupts; nothing else from `permission_suggestions` ever goes back. Tests in Task 2 (`sessionRulesAreRebuiltAllowOnly`, `mcpRuleIsWholeTool`, `planApprovalSendsOneSetMode`, `bareDenyAlsoInterrupts`).
2. **Live and history agree on slash commands and attachments:** `/context`, `/model sonnet`, a custom command, a skill, an unavailable command, `/compact`, an image and a PDF show the same rows from the live fixture and from the history excerpt. Tests in Task 3 (`slashCommandsLiveEqualsHistory`, `imageMessageLiveEqualsHistory`).
3. **Controls before the first message and while opening:** a model, effort, fast, mode or folder change on a session with no process applies at launch; one made while the process is opening is sent once it opens, in order, never lost. Tests in Task 4 (`controlsBeforeStartBecomeLaunchFlags`, `controlsWhileOpeningAreSentAfterOpen`).
4. **Odd attachments:** a pasted image with no file, a 25 MB PNG, a HEIC, a file that disappears before send, a folder dropped on the box, a PDF. Each attaches or says why not, and the send never fails silently. Tests in Task 5 (`pastedImageDataBecomesFile`, `largeImageIsDownscaled`, `missingFileIsRefusedAtSend`, `folderDropBecomesExtraFolder`).
5. **History refresh while streaming:** a live session writes its `.jsonl` many times a second. The watcher refreshes only the affected projects, at most once per 2 s, and never resets the selection or a row being renamed. Tests in Task 6 (`burstOfChangesRefreshesOnce`, `onlyChangedProjectRefreshes`, `refreshKeepsSelection`).

## Execution notes for the controller

- Ledger: `.superpowers/sdd/2026-12-19-shuttle-04-message-box/progress.md` (git-ignored); `pkg.sh snap` / `pkg.sh diff LABEL BASETREE` there. Base tree in the ledger.
- Every implementer and reviewer runs on Opus; the final whole-plan review runs on Fable.
- Task reviews by risk (record each choice in the ledger): review Task 1 (the contract every later task and Plan 6 build on), Task 2 (wire formats, what approvals send), Task 3 (history shapes, live = history), Task 4 (controller concurrency, persistence), Task 6 (FSEvents, concurrency), Task 9 (approval cards: what each choice sends). Skip Tasks 5, 7, 8, 10 (UI and file intake; Task 12's window run and the final review cover them) and Task 11 unless it changes code; Task 12 is itself verification.
- Tests: `cd Packages && swift test`. App: `scripts/build.sh`.

---

## File structure

```
Packages/Sources/ShuttleCore/
  Engine/AgentEngine.swift          T1: capabilities, SessionRequest, UserInput, SessionControl, historyDirectories
  Engine/Catalog.swift              T1: ModelOption, ModelGroup, SlashCommand, EngineCatalog
  Engine/Attachments.swift          T1: Attachment
  Engine/Approvals.swift            T1: Kind.tool rule text, Kind.plan offers, ApprovalDecision
  Engine/EngineEvent.swift          T1: catalog, fastMode, extraFolders, commandOutput events
  Engine/History.swift              T1: HistoryEntry.userMessage(UserMessage)
  Session/SessionModel.swift        T1: ThreadItem.user(UserMessage), .commandOutput, fast, extraFolders
  Session/SessionController.swift   T4: controls before start, send with attachments, fast, folders
  Workspace/Workspace.swift, WorkspaceStore.swift   T4: catalog, recent folders, extra folders, change folder
  Workspace/CatalogStore.swift      T4
  Workspace/HistoryWatcher.swift    T6
  Attachments/AttachmentIntake.swift   T5
Packages/Sources/ClaudeEngine/
  ClaudeEngine.swift, ClaudeArguments.swift, ClaudeLiveSession.swift   T2
  Wire/ClaudeInitialize.swift       T2: initialize reply → EngineCatalog
  Wire/ClaudeUserLine.swift         T2: user line content blocks
  Wire/ClaudeApprovals.swift, ClaudeEventMapper.swift, ClaudeWireEvent.swift, ClaudeControl.swift   T2
  ClaudeBundledCatalog.swift        T2: fallback models and built-in commands
  History/ClaudeHistoryReader.swift T3
Packages/Sources/ShuttleUI/
  Composer/MessageBox.swift, ComposerTextView.swift, AttachmentStrip.swift, ComposerBar.swift   T7
  Composer/SlashCompletion.swift, SlashCommandList.swift, CommandRouting.swift                  T7
  Menus/PlusMenu.swift, ModelPicker.swift, ModelMenuItems.swift, FolderMenu.swift, FolderActions.swift   T8
  Approvals/PermissionCard.swift, QuestionCard.swift, PlanCard.swift, ApprovalChoices.swift, QuestionDraft.swift   T9
  Thread/UserMessageView.swift, AttachmentThumbnails.swift, ImageViewer.swift, CommandOutputView.swift   T10
  Thread/ThreadRows.swift           T10 (command rows), T11 (cache)
Shuttle/Views/MainWindow.swift, Shuttle/ShuttleApp.swift   T10 (Dev* views except DevActivityView retire)
Packages/Tests/{ShuttleCoreTests,ClaudeEngineTests,ShuttleUITests}/   per task
```

---

### Task 1: The contract for models, commands, attachments, fast mode, folders and approvals

**Files:**
- Create: `Packages/Sources/ShuttleCore/Engine/Catalog.swift`, `Engine/Attachments.swift`
- Modify: `Engine/AgentEngine.swift`, `Engine/Approvals.swift`, `Engine/EngineEvent.swift`, `Engine/History.swift`, `Session/SessionModel.swift`; compile fixes only in `ClaudeEngine` (new members stubbed: catalog `nil`, `historyDirectories` `[]`, new controls throw `controlRejected("not yet")`), the app's dev views and existing tests
- Test: `Packages/Tests/ShuttleCoreTests/SessionModelTests.swift`, new `CatalogTests.swift`

**Interfaces (all `public`, `Sendable`, `Equatable`):**
```swift
// Catalog.swift
struct ModelOption: Identifiable { let id: String            // value sent to the engine ("opus", "claude-opus-4-8")
    let displayName: String; let summary: String?
    let resolvedID: String?                                  // what the engine reports while it runs ("claude-opus-5-5")
    let effortLevels: [String]; let supportsFast: Bool; let isRecommended: Bool }
struct ModelGroup { let title: String; let models: [ModelOption] }       // title is the engine's displayName
struct SlashCommand: Identifiable { var id: String { name }
    let name: String              // without "/"
    let summary: String; let argumentHint: String?; let aliases: [String]
    let isAvailable: Bool }       // false: listed but answers "not available" here
struct EngineCatalog { let current: [ModelOption]; let more: [ModelOption]; let commands: [SlashCommand]
    func model(matching id: String?) -> ModelOption? }   // by id, then resolvedID, then id prefix of resolvedID
// Attachments.swift
struct Attachment: Identifiable { enum Kind { case image, document, file }
    let id: UUID; let kind: Kind; let name: String; let mediaType: String?
    let fileURL: URL?             // nil only for history images whose bytes are inline
    let data: Data? }             // image/document bytes when known
// History.swift
struct UserMessage { let id: UUID; let text: String; let attachments: [Attachment]; let isCommand: Bool }
// HistoryEntry.userMessage(UserMessage) replaces .userMessage(id:text:)
// AgentEngine.swift
// EngineCapabilities adds: supportsFastMode: Bool, attachmentKinds: Set<Attachment.Kind>, addsFoldersInPlace: Bool
// EngineDescriptor adds: let bundledCatalog: EngineCatalog
// SessionRequest adds: var fastMode: Bool?, var extraFolders: [URL] = []
// UserInput adds: var attachments: [Attachment] = []
// SessionControl adds: case setFastMode(Bool), case setExtraFolders([URL])
// AgentEngine adds: func historyDirectories(for folder: URL) -> [URL]   // folders whose changes mean the session list may change
// Approvals.swift
// ApprovalRequest.Kind becomes
case tool(name: String, summary: String, detail: String?, sessionRule: String?, editsFiles: Bool)
    // sessionRule: what "Allow for session" grants, as display text; nil = not offered
case questions([AgentQuestion])
case plan(text: String, offersAutoMode: Bool)
// ApprovalDecision becomes
case allow
case allowForSession
case allowAndSetMode(String)          // a tool prompt's "switch to accept edits", or a plan approval with its mode
case deny(message: String?, interrupt: Bool)   // nil message: engine's own wording
case answer([String: [String]])       // an "Other" answer is its typed text as one element
// EngineEvent adds
case catalog(EngineCatalog)
case fastModeChanged(isOn: Bool, unavailableReason: String?)
case extraFoldersChanged([URL])
case commandOutput(id: String, text: String)
// ThreadItem: .user(UserMessage) replaces .user(id:text:); adds .commandOutput(id: String, text: String) (item id "command-" + id)
// SessionModel adds: fastMode: Bool?, fastUnavailableReason: String?, extraFolders: [URL], catalog: EngineCatalog?
// SessionModel.recordUserMessage(_ message: UserMessage, clearsError: Bool = true)
```

Reducer rules (each pinned by a test): `.catalog` sets `catalog`; `.fastModeChanged` sets both fast fields; `.extraFoldersChanged` sets `extraFolders`; `.commandOutput` inserts or replaces by id like `.assistantText` and joins the open turn; `seed` takes `fastMode` and `extraFolders` from the request. `EngineCatalog.model(matching:)` finds `opus` for `"claude-opus-5-5"` through `resolvedID`, and `"claude-opus-4-8"` by id.

- [ ] **Step 1: Write the failing tests:** `catalogEventIsKept`, `fastModeChangeIsKept`, `extraFoldersChangeIsKept`, `commandOutputJoinsTheOpenTurn`, `commandOutputReplacesByID`, `userMessageKeepsAttachments` (`recordUserMessage` with one image → the item carries it), `seedTakesFastAndFolders`, `modelMatchingUsesResolvedID` (`CatalogTests`), `modelMatchingFallsBackToID`. Existing tests move to the new payloads unchanged in meaning.
- [ ] **Step 2: Run** `cd Packages && swift test --filter "SessionModelTests|CatalogTests"`. Expected: compile failure.
- [ ] **Step 3: Implement** the types and rules. `ClaudeEngine`'s `bundledCatalog` may be empty here (Task 2 fills it).
- [ ] **Step 4: Run** `swift test` and `scripts/build.sh`. Expected: all pass, 0 warnings, build succeeds.
- [ ] **Step 5: Report.**

---

### Task 2: Claude wire: initialize, attachments, fast mode, folders, approvals, command output

**Files:**
- Create: `Packages/Sources/ClaudeEngine/Wire/ClaudeInitialize.swift`, `Wire/ClaudeUserLine.swift`, `ClaudeBundledCatalog.swift`
- Modify: `ClaudeEngine.swift`, `ClaudeArguments.swift`, `ClaudeLiveSession.swift`, `Wire/ClaudeApprovals.swift`, `Wire/ClaudeEventMapper.swift`, `Wire/ClaudeWireEvent.swift`, `Wire/ClaudeControl.swift`, `Packages/Tests/ClaudeEngineTests/Fixtures/fake-claude-control.sh` (answers `initialize` and `apply_flag_settings`)
- Test: `ClaudeEngineTests/ClaudeInitializeTests.swift`, `ClaudeUserLineTests.swift`, `ClaudeApprovalsTests.swift`, `ClaudeEventMapperTests.swift`, `ClaudeArgumentsTests.swift`

**Interfaces:**
- Consumes: Task 1 types.
- Produces: `ClaudeEngine.descriptor` with `supportsFastMode: true`, `attachmentKinds: [.image, .document, .file]`, `addsFoldersInPlace: true`, five permission modes in mockup order with mockup copy (ids `default`, `acceptEdits`, `plan`, `auto`, `bypassPermissions`), `bundledCatalog = ClaudeBundledCatalog.catalog`; `historyDirectories(for:)` = the folder's confirmed history directories, plus the projects root itself when there are none.

Behavior (spike Q12 sections in brackets):
- **Launch** [§2, §5, R1]: always `--allow-dangerously-skip-permissions`; each `extraFolders` entry as `--add-dir <path>`; `fastMode` goes out as a control right after open (below), not a flag.
- **Open:** the first line written is `initialize` (request id `shuttle-initialize`); its reply becomes `.catalog` (`ClaudeInitialize.catalog(from:)`: `models` → `current` = entries whose `value` has no `-` (aliases) and `more` = the rest; `null` flags are false; `commands` → `SlashCommand`s with `isAvailable` true) and, from `fast_mode_state`, `.fastModeChanged`. If `request.fastMode == true`, send `apply_flag_settings {"fastMode":true}` after the reply. A failed or timed-out `initialize` emits nothing and never ends the session. Never log `account` or `stored_login_organization_uuid`.
- **`init` line:** also decode `fast_mode_state` / `fast_mode_disabled_reason` → `.fastModeChanged` (reasons: `extra_usage_disabled` → "Fast mode needs extra usage turned on for this account."; any other reason → nil text with `isOn` false), `additional_directories` → `.extraFoldersChanged`, `slash_commands` (names only: keep the catalog's entries for known names; a new name gets an entry with empty summary, emitted as an updated `.catalog`).
- **Controls** [§4, §5]: `.setFastMode(b)` → `apply_flag_settings {"fastMode":b}`; `.setExtraFolders(urls)` → `apply_flag_settings {"permissions":{"additionalDirectories":[…all…]}}`, then `.extraFoldersChanged(urls)` on success.
- **User line** [§1, R9]: no attachments → `content` is the string as today. With attachments → `content` is `[{"type":"text","text":…}]` + one `image` block per `.image` (`source.type` `base64`, its `mediaType`) and one `document` block per `.document` (PDF, base64); each `.file` adds `@<absolute path>` on its own line at the end of the text block. Bytes come from `data`, else read from `fileURL` at send; an unreadable file throws `ClaudeEngineError.writeFailed("<name> could not be read")` before anything is written.
- **Local command output** [§3]: an `assistant` line with `"model":"<synthetic>"` and `local_command_source` → `.commandOutput(id: message id, text:)` (text = the content's text, `<local-command-stdout>` tags removed), never `.assistantText`. A replayed user line (`isReplay: true`) is skipped.
- **Approvals** [§6, §7, §8, R6]: `sessionRule` text from the rebuilt rules: `Bash(<ruleContent>)` shows as the command in backticks; a rule with no `ruleContent` shows as "every <display_name> call"; several joined with ", ". Rules are rebuilt from `toolName` + optional `ruleContent`, `behavior` `allow` only, `destination` `session`; any other suggestion is dropped. `editsFiles` is true when the suggestions include `setMode` `acceptEdits`. `.allowAndSetMode(m)` → allow + `updatedPermissions: [{"type":"setMode","mode":m,"destination":"session"}]`. `.deny(nil, _)` sends the message "The user denied this action."; `interrupt: true` also writes an `interrupt` control after the reply. `.plan(text:offersAutoMode:)` from `auto_mode_offered`. `.answer` joins several labels with ", " as today.
- **Bundled catalog** [§9]: `current` = `default` excluded; `opus` "Opus 5.5" (recommended), `fable` "Fable 5.2", `sonnet` "Sonnet 5.5", `haiku` "Haiku 5.5", with Q12's descriptions, resolved ids, effort levels `low, medium, high, xhigh, max`, fast for opus and fable; `more` empty. Commands: `compact` "Summarize the conversation to free context" (hint "[instructions]"), `context` "Show what fills the context window", `usage` "Show plan usage", `model`, `fast`, `clear`, `config`, `init`, `review`, plus `help`, `status`, `permissions`, `memory` with `isAvailable: false`.

- [ ] **Step 1: Write the failing tests** (fixtures from Q12 through `FixtureReplay`/`fake-claude.sh` as earlier tests do):
  - `initializeReplyBecomesCatalog` (`claude-initialize-before-first-message.ndjson`): 13 models → 5 current (opus recommended, `default` dropped), 8 more; fast flags; commands with hints.
  - `initializeIsTheFirstLineWritten` (fake CLI's received stdin, first line subtype `initialize`).
  - `fastModeStateFromInit` (`claude-fast-mode-flag-settings.ndjson`): the events include `.fastModeChanged(isOn: false, unavailableReason: "Fast mode needs extra usage turned on for this account.")`.
  - `fastControlSendsFlagSettings`, `extraFoldersControlSendsWholeList` (two folders → one `additionalDirectories` array of both).
  - `argumentsCarryAddDirAndAllowBypass`.
  - `userLineWithImageAndPDF` (`ClaudeUserLineTests`): content array order text, image, document; base64 round-trips; `fileWithMention`: `.file` → text ends `\n@/abs/a.txt`; `unreadableFileThrowsBeforeWriting`.
  - `syntheticAssistantBecomesCommandOutput` (`claude-slash-commands.ndjson`): `/context`, `/model`, `/model sonnet`, `/config`, `/help` each give one `.commandOutput` and no `.assistantText`; `/hello world` and `/echo-skill banana` give `.assistantText`.
  - `sessionRulesAreRebuiltAllowOnly`: a suggestion list with a `deny` rule, an `addDirectories`, a `setMode` and an `allow` rule with an extra unknown key → reply's `updatedPermissions` is exactly `[{"type":"addRules","rules":[{"toolName":…,"ruleContent":…}],"behavior":"allow","destination":"session"}]`.
  - `mcpRuleIsWholeTool` (`claude-mcp-prompt-session-rule.ndjson`): `sessionRule` names every call of the display name; reply rule has `toolName` only.
  - `planApprovalSendsOneSetMode` (`claude-plan-mode-approve-accept-edits.sent.ndjson` shape): `.allowAndSetMode("acceptEdits")` on a plan → exactly one `setMode` entry.
  - `bareDenyAlsoInterrupts`: `.deny(nil, interrupt: true)` writes the deny reply then an `interrupt` control, in that order.
  - `freeTextAnswerIsSentAsTyped` (`claude-ask-user-question-free-text`): `.answer(["Q": ["my own words"]])` → `answers.Q == "my own words"`.
- [ ] **Step 2: Run** `cd Packages && swift test --filter ClaudeEngineTests`. Expected: the new tests fail.
- [ ] **Step 3: Implement.** Notes: "Opening a session" (initialize first, what a failure does), "Attachments on the wire", "Approvals" (rewrite the reply list), "Fast mode", "Extra folders".
- [ ] **Step 4: Run** `swift test`, `scripts/build.sh`. Expected: pass, 0 warnings.
- [ ] **Step 5: Report.**

---

### Task 3: History: attachments and slash commands as live shows them

**Files:**
- Modify: `Packages/Sources/ClaudeEngine/History/ClaudeHistoryReader.swift`
- Test: `ClaudeEngineTests/ClaudeHistoryReaderTests.swift`

**Interfaces:**
- Consumes: Task 1 `UserMessage`, `Attachment`, `.commandOutput`; Task 2's mapper (for the live side of the tests).
- Produces: `ClaudeHistoryReader.entries(from:)` with these shapes [Q12 §1, §3]:
  - A user line whose content has `image` / `document` blocks → one `UserMessage` with attachments (`data` from base64, `fileURL` nil, name "Image 1", "Document 1"…); the following `isMeta` `[Image: source: …]` line is skipped. An `attachment` line of type `file` → a `.file` attachment on the user message before it (`fileURL` from its path, `name` its last component), and the `@path` text stays in the message text.
  - Local command: the `isMeta` caveat is skipped; the `<command-name>` user line (either tag order, indented or not) → `UserMessage(text: "/name args", isCommand: true)`; the following `system` `local_command` (or for `/compact`, the user line) `<local-command-stdout>…` → `.commandOutput` with the same text the live mapper gives.
  - Unavailable command: a `system` `local_command` with content starting `/` → `UserMessage(isCommand: true)`; its stdout line → `.commandOutput`.
  - Prompt command (custom command, skill): the tagged user line → `UserMessage(text: "/name args", isCommand: true)`; the `isMeta` expanded prompt is skipped; the reply as usual.
  - Each command opens and closes a turn the way live does (`turnStarted(.user)` … `turnFinished`), so rows match.

- [ ] **Step 1: Write the failing tests:**
  - `slashCommandsLiveEqualsHistory`: build one `SessionModel` from `claude-slash-commands.ndjson` (live, with the user messages from its `.sent` file recorded as Shuttle would, `isCommand` true for names in the catalog) and one from `claude-history-slash-commands.jsonl`; compare the ordered list of `(kind, text)` for user, assistant and commandOutput items for the commands in both. Expected equal.
  - `imageMessageLiveEqualsHistory`: `claude-user-attachments` live (user message from `.sent` with its blocks) vs `claude-history-image.jsonl` → same user text, same attachment kinds and counts, same reply text.
  - `metaImageLineIsSkipped`, `fileMentionBecomesChip`, `unavailableCommandShape`, `promptCommandSkipsExpandedPrompt`, `compactOutputIsOneNotice` (the compaction stays one `.compacted` notice as Plan 3 ruled, plus no stray "Compacted" assistant row).
- [ ] **Step 2: Run** `swift test --filter ClaudeHistoryReaderTests`. Expected: fail.
- [ ] **Step 3: Implement.** Notes: extend "Reading the CLI's session history" with the command and attachment shapes.
- [ ] **Step 4: Run** `swift test`. Expected: pass.
- [ ] **Step 5: Report.**

---

### Task 4: Session core: controls before start, sending attachments, catalog, folders

**Files:**
- Create: `Packages/Sources/ShuttleCore/Workspace/CatalogStore.swift`
- Modify: `Session/SessionController.swift`, `Workspace/Workspace.swift`, `Workspace/WorkspaceStore.swift`
- Test: `ShuttleCoreTests/SessionControllerTests.swift`, `WorkspaceTests.swift`, new `CatalogStoreTests.swift`

**Interfaces:**
- Consumes: Task 1.
- Produces:
```swift
// SessionController
public private(set) var request: SessionRequest          // was let
public func send(_ text: String, attachments: [Attachment] = []) async   // replaces send(_:)
public func setFastMode(_ on: Bool) async
public func addExtraFolder(_ folder: URL) async          // no-op if already the main folder or listed
public var isStarted: Bool { get }                        // a process exists or is opening
public var onRequestChanged: ((SessionRequest) -> Void)? // Workspace persists model/effort/fast/mode/folders
// Workspace
public private(set) var catalogs: [EngineID: EngineCatalog]          // bundled until a session reports one
public func catalog(for engine: EngineID, folder: URL?) -> EngineCatalog   // per-folder commands when known
public private(set) var recentFolders: [URL]                         // newest first, at most 8, no duplicates
public func noteFolderUsed(_ folder: URL)
public func changeFolder(of ref: SessionRef, to folder: URL) -> SessionRef   // R: spec "Folders"
public func newSession(like ref: SessionRef) -> SessionRef                  // /clear: same folder and settings
// CatalogStore(storage: URL): load() -> [String: StoredCatalog], save(_:) — file catalog.json
```

Rules:
- **Controls** [R3]: on an idle controller, `setModel` / `setEffort` / `setPermissionMode` / `setFastMode` / `addExtraFolder` change `request` and re-seed the model (no process starts); `onRequestChanged` fires. While opening, each control is queued and sent in order right after the open succeeds (after any queued messages); a failed open keeps them in `request`. Open: sent as controls, and `request` is updated too, so a relaunch or resume uses the latest values. A rejected control leaves `request` unchanged and reports the error as today.
- **Send:** `send(text, attachments)` records `UserMessage(isCommand:)` where `isCommand` is true when the text starts with `/` + a command name in `model.catalog` (or the bundled catalog); attachments travel in `UserInput`.
- **Catalog:** `.catalog` from any controller updates `catalogs[engine]` (models app-wide) and the per-folder commands; both persist through `CatalogStore` (Application Support/Shuttle/catalog.json, same set-aside rule as `WorkspaceStore` for an unreadable file).
- **Folders:** a session's `extraFolders`, model, effort, fast and mode persist in `WorkspaceState.sessionSettings[sessionID]`, and `controller(for:)` builds the request from them, so a resume gets `--add-dir` and the same choices. `changeFolder` [spec "Folders"]: adds a project for the folder if none, then makes a new session there with the old one's settings; an old session with no messages and no process is dropped from the sidebar; selection moves to the new one. `noteFolderUsed` is called on a session's first send and on `changeFolder`.

- [ ] **Step 1: Write the failing tests:**
  - `controlsBeforeStartBecomeLaunchFlags`: idle controller, `setModel("sonnet")`, `setFastMode(true)`, `addExtraFolder(/x)`, then `send` → the fake engine's `open` received `model == "sonnet"`, `fastMode == true`, `extraFolders == [/x]`, and no control.
  - `controlsWhileOpeningAreSentAfterOpen`: a slow-opening fake engine; `send("a")`, then `setModel("haiku")`, `setPermissionMode("plan")` while opening → after open the fake receives message `a`, then `.setModel`, then `.setPermissionMode`, in that order.
  - `rejectedControlKeepsRequest`, `sendMarksCommands` (`"/context"` → `isCommand` true; `"/nosuch"` → false; `"hello /context"` → false), `attachmentsReachTheEngine`.
  - `WorkspaceTests`: `catalogPersistsAcrossLaunch`, `settingsSurviveRelaunch` (extra folder and model back in the request), `changeFolderBeforeFirstMessageDropsEmptySession`, `changeFolderAfterMessagesKeepsOldSession`, `recentFoldersAreNewestFirstCappedAtEight`, `newSessionLikeCopiesSettings`.
- [ ] **Step 2: Run** `swift test --filter "SessionControllerTests|WorkspaceTests|CatalogStoreTests"`. Expected: fail.
- [ ] **Step 3: Implement.** Notes: "Controls before the first message", "Catalog", "Session settings", update "Workspace".
- [ ] **Step 4: Run** `swift test`, `scripts/build.sh`. Expected: pass, 0 warnings.
- [ ] **Step 5: Report.**

---

### Task 5: Attachment intake

**Files:**
- Create: `Packages/Sources/ShuttleCore/Attachments/AttachmentIntake.swift`
- Test: `ShuttleCoreTests/AttachmentIntakeTests.swift`

**Interfaces:**
- Produces:
```swift
public struct AttachmentIntake: Sendable {
    public init(store: URL)                                  // app: Application Support/Shuttle/Attachments
    public enum Outcome: Equatable { case attachment(Attachment), extraFolder(URL), refused(String) }
    public func intake(fileURL: URL) -> Outcome              // a folder → .extraFolder
    public func intake(imageData: Data, typeIdentifier: String) -> Outcome   // pasted bytes → a file in the store
    public func prepareForSend(_ attachments: [Attachment]) -> Result<[Attachment], AttachmentProblem>
}
public struct AttachmentProblem: Error, Equatable { public let message: String }
```
Rules: kind by type: `public.image` → `.image` (PNG, JPEG, GIF, WebP as is; HEIC, TIFF, BMP converted to PNG in the store), `com.adobe.pdf` → `.document`, anything else readable → `.file`. A pasted image becomes `<uuid>.png` in the store. `prepareForSend` re-checks each file exists (else `AttachmentProblem("<name> is no longer there.")`) and applies R9: longest edge > 2000 px or more than 1.5 MB → JPEG 0.85 at ≤ 2000 px, written to the store; `data` filled for images and documents. ImageIO only. Store files are never deleted by Shuttle in this plan (Plan 5's idle cleanup may).

- [ ] **Step 1: Write the failing tests** (images generated in the test with CoreGraphics, temp folders): `pastedImageDataBecomesFile`, `heicBecomesPNG` (skip with a note if the system can't encode HEIC), `largeImageIsDownscaled` (4000×3000 → longest edge 2000, JPEG), `smallImageIsUntouched`, `pdfIsDocument`, `textFileIsFile`, `folderDropBecomesExtraFolder`, `missingFileIsRefusedAtSend`.
- [ ] **Step 2: Run** `swift test --filter AttachmentIntakeTests`. Expected: fail.
- [ ] **Step 3: Implement.** Note: "Attachments".
- [ ] **Step 4: Run** `swift test`. Expected: pass.
- [ ] **Step 5: Report.**

---

### Task 6: Refresh the sidebar when history files change

**Files:**
- Create: `Packages/Sources/ShuttleCore/Workspace/HistoryWatcher.swift`
- Modify: `Workspace/Workspace.swift`, `Shuttle/ShuttleApp.swift` (start the watcher with the workspace)
- Test: `ShuttleCoreTests/HistoryWatcherTests.swift`, `WorkspaceTests.swift`

**Interfaces:**
- Consumes: Task 1 `AgentEngine.historyDirectories(for:)`.
- Produces: `final class HistoryWatcher` (FSEventStream over the given directories, file events, its own dispatch queue) with `init(latency: Duration, onChange: @escaping @Sendable ([String]) -> Void)`, `func watch(_ directories: [URL])` (replaces the set), `func stop()`; `Workspace.startWatchingHistory()` / `stopWatchingHistory()`; `Workspace.refresh(projects: Set<UUID>) async`.

Rules (from Clarc's FSEvents watcher): the workspace maps each changed path to the projects whose `historyDirectories` contain it (a path under the projects root but in no known directory refreshes the projects that have none yet), coalesces to at most one refresh per 2 s per project (trailing), and re-watches when projects are added or removed. A refresh never changes `selection`, never drops a session with a live controller, and keeps the generation counter rule from Plan 3 (a stale listing can't resurrect a trashed row).

- [ ] **Step 1: Write the failing tests:** `HistoryWatcherTests.fileWriteIsReported` (temp dir, write a file, expect the callback within 3 s), `burstOfChangesRefreshesOnce` (Workspace with a counting fake engine: 50 changes in 1 s → one `sessions(in:)` call per affected project), `onlyChangedProjectRefreshes`, `refreshKeepsSelection`, `newSessionFileAppearsWithoutRelaunch` (a fake engine whose list grows → the sidebar list gains the row after a change event).
- [ ] **Step 2: Run** `swift test --filter "HistoryWatcherTests|WorkspaceTests"`. Expected: fail.
- [ ] **Step 3: Implement.** Note: "Refreshing the sidebar".
- [ ] **Step 4: Run** `swift test`, `scripts/build.sh`. Expected: pass, 0 warnings.
- [ ] **Step 5: Report.**

---

### Task 7: The message box and slash commands

**Files:**
- Create: `Packages/Sources/ShuttleUI/Composer/MessageBox.swift`, `ComposerTextView.swift`, `AttachmentStrip.swift`, `ComposerBar.swift`, `SlashCompletion.swift`, `SlashCommandList.swift`, `CommandRouting.swift`
- Test: `ShuttleUITests/SlashCompletionTests.swift`, `CommandRoutingTests.swift`

**Interfaces:**
- Consumes: Tasks 1, 4, 5.
- Produces:
```swift
public struct MessageBox: View {
    public init(controller: SessionController, catalog: EngineCatalog, intake: AttachmentIntake,
                bar: ComposerBar, onRoute: @escaping (CommandRoute) -> Void)
}
public struct ComposerBar: View   // below the box: folder chip, mode label | context meter placeholder, model chip;
                                  // takes the three menus (Task 8) as views
enum SlashCompletion { static func matches(_ text: String, in commands: [SlashCommand]) -> [SlashCommand] }
    // only while the text is "/" + partial name with no space; prefix matches on name and aliases first, then
    // substring matches; unavailable commands never listed; at most 8
public enum CommandRoute: Equatable { case send, openModelPicker, setModel(String), toggleFast,
    openPermissionModes, openCommandList, addFolder, newSession }
enum CommandRouting { static func route(_ text: String) -> CommandRoute }   // R4, R5
```
Behavior (mockup "Composer"): a 680 pt max-width rounded box (14 pt radius, hairline border) with the + button (32 pt), a growing text view (1 to 8 lines, then scrolls; `NSTextView` in `ComposerTextView`, Return sends, Shift-Return a newline, ⌘V pastes images and file URLs through the intake before text, drop of files/images/folders), and Send (32 pt round). Send is disabled for empty text with no attachments; while a turn runs and the box is empty, Send becomes Stop (`controller.interrupt()`), also ⌘. Attachments show above the text in a strip of 48 pt thumbnails or file chips with a remove button. A refused intake shows its message under the box for 4 s. Autocomplete opens above the box while `SlashCompletion.matches` is non-empty: ↑/↓ move, Tab or Return completes (`/name ` with a space when it has an argument hint, else sends), Esc closes. `CommandRouting.route`: `/model` → `.openModelPicker`, `/model <x>` → `.setModel(x)`, `/fast` → `.toggleFast`, `/permissions` → `.openPermissionModes`, `/help` → `.openCommandList`, `/add-dir` → `.addFolder`, `/clear` → `.newSession`, anything else `.send`. The box keeps its draft per session while switching (in-memory). Clarc's `InputBarView` and `SlashCommandBar` are the starting point (header rule).

- [ ] **Step 1: Write the failing tests:** `SlashCompletion`: `"/"` lists available commands; `"/co"` → compact, context, config first; `"/compact x"` → none; `"/he"` hides unavailable `help`; aliases match; at most 8. `CommandRouting`: each row of R4/R5 above, `"/model  sonnet "` trims, `"/compact focus on tests"` → `.send`, `"model"` → `.send`.
- [ ] **Step 2: Run** `swift test --filter "SlashCompletionTests|CommandRoutingTests"`. Expected: fail.
- [ ] **Step 3: Implement** the logic, then the views.
- [ ] **Step 4: Run** `swift test`, `scripts/build.sh`. Expected: pass, 0 warnings.
- [ ] **Step 5: Report.**

---

### Task 8: The + menu, model picker and folder menu

**Files:**
- Create: `Packages/Sources/ShuttleUI/Menus/PlusMenu.swift`, `ModelPicker.swift`, `ModelMenuItems.swift`, `FolderMenu.swift`, `FolderActions.swift`
- Test: `ShuttleUITests/ModelMenuItemsTests.swift`, `FolderActionsTests.swift`

**Interfaces:**
- Consumes: Tasks 1, 4, 7 (`ComposerBar` hosts them).
- Produces:
```swift
struct ModelMenuItems {   // pure
    struct Row: Equatable { let model: ModelOption; let group: String; let key: Int?; let isCurrent: Bool }
    init(groups: [ModelGroup], current: String?, lockedTo engine: String?)   // lockedTo: once a session has messages
    let rows: [Row]                      // current models of each group in order; keys 1–9 in row order
    let more: [ModelOption]              // "More models" submenu, all groups
    func row(forKey key: Int) -> Row?
}
protocol FolderActions { func reveal(_ url: URL); func copyPath(_ url: URL); func openInTerminal(_ url: URL)
                         func chooseFolder(prompt: String) async -> URL? }
struct SystemFolderActions: FolderActions   // NSWorkspace, NSPasteboard, NSOpenPanel
enum TerminalApp { static func url(handler: (UTType) -> URL?) -> URL }   // .command handler, else Terminal
```
Behavior (mockup menus; native popovers anchored to the chips, 12 pt radius, hairline border, shadow):
- **+ menu** (252 pt): "Add files or photos" ⌘U (open panel, multiple, files and folders → intake), "Add folder" (open panel, folders → `addExtraFolder`), "Slash commands" (opens `SlashCommandList`: every catalog command with summary and hint; click inserts `/name `), divider, "Permission mode" with the current mode's name and a submenu (320 pt) listing each engine mode with name, one-line description and a check on the current one. ⌘U also works from the window's File menu.
- **Model picker** (268 pt): one section per group headed by the engine's `displayName` (in this plan only Claude has a catalog; a session locked to an engine shows only its group, per spec "One agent per session"); each row: name, "Default" pill when recommended, check when current (matched with `EngineCatalog.model(matching:)` against what the CLI reports), number key at the right; while open, 1–9 pick. Divider; "Effort" with the current level and a submenu of the current model's `effortLevels` (hidden when empty); "More models" submenu; divider; the Fast mode switch row (only when the current model `supportsFast`; disabled with the reason as its subtitle when `fastUnavailableReason` is set). The chip reads `<displayName> · <Effort capitalized>` plus ` · Fast` when on; with no effort known, just the name.
- **Folder menu** (260 pt): the path in monospaced secondary text (home as `~`) and each extra folder under it, "Show in Finder", "Copy path" ⌥⌘C, "Open in Terminal", divider, "Change folder…", "Add another folder…", divider, "Recent" and up to 5 `recentFolders` other than the current one (a click = change folder to it).
- **Mode label** next to the folder chip: shield icon and the mode name (mockup), clicking opens the same mode list.

- [ ] **Step 1: Write the failing tests:** `ModelMenuItemsTests`: keys 1–4 for the bundled current models; the current row from a resolved id (`"claude-sonnet-5-5"` → Sonnet checked); a locked session shows only its group; a group of 12 current models keys only the first 9; `row(forKey: 0)` is nil. `FolderActionsTests`: `TerminalApp.url` returns the handler's app when it has one and Terminal's URL when it returns nil.
- [ ] **Step 2: Run** `swift test --filter "ModelMenuItemsTests|FolderActionsTests"`. Expected: fail.
- [ ] **Step 3: Implement.** Note: "Composer menus" (where each menu's data comes from).
- [ ] **Step 4: Run** `swift test`, `scripts/build.sh`. Expected: pass, 0 warnings.
- [ ] **Step 5: Report.**

---

### Task 9: Permission, question and plan cards

**Files:**
- Create: `Packages/Sources/ShuttleUI/Approvals/PermissionCard.swift`, `QuestionCard.swift`, `PlanCard.swift`, `ApprovalChoices.swift`, `QuestionDraft.swift`
- Test: `ShuttleUITests/ApprovalChoicesTests.swift`, `QuestionDraftTests.swift`

**Interfaces:**
- Consumes: Task 1 `ApprovalRequest`, `ApprovalDecision`.
- Produces:
```swift
struct ApprovalChoice: Equatable, Identifiable { let id: String; let title: String; let key: Character?
                                                  let decision: ApprovalDecision?   // nil: needs the note field
                                                  let takesNote: Bool }
enum ApprovalChoices {
    static func forTool(name: String, sessionRule: String?, editsFiles: Bool) -> [ApprovalChoice]
    static func forPlan(offersAutoMode: Bool) -> [ApprovalChoice]
    static func deny(note: String) -> ApprovalDecision        // "" → .deny(nil, interrupt: true), else (note, false)
    static func planFeedback(_ note: String) -> ApprovalDecision   // .deny(note, interrupt: false)
}
struct QuestionDraft {   // one per question card
    init(_ questions: [AgentQuestion])
    mutating func pick(_ label: String, in question: Int)    // single: replaces; multi: toggles
    mutating func setOther(_ text: String, in question: Int) // single: replaces picks; multi: adds alongside
    var isComplete: Bool                                      // every question has a pick or non-blank Other
    var decision: ApprovalDecision?                           // .answer, nil until complete
}
public struct ApprovalView: View { public init(request: ApprovalRequest, respond: @escaping (ApprovalDecision) -> Void) }
```
Choices (terminal capture, docs/spikes/2026-12-claude-terminal-prompts.md; desktop-app parity is a guess, flagged for Chris):
- **Tool:** 1 "Allow" (Return); 2 "Allow for this session: <sessionRule>" when `sessionRule` is set; 2 or 3 "Allow and switch to Accept edits" when `editsFiles` (`.allowAndSetMode("acceptEdits")`); last "Deny" (Esc), with a "Tell Claude what to do differently" field opened by Tab or by clicking the chevron beside Deny; Deny with a note → `.deny(note, false)`, without → `.deny(nil, true)`. The card shows the tool name, summary (monospaced for commands), detail, and the full input in a disclosure for non-command tools.
- **Questions:** one tab per question (its header, else "Question N") with a check once answered, then "Submit"; a single question has no tabs and answers on its first pick when single-choice. Options numbered with descriptions; the last row "Other" opens a text field. Multi-select rows show checkboxes; digits toggle. Submit tab lists each question and answer, "Submit answers" and "Cancel" (= back). Esc or "Decline" → `.deny("The user declined to answer.", interrupt: true)`.
- **Plan:** the plan as markdown in a scroll area (max 360 pt); choices 1 "Approve and use Auto" (only when `offersAutoMode`; `.allowAndSetMode("auto")`), "Approve and accept edits" (`acceptEdits`), "Approve, ask before edits" (`default`); a "Tell Claude what to change" field with "Keep planning" (`planFeedback`); Esc = Keep planning with "Keep planning." as the note.
- Look: mockup card style (10 pt radius, hairline border, the thread's 680 pt column), above the message box; keys work while the message box is empty or the card has focus; the card disappears when the request is answered or withdrawn.

- [ ] **Step 1: Write the failing tests:** `ApprovalChoicesTests`: `toolWithRuleOffersFourChoices` (Allow, session rule text, switch-to-accept-edits, Deny) and keys 1–4; `toolWithoutRuleHasNoSessionChoice`; `emptyNoteDenyInterrupts`, `noteDenyContinues`; `planWithoutAutoHasThreeApprovals`, `planFeedbackIsDenyWithoutInterrupt`. `QuestionDraftTests`: `singlePickReplaces`, `multiPickToggles`, `otherReplacesSinglePick`, `otherJoinsMultiPicks` (decision value `["A", "my text"]`), `blankOtherIsIncomplete`, `decisionKeysAreQuestionTexts`.
- [ ] **Step 2: Run** `swift test --filter "ApprovalChoicesTests|QuestionDraftTests"`. Expected: fail.
- [ ] **Step 3: Implement** the logic, then the views. Note: "Approval cards" (each choice → decision; the desktop-app guesses).
- [ ] **Step 4: Run** `swift test`, `scripts/build.sh`. Expected: pass, 0 warnings.
- [ ] **Step 5: Report.**

---

### Task 10: The main window: wire it together; attachments and commands in the thread

**Files:**
- Create: `Packages/Sources/ShuttleUI/Thread/UserMessageView.swift`, `AttachmentThumbnails.swift`, `ImageViewer.swift`, `CommandOutputView.swift`
- Modify: `ShuttleUI/Thread/ThreadRows.swift`, `ThreadView.swift`, `Shuttle/Views/MainWindow.swift`, `Shuttle/ShuttleApp.swift`
- Delete: `Shuttle/Views/DevControlsBar.swift`, `Shuttle/Views/DevApprovalCard.swift` (`DevActivityView` stays until Plan 5)
- Test: `ShuttleUITests/ThreadRowsTests.swift`

**Interfaces:**
- Consumes: Tasks 4–9.
- Produces: `ThreadRows` row `.commandOutput(id, text)` (shown in every density, as conversation) and user rows carrying attachments and `isCommand`; `MainWindow` with `ApprovalView` above `MessageBox` above `ComposerBar`, the window's File menu gaining "Add Files or Photos…" ⌘U and Edit gaining paste routing to the box.

Behavior:
- **Thread:** a user message shows "You", its text (a command in monospaced text, e.g. `/model sonnet`), and a row of 96 pt rounded thumbnails for images and chips for documents and files. Clicking a thumbnail opens `ImageViewer` (a sheet, image fitted to the window, Esc or click outside closes, "Open in Preview" writes history-only bytes to a temp file first). Command output shows in a quiet monospaced block (secondary background, 8 pt radius), markdown-rendered when it holds a table (`/context`).
- **Wiring:** `SessionDetail` stacks `ThreadView`, then the first pending `ApprovalView`, then `MessageBox` + `ComposerBar`, in the 680 pt column with the mockup's padding (12/24/18). `CommandRoute` cases call the controller (`setModel`, `setFastMode(!on)`), open the matching menu, run "Add folder", or make `workspace.newSession(like:)` and select it. The folder menu's actions call `Workspace.changeFolder` / `addExtraFolder`. `noteFolderUsed` on first send.
- **Following** (Plan 3 T89f): the box must not sit in a bottom safe-area inset that leaves the scroll view's height unchanged; it is a sibling below the `ThreadView` in a `VStack`, so a taller box shrinks the viewport and `ScrollFollow` keeps following. Test the rule in the window run.
- **Model label follows the CLI** (Plan 2 carry): the chip uses `model.model` (what the CLI reports) matched through the catalog; before any report, the request's model; with neither, the catalog's recommended model.

- [ ] **Step 1: Write the failing tests:** `commandOutputShowsInEveryDensity`, `userRowCarriesAttachments`, `commandUserRowIsMarked`.
- [ ] **Step 2: Run** `swift test --filter ThreadRowsTests`. Expected: fail.
- [ ] **Step 3: Implement** rows, views and wiring; remove the dev views; rewrite the "Main window" note.
- [ ] **Step 4: Run** `swift test`, `scripts/build.sh`. Expected: pass, 0 warnings.
- [ ] **Step 5: Report.**

---

### Task 11: Thread cost on a real large history

**Files:**
- Create: `Packages/Tests/ShuttleUITests/ThreadPerfTests.swift`
- Modify (only if the measurement says so): `ShuttleUI/Thread/ThreadRows.swift`, `ThreadView.swift`, `ShuttleUI/Markdown/MarkdownView.swift`

**Interfaces:**
- Produces: `ThreadPerfTests.streamUpdateCost` (runs only when `SHUTTLE_PERF_HISTORY` names a `.jsonl`; the controller copies one of Chris's largest sessions to `.superpowers/perf/` first, read-only): loads it through `ClaudeHistoryReader.entries` into a `SessionModel`, appends a running turn, then times 100 calls of `ThreadRows.build` each after one `.assistantText` delta, in release (`swift test -c release`); prints median and p95 per update, and the markdown parse time of the longest finished assistant text.

Rule (Codex finding 11 of Plan 3): if the median exceeds 4 ms, cache each finished turn's rows (key: turn id + item count + density + undone flag; the running turn is always rebuilt) and parsed markdown blocks per finished item (key: item id + text length), then re-measure and keep the cache only if it halves the median. Record both numbers in the notes ("Thread rows").

- [ ] **Step 1: Write the perf test.** Run: `cd Packages && SHUTTLE_PERF_HISTORY=<copy> swift test -c release --filter ThreadPerfTests`. Record the numbers.
- [ ] **Step 2: If over budget, write a failing correctness test** `cachedRowsEqualFreshRows` (any sequence of deltas, undo marks and density changes → cached rows equal a fresh build), implement the cache, run both.
- [ ] **Step 3: Run** `swift test`, `scripts/build.sh`. Expected: pass.
- [ ] **Step 4: Report** the numbers before and after.

---

### Task 12: End to end with the real CLI and the real window

**Files:**
- Modify: `Packages/Tests/ClaudeEngineTests/LiveClaudeTests.swift`

- [ ] **Step 1: Write live tests** (`SHUTTLE_LIVE_TESTS=1`, env cleaned, scratch folders `.superpowers/spikes/runs/p4-live-*`, `--model haiku`, mode `auto`):
  - `catalogArrivesBeforeFirstReply`: open, then `.catalog` with at least the five aliases arrives before the first `.turnFinished`.
  - `imageIsSeen`: send a generated red PNG as an attachment, "What color is the square? One word." → the reply contains "red" (case-insensitive).
  - `localCommandIsOutput`: send `/context` → one `.commandOutput`, no `.assistantText`.
  - `extraFolderInPlace`: `setExtraFolders([B])` then ask Claude to read `B/x.txt` in mode `default` → no `.approvalRequested`.
  - `controlsBeforeStart`: idle controller, `setModel("sonnet")`, send "Reply with one word." → the CLI reports a Sonnet model.
- [ ] **Step 2: Run** `cd Packages && SHUTTLE_LIVE_TESTS=1 swift test --filter LiveClaudeTests`. Expected: all pass.
- [ ] **Step 3: Real window run (controller, computer use).** `scripts/build.sh && open build/Shuttle.app`. In a scratch project `.superpowers/spikes/runs/p4-window` on Haiku: the composer matches the mockup; + menu, permission submenu, model picker (keys 1–4, effort, more models, fast row), folder menu (Finder, copy path, Terminal, change folder, add another, recent); paste a screenshot (⌘V), drag a file, ⌘U a PDF → thumbnails in the thread, click opens full size; `/` autocomplete, `/context`, `/model sonnet`, `/clear`; a Bash prompt (mode Manual) with Allow, Allow for session and Deny with a note; a question with an Other answer; a plan approved into Accept edits and one sent back with feedback; controls changed before the first message. Plan 3 carries: slow trackpad scroll-up during a streaming reply stays put (if pulled back, stop following on any upward scroll); expanding a row near the bottom doesn't jump; the thread keeps following as the box grows; no sidebar row stays highlighted after deleting the selected session (B3); a history turn's "Worked" time against live (B4). A session started in a terminal in the scratch folder appears without relaunch. Screenshots in `.superpowers/verification/p4-*`.
- [ ] **Step 4: VMPal (controller, only if clean):** with VMPal's MCP server in the user config, start the existing "macOS" VM (never create, clone, revert or delete), open a Shuttle scratch session, check the init tool list has `mcp__vmpal__*`, approve one `vmpal_status` call through the permission card, then stop the VM (it was stopped before). Skip and say so if any part isn't possible.
- [ ] **Step 5: Report** test output, screenshot paths, each carry check's result, and that no `claude` process started by this run is alive.

---

## Plans after this one

Unchanged from the earlier roadmaps, plus:
- **Plan 5:** clean up `Attachments/` files no session references; the Activity panel shows each session's extra folders if Chris wants them visible there.
- **Plan 6:** Codex models fill a second `ModelGroup` (from `model/list`) and the picker's group header reads "OpenAI"; Codex approvals map onto the same `ApprovalChoices`; Codex's slash commands fill `EngineCatalog.commands`.
- **Plan 7:** the context meter replaces the placeholder chip; Settings gains the default model, effort, fast and mode; removing an extra folder; whether to show `/status` and `/memory` at all.
