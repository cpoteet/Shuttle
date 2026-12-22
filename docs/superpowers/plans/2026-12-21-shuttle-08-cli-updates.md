# Shuttle Plan 8: Keeping Up With the CLIs Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Find out about a `claude` or `codex` change before it interrupts work, and make the repair routine: Shuttle runs only Homebrew's CLIs, one command checks them, Settings shows which copy is in use and whether it was tested, and messages Shuttle doesn't recognize are recorded.

**Architecture:** Two engine-neutral types in `ShuttleCore` (`EngineInstallation`, `DriftRecorder`) that each engine fills in. Drift is found by a classifier beside each decoder, not inside it, so the decode path is unchanged. Everything else is scripts and opt-in tests that run on this Mac against the signed-in CLIs.

**Tech Stack:** Swift 6 / Swift Testing (packages), bash (`scripts/`), Python 3 standard library only (`scripts/cli/`, run with `python3 -I`).

**Spec:** No spec doc. This plan merges two proposals from 2026-12-21: the Opus 5.6 plan is the frame (strategy, the check command, the Settings line, the routine) and four pieces come from the Opus 5.5 plan (the Codex schema method test, the side-channel drift log, `shape-diff`, the assumptions inventory with a date tripwire). Read `CLAUDE.md` and these sections of `docs/notes/implementation-notes.md` first: "Finding the CLI", "CLI version warning", "Lenient decoding", "Live CLI tests", "Fixture replay exceptions", "Codex fixture replay".

**Decisions Chris made (2026-12-21):**

1. Claude Code moves from Homebrew's `claude-code@latest` cask to the stable `claude-code` cask.
2. Shuttle uses the CLIs Homebrew installed and nothing else. The Claude desktop app's copy (`~/.local/bin/claude`) is never used by the app.

---

## Why (checked on 2026-12-21)

- **`--bare` is announced as the future default for `-p`.** Claude's headless docs say so with no date and no opt-out. Shuttle launches with `-p`. In bare mode the CLI never reads the subscription login, so Shuttle could stop signing in. The startup check in Task 5 exists to catch this.
- **Two Claude copies are installed.** Homebrew's is `/opt/homebrew/bin/claude`. The desktop app's is `~/.local/bin/claude`, which is newer and comes first on the shell's `PATH`. `CLILocator` already prefers Homebrew, but falls back to `~/.local/bin` and the login shell. Anything that reads a bare `claude --version` in a shell checks the wrong copy.
- **Drift is silent.** `ClaudeWireEvent.decode` returns nil for unknown types and for known lines it can't read. Six types in the fixtures are dropped today with no record that it's deliberate: `thinking_tokens`, `tool_progress`, `task_summary`, `post_turn_summary`, `session_title_changed`, `conversation_reset`.
- **A Claude control request Shuttle doesn't handle gets no reply.** Codex gets a "does not handle" error (`CodexLiveSession.receive`). Recorded first; fixed only if it is seen.
- **The update advice is wrong.** `ClaudeVersion.advisory` always says "Run “claude update”".
- **The recording tools aren't in git.** `.superpowers/spikes` is ignored, is 151 MB and holds raw sessions.
- **Codex can describe its protocol:** `codex app-server generate-json-schema --experimental --out <dir>`. `--experimental` is required because Shuttle sends `capabilities.experimentalApi: true`.

## Global Constraints

- No third-party dependencies (Swift packages, Python packages, or tools beyond `claude`, `codex` and what macOS ships).
- Swift 6, macOS 15+, App Sandbox off, Hardened Runtime on.
- Layer rule: `ShuttleCore` and `ShuttleUI` never mention a specific CLI. Homebrew is not a CLI and may be named there. Cask names, wire names and CLI paths live in `ClaudeEngine`, `CodexEngine` or `scripts/`.
- Comments: none by default, one line at most. Longer reasoning goes in `docs/notes/implementation-notes.md` under a heading.
- All committed text in English.
- Never commit unless Chris asks. Before a commit: `codex review --uncommitted -c model="gpt-6.3-astra" -c model_reasoning_effort="high"`, verify each finding against real behavior, fix the ones that hold up.
- Work on `main`.
- Privacy: the drift record stores names only (type, subtype, method, item type), never message text, paths, ids or tool input. Scripts never print or save the account email, organization or any id. The history check prints counts only and never changes or copies a session.
- Without `--live`, the check command sends no message to a model.
- Real-CLI runs unset every `CLAUDE*`, `ANTHROPIC*`, `MCP_*`, `CODEX_*` and `OPENAI_*` variable. Stop only processes the run started, by PID.
- Tests never write under `~/.claude`, `~/.codex` or `~/Library/Application Support/Shuttle`. The real-history check only reads.

## Review Focus

1. **Homebrew's CLI is missing but another copy exists.** Shuttle must report the CLI as missing and say how to install it, not start the desktop app's copy. Test: Task 2 `ignoresACopyOutsideHomebrew`, `ignoresTheLoginShellsCopy`.
2. **A new message type that arrives per token.** Thousands of notes for one name must write the file once. Test: Task 4 `manyNotesOfOneNameWriteOnce`.
3. **A drift file that is corrupt, or a name that is very long.** The recorder starts empty and replaces the file; a name is cut to 80 characters. Test: Task 4 `corruptFileStartsEmpty`, `longNamesAreCut`.
4. **A name Shuttle ignores on purpose shows up as drift.** Every name in every fixture must be listed as handled or ignored. Test: Task 4 `everyFixtureLineIsClassified` (both engines).
5. **The check command tests one copy and records another.** The version it prints, the copy the live tests run and the version `--record-tested` writes must be the same executable. Check: Task 5 Step 7.

---

## File Structure

| File | Responsibility |
|---|---|
| `Packages/Sources/ShuttleCore/CLI/HomebrewInstall.swift` | Says whether an executable belongs to Homebrew, which cask or formula, and its upgrade command |
| `Packages/Sources/ShuttleCore/CLI/CLILocator.swift` | Finds a CLI in Homebrew only |
| `Packages/Sources/ShuttleCore/CLI/CLIVersion.swift` | `X.Y.Z` parsing and comparison, and running `--version` with a time limit |
| `Packages/Sources/ShuttleCore/Engine/EngineInstallation.swift` | What Settings shows about an installed CLI |
| `Packages/Sources/ShuttleCore/Engine/DriftRecorder.swift` | The record of unrecognized and unreadable names |
| `Packages/Sources/ClaudeEngine/ClaudeTestedVersion.swift`, `Packages/Sources/CodexEngine/CodexTestedVersion.swift` | The version the live tests last passed on; written by the check command |
| `Packages/Sources/ClaudeEngine/Wire/ClaudeWireDrift.swift`, `Packages/Sources/CodexEngine/Wire/CodexWireDrift.swift` | Lists of handled and ignored names; classify one line or message |
| `scripts/check-clis.sh` | The one check command |
| `scripts/cli/claude_startup.py` | Starts Claude as Shuttle does, sends no message, checks sign-in and discovery |
| `scripts/cli/codex_schema.py` | Summarizes the installed Codex schema's methods and diffs it against the committed summary |
| `Packages/Tests/CodexEngineTests/Fixtures/codex-schema-methods.json` | The committed method summary |
| `Packages/Tests/*/RealHistoryTests.swift` | Opt-in, read-only check of the newest saved sessions |
| `scripts/cli/record_claude.py`, `record_codex.py`, `scrub.py`, `private_check.py`, `shape_diff.py` | Recording tools |
| `docs/updating.md` | The routine for each CLI update |

---

### Task 1: Move Claude Code to Homebrew's stable cask

No code. The two casks conflict, so the old one goes first.

- [ ] **Step 1: Check nothing runs from the Homebrew copy.** `ps -axo pid,command | grep '[C]askroom/claude-code'` prints nothing, and Shuttle is not running.
- [ ] **Step 2: Swap the casks.** `brew uninstall --cask claude-code@latest`, then `brew install --cask claude-code`. Never pass `--zap`: it would remove `~/.claude`.
- [ ] **Step 3: Verify.** `/opt/homebrew/bin/claude --version` prints the stable version, and `readlink /opt/homebrew/bin/claude` is under `Caskroom/claude-code/`. `~/.claude` and `~/.local/bin/claude` are untouched.

### Task 2: Find the CLIs in Homebrew only

**Files:**
- Create: `Packages/Sources/ShuttleCore/CLI/HomebrewInstall.swift`, `Packages/Tests/ShuttleCoreTests/HomebrewInstallTests.swift`
- Modify: `Packages/Sources/ShuttleCore/CLI/CLILocator.swift`, `Packages/Tests/ShuttleCoreTests/CLILocatorTests.swift`, `ClaudeEngine.swift` and `CodexMessages.swift` (the "not found" sentences), every test that passes `candidateFolders:`, `docs/notes/implementation-notes.md` ("Finding the CLI")

**Interfaces:**
- Produces:

```swift
public struct HomebrewInstall: Sendable, Equatable {
    public static let defaultPrefixes = ["/opt/homebrew", "/usr/local"]
    public let name: String
    public let isCask: Bool
    public var upgradeCommand: String { get }
    public init?(executable: URL, prefixes: [String] = defaultPrefixes)
}
```

  `init?` follows links and succeeds only when the result is under `<prefix>/Caskroom/<name>/` (`isCask` true) or `<prefix>/Cellar/<name>/`. Prefixes are resolved too, so a prefix behind a link still matches. `upgradeCommand` is `brew upgrade --cask <name>` or `brew upgrade <name>`.

- Changes: `CLILocator.init(shell:fileManager:home:homebrewPrefixes:)` replaces `candidateFolders`. `locate(_:)` returns `<prefix>/bin/<name>` (not the link's target) for the first prefix where that file is executable and `HomebrewInstall(executable:prefixes:)` is non-nil. It no longer asks the login shell. `environment()` is unchanged.

- [ ] **Step 1: Write the failing tests.** `HomebrewInstallTests`, on a temp prefix with real links:
  - `caskIsRecognized`: `bin/claude` → `Caskroom/claude-code/2.1.352/claude` gives name `claude-code`, `isCask` true, `upgradeCommand == "brew upgrade --cask claude-code"`.
  - `versionedCaskKeepsItsName`: `Caskroom/claude-code@latest/…` gives `claude-code@latest`.
  - `formulaIsRecognized`: `Cellar/codex/0.179.0/bin/codex` gives `codex`, `isCask` false, `"brew upgrade codex"`.
  - `aFileOutsideHomebrewIsNot`: a plain script in `bin`, and a link from `bin` to a folder outside the prefix, both give nil.

  `CLILocatorTests`, replacing the candidate-folder and `whence` tests:
  - `findsAHomebrewInstall`, `secondPrefixIsSearched`, `reportsMissing`.
  - `ignoresACopyOutsideHomebrew`: `bin/claude` links outside the prefix → nil.
  - `ignoresTheLoginShellsCopy`: a `FakeShell` that would answer `whence` with an executable → nil, and the shell is never asked to locate.
  - Keep `locateCachesHits`, `locateDoesNotCacheMisses`, `cachedHitThatIsGoneIsSearchedAgain` and every `environment…` test, on the new sandbox.
- [ ] **Step 2: Run them and watch them fail.** `cd Packages && swift test --filter 'HomebrewInstallTests|CLILocatorTests'`.
- [ ] **Step 3: Implement.** Then change the two sentences: Claude "Claude Code was not found in Homebrew. Run “brew install --cask claude-code”, then try again." and Codex "Codex was not found in Homebrew. Run “brew install --cask codex”, then try again."
- [ ] **Step 4: Update the callers** (`candidateFolders: []` → `homebrewPrefixes: []`) and run `swift test`. Expected: all pass.
- [ ] **Step 5: Rewrite "Finding the CLI" in the notes.**

### Task 3: Show which CLI is in use

**Files:**
- Create: `Packages/Sources/ShuttleCore/CLI/CLIVersion.swift`, `Packages/Sources/ShuttleCore/Engine/EngineInstallation.swift`, `ClaudeTestedVersion.swift`, `CodexTestedVersion.swift`, tests `CLIVersionTests.swift`, `EngineInstallationTests.swift`
- Modify: `AgentEngine.swift`, `Workspace.swift`, `ClaudeEngine.swift`, `ClaudeVersion.swift`, `CodexEngine.swift`, `SettingsView.swift`, `WorkspaceSettings.swift`, `ClaudeVersionTests.swift`

**Interfaces:**
- Produces:

```swift
public struct CLIVersion: Sendable, Hashable, Comparable, CustomStringConvertible {
    public init?(_ text: String, after prefix: String = "")
    public static func output(of executable: URL, environment: [String: String],
                              limit: Duration = .seconds(5)) async -> String?
}

public struct EngineInstallation: Sendable, Equatable {
    public let productName: String
    public let executable: URL
    public let version: CLIVersion?
    public let source: String?
    public let updateCommand: String?
    public let testedVersion: CLIVersion?
    public var summary: String { get }
    public init(productName: String, executable: URL, versionOutput: String?, versionPrefix: String = "",
                testedVersion: String?, homebrewPrefixes: [String] = HomebrewInstall.defaultPrefixes)
}

// AgentEngine, with a default that returns nil:
func installation() async -> EngineInstallation?

// Workspace:
public private(set) var installations: [EngineID: EngineInstallation]

enum ClaudeTestedVersion { static let version: String? = nil }
enum CodexTestedVersion { static let version: String? = nil }
```

  `CLIVersion.init?` reads `X.Y.Z` at the start of the trimmed text, after `prefix` (`""` for Claude, `"codex-cli "` for Codex). Text that starts with anything else gives nil, as `ClaudeVersion` does today. `source` is `"Homebrew"` when the executable is a Homebrew install, else nil.

  `summary`, parts joined with `" · "`:

  | State | Text |
  |---|---|
  | version equals tested | `Claude Code 2.1.352 · Homebrew · Tested` |
  | newer | `Claude Code 2.1.360 · Homebrew · Newer than the last tested version (2.1.352)` |
  | older | `Claude Code 2.1.340 · Homebrew · Older than the last tested version (2.1.352)` |
  | no tested version | `Claude Code 2.1.352 · Homebrew · Not tested yet` |
  | unreadable version | `Claude Code · Homebrew · Version not readable` |
  | not Homebrew | the source part is the executable's path |

  Product names: "Claude Code" and "Codex".

- [ ] **Step 1: Write the failing tests.** `CLIVersionTests`: `2.1.353 (Claude Code)\n` and `codex-cli 0.179.0` parse; `v2.1.3`, `Claude 2.1.3`, `2.1`, `""` don't; `2.1.9 < 2.1.345 < 2.10.0`. `EngineInstallationTests`: one test per row of the table, on a temp Homebrew prefix. `ClaudeVersionTests`: the warning ends with the install's upgrade command, or with "Update Claude Code." when there is none.
- [ ] **Step 2: Run them and watch them fail.**
- [ ] **Step 3: Implement the core types.** Move the `--version` runner from `ClaudeVersion.output` to `CLIVersion.output`.
- [ ] **Step 4: Fill them in from each engine and gather them in `Workspace`** beside the advisories.
- [ ] **Step 5: Show the line in Settings.** `AgentSettings` gains `installation: String?` and `installationPath: String?`. The row is `.font(.callout)`, secondary text, first in the agent's section, with the path as its `.help`. The sidebar is unchanged: "newer than tested" is normal and stays in Settings.
- [ ] **Step 6: Run `swift test` and `scripts/build.sh`.**

### Task 4: Record what Shuttle doesn't recognize

**Files:**
- Create: `Packages/Sources/ShuttleCore/Engine/DriftRecorder.swift`, `ClaudeWireDrift.swift`, `CodexWireDrift.swift`, tests `DriftRecorderTests.swift`, `ClaudeWireDriftTests.swift`, `CodexWireDriftTests.swift`
- Modify: `ClaudeEngine.swift`, `ClaudeLiveSession.swift` (`route`), `ClaudeWireEvent.swift` (`WireInit.claude_code_version`), `CodexEngine.swift`, `CodexLiveSession.swift` (`receive`), `Workspace.swift`, `SettingsView.swift`, `WorkspaceSettings.swift`, `Shuttle/ShuttleApp.swift`

**Interfaces:**
- Produces:

```swift
public enum DriftReason: String, Codable, Sendable { case unrecognized, unreadable }

public struct DriftEntry: Codable, Sendable, Equatable {
    public let engine: String
    public let name: String
    public let reason: DriftReason
    public let cliVersion: String?
    public var count: Int
    public let firstSeen: Date
    public var lastSeen: Date
}

public actor DriftRecorder {
    public init(file: URL?, maxEntries: Int = 200, maxNameLength: Int = 80,
                now: @escaping @Sendable () -> Date = Date.init)
    public nonisolated func note(engine: EngineID, name: String, reason: DriftReason, cliVersion: String?)
    public func entries() async -> [DriftEntry]
    public func flush() async
    public static func report(_ entries: [DriftEntry]) -> String
}

struct DriftFinding: Equatable { let name: String; let reason: DriftReason }   // one per engine module

enum ClaudeWireDrift {
    static let handled: Set<String>
    static let ignored: Set<String>
    static let mustDecode: Set<String>
    static func findings(in line: Data, decoded: Bool) -> [DriftFinding]
}

enum CodexWireDrift {
    static let handledNotifications: Set<String>
    static let ignoredNotifications: Set<String>
    static let handledRequests: Set<String>
    static let handledItems: Set<String>
    static let ignoredItems: Set<String>
    static func findings(in incoming: CodexIncoming) -> [DriftFinding]
}
```

  The recorder's key is `(engine, name, reason, cliVersion)`. `note` is nonisolated and hands off to the actor, so a caller never waits. The file is written when a key is new and in `flush()`; write failures are ignored. `file: nil` keeps it in memory. The app's file is `<storage>/drift.json`.

  Claude names: `type:<type>`, `system:<subtype>`, `control_request:<request.subtype>`, `block:<content[].type>` (assistant and user lines), `stream:<event.type>`, `delta:<event.delta.type>`. A name in neither `handled` nor `ignored` is *unrecognized*. A line whose name is in `mustDecode` and for which `decoded` is false is *unreadable*. `mustDecode` holds only lines that never decode to nothing on purpose; the fixture test proves each one.

  Codex names: `notification:<method>`, `request:<method>`, `item:<params.item.type>` for `item/started` and `item/completed`. Codex records *unrecognized* only.

- [ ] **Step 1: Write the failing recorder tests.** `noteAddsAnEntry`, `repeatedNotesCount`, `manyNotesOfOneNameWriteOnce` (10,000 notes, one write before `flush`, count 10,000 after), `newNameWritesAtOnce`, `corruptFileStartsEmpty`, `entriesStopAtTheCap`, `longNamesAreCut` (a 500-character name is stored as 80), `reasonsAreSeparateEntries`, `entryStoresNamesOnly` (`Mirror` shows exactly the seven properties above), `reportListsNewestFirst`.
- [ ] **Step 2: Implement `DriftRecorder`.** Run the tests.
- [ ] **Step 3: Write the failing classifier tests**, for each engine: `everyFixtureLineIsClassified` (no finding for any line of any fixture, with `decoded` taken from the real decoder), `handledAndIgnoredDoNotOverlap`, one `…IsReported` test per name position with a made-up name, `notJSONReportsNothing`, and for Claude `unreadablePermissionPromptIsReported` (a `can_use_tool` line with `request` replaced by a string).
- [ ] **Step 4: Implement the classifiers.** Fill the sets from the decoders' `case` labels (handled) and the fixtures (ignored). Claude's six ignored types are named in "Why".
- [ ] **Step 5: Wire the sessions.** Both engines take `drift: DriftRecorder? = nil`. `ClaudeLiveSession.route` classifies every line except one that decoded to a stream event, using `claude_code_version` from `system/init` once seen. `CodexLiveSession.receive` classifies every incoming message; the version comes from the engine's `--version` reading, nil until it is known.
- [ ] **Step 6: Show it.** `Workspace` takes the recorder and exposes `driftEntries`, read when Settings opens. An agent's section shows "2 unrecognized message types" with a "Copy" button (the `report` text) only when it has entries. The app flushes in `applicationWillTerminate`.
- [ ] **Step 7: Run `swift test` and `scripts/build.sh`.** The thread must look exactly as before: `FixtureReplayTests` and the Codex replay tests pass unchanged.
- [ ] **Step 8: Notes.** New section "Drift record": what is stored, the cap, the write rule, why names only, how to add a name.

### Task 5: The check command

**Files:**
- Create: `scripts/check-clis.sh`, `scripts/cli/claude_startup.py`, `scripts/cli/codex_schema.py`, `Packages/Tests/CodexEngineTests/Fixtures/codex-schema-methods.json`, `CodexSchemaTests.swift`, `ClaudeEngineTests/RealHistoryTests.swift`, `CodexEngineTests/RealHistoryTests.swift`
- Modify: `LiveClaudeTests.swift`, `Support/LiveCodex.swift` (honor an executable named in the environment)

**Interfaces:**
- Produces: `scripts/check-clis.sh [--claude PATH] [--codex PATH] [--live] [--record-tested]`. Exit 0: everything checked passed. Exit 1: a check failed. Exit 2: a CLI is missing or doesn't answer `--version`. Without a path it uses `/opt/homebrew/bin/<name>`, then `/usr/local/bin/<name>`, and requires a Homebrew install, as `CLILocator` does. It never reads `PATH` to find a CLI.
- Produces: environment names the tests read. `SHUTTLE_CLAUDE_EXECUTABLE`, `SHUTTLE_CODEX_EXECUTABLE`: the executable the live and history tests use. `SHUTTLE_REAL_HISTORY=1`: enables `RealHistoryTests`. `SHUTTLE_CODEX_SCHEMA=<file>`: the method summary `CodexSchemaTests` checks instead of the committed one.
- Produces: `codex-schema-methods.json` = `{"version": "0.179.0", "clientRequests": [...], "serverRequests": [...], "serverNotifications": [...]}`, each list sorted.

| Check | Passes when |
|---|---|
| Claude startup | The CLI answers `initialize` with a subscription sign-in, at least one model, and the scratch skill and scratch command in its lists. No user message is sent. |
| Codex schema | Every method Shuttle sends or handles is in the installed schema. Methods added or removed since the committed summary are listed, as are server requests Shuttle doesn't handle. |
| Recent history | Shuttle's readers open the five newest saved sessions of each agent. Prints counts of entries and of line types the reader doesn't know. |
| Test suite | `swift test` passes. |

- [ ] **Step 1: `claude_startup.py`.** Arguments: `--claude PATH`, `--extra-arg ARG` (repeatable), `--timeout 60`. It makes a temp project with `.claude/skills/shuttle-check/SKILL.md` and `.claude/commands/shuttle-check-command.md`, starts the CLI there with the arguments `ClaudeArguments.build` produces for a new session, writes one `initialize` control request, reads until its `control_response`, then closes stdin and waits. It prints one line per fact (`signed in: subscription`, `models: 13`, `skill found: yes`, …), never a value from the account block, and exits 1 on any miss. A personal `CLAUDE.md` and the MCP server count are reported, not required.
- [ ] **Step 2: Prove it fails on bare mode.** `python3 -I scripts/cli/claude_startup.py --claude /opt/homebrew/bin/claude --extra-arg --bare` exits 1 and names the sign-in.
- [ ] **Step 3: `codex_schema.py` and `CodexSchemaTests`.** The script generates the schema into a temp folder, writes the summary to `--out FILE`, prints methods added and removed against `--baseline FILE`, and with `--update` rewrites the baseline. It exits 2 when generation fails or `ServerNotification.json` is missing, leaving the baseline alone. The tests: `everyRequestShuttleSendsIsInTheSchema` (inline list), `sentListMatchesTheSources` (every `"a/b"`-shaped literal passed to a request call in `Sources/CodexEngine` is in the list, and the reverse), `everyMessageShuttleHandlesIsInTheSchema` (`CodexWireDrift.handledNotifications`, `ignoredNotifications`, `handledRequests`). The test prints `UNHANDLED <method>` for each server request in the schema that isn't handled.
- [ ] **Step 4: `RealHistoryTests`.** Enabled only by `SHUTTLE_REAL_HISTORY=1`. Claude: the five newest `~/.claude/projects/*/*.jsonl`, read with `ClaudeHistoryReader.entries(from:storedChecklist:)`; a file with a `user` and an `assistant` line must give at least one entry. Codex: the five newest threads from `CodexEngine().sessions(in:)` for the folders named in the newest rollout files, read with `history(of:in:)`. Both print counts only.
- [ ] **Step 5: `check-clis.sh`, free checks.** Resolve both CLIs, print `claude 2.1.352 · /opt/homebrew/bin/claude · Homebrew` for each, build the tests once, then run the four checks at the same time and print one line per check and a final `OK` or what broke. Every CLI call has a time limit; on exit the script stops only its own children.
- [ ] **Step 6: `--live` and `--record-tested`.** `--live` runs `LiveClaudeTests` then `LiveCodexTests` with the foreign variables unset. A failed suite is rerun once and the output says so. `--record-tested` requires `--live`, and after every check passes rewrites the two tested-version files with the versions it printed in Step 5.
- [ ] **Step 7: Check Review Focus 5.** `scripts/check-clis.sh --claude ~/.local/bin/claude` prints the desktop copy's version, and the startup check's `init` reports the same version.
- [ ] **Step 8: Notes.** New section "CLI checks".

### Task 6: Put the recording tools in git

Build a small clean set from the spike scripts that proved useful (`h.py`, `scrub.py`, the `p6a`/`p7b` Codex harness). Don't commit the spike folder.

**Files:**
- Create: `scripts/cli/record_claude.py`, `scripts/cli/record_codex.py`, `scripts/cli/scrub.py`, `scripts/cli/private_check.py`, `scripts/cli/shape_diff.py`, `scripts/cli/README.md`

**Interfaces:**
- `python3 -I scripts/cli/record_claude.py --claude PATH --scenario NAME --out DIR` writes `claude-<NAME>.ndjson` (stdout) and `claude-<NAME>.sent.ndjson` (stdin), scrubbed. `record_codex.py` writes `codex-<NAME>.jsonl`. Scenarios: `initialize`, `edit`, `approval`, `background-task`, `interrupt`, `resume`. Each uses the smallest model (haiku; `gpt-6-luna` at low effort).
- `scrub.py` replaces the home folder, user name, emails, account and organization fields, and tokens. For account blocks it keeps an approved list of fields and drops the rest.
- `private_check.py FILE…` exits 1 and names the line when a file still holds the user name, the home path, an email address or a token-shaped string.
- `shape_diff.py OLD NEW` prints added and removed shapes and exits 1 when there are any. A shape is `(type, subtype)` for Claude or `(direction, method)` for Codex, with the set of key paths under it (array indexes as `[]`). Values are ignored.

- [ ] **Step 1: `shape_diff.py`.** A fixture against itself prints nothing; a copy with one key added to a `result` line reports that key path.
- [ ] **Step 2: `scrub.py` and `private_check.py`.** Every committed fixture passes `private_check.py`.
- [ ] **Step 3: The recorders.** Record `initialize` for each CLI (no tokens) and `shape_diff` it against the matching fixture.
- [ ] **Step 4: One paid scenario per CLI** (`edit`), then `private_check.py` and `shape_diff.py`. The others are recorded when a change needs them; old fixtures stay, because saved sessions from older versions still have to open.

### Task 7: The routine, the inventory and the baseline

**Files:**
- Create: `docs/updating.md`
- Modify: `CLAUDE.md` (link it), `docs/notes/implementation-notes.md` ("CLI assumptions"), `ClaudeVersionTests.swift`, `LiveClaudeTests.swift`

- [ ] **Step 1: `docs/updating.md`.** The routine: before upgrading, `scripts/check-clis.sh --claude ~/.local/bin/claude` previews the newer copy; `brew upgrade --cask claude-code codex`; `scripts/check-clis.sh`; then `--live --record-tested`; on failure, hand the output to an agent (read the release notes, record the changed behavior, write a failing test, fix the engine module, rerun). Also: what to do if a release makes `--bare` the default, and the general upkeep list (macOS and Xcode betas, Swift versions as their own change, new CLI features as product choices).
- [ ] **Step 2: "CLI assumptions" in the notes.** Each assumption, where it lives, which test covers it: the two feature variables in `ClaudeEngine.launch`, `ClaudeBundledCatalog`, `ClaudeVersion.oldestSupported` and the February 16, 2027 date, the flags in `ClaudeArguments`, the history paths, `codex app-server` with `experimentalApi: true`.
- [ ] **Step 3: The tripwire.** `ClaudeVersionTests.autoModeDateStillAhead` fails from 2027-02-01 on, with a message that says to re-check the advisory's wording and version floor.
- [ ] **Step 4: Project instructions test.** `LiveClaudeTests.projectInstructionsAreLoaded` writes a code word into the scratch project's `CLAUDE.md`, asks for it, and expects it in the reply.
- [ ] **Step 5: Baseline.** `scripts/check-clis.sh`, then `--live --record-tested`. A live failure here is the first real drift: fix it or report it.

---

## Left out

- **Updating the CLIs from Shuttle.** Chris decides when his tools change.
- **Cloud CI.** The useful checks need the signed-in CLIs.
- **A scheduled job.** The Settings line already says when a check is due.
- **Replying to unknown Claude control requests.** Recorded first.
- **Committing the full Codex schema** (about 6.7 MB). The method summary is enough to test against and small enough to diff.

---

## What was built differently

Decided while building, with the reason for each.

- **Task 2.** `CLILocator.shellQuoted` and its two tests are gone: its only caller was the login-shell lookup this plan removes.
- **Task 3.** The CLI line sits under the agent's name in the section heading, not as the section's first row. A row added 38 pt per agent; the heading line adds 17. `CLIVersion` also has `init(_:_:_:)` for constants.
- **Task 4.** `DriftRecorder` is a `final class` with a lock and a synchronous `note`, not an actor. An actor needed a task per note, which loses ordering and starts thousands of tasks for a per-token event. `DriftFinding` lives in `ShuttleCore`. Codex's version comes from the `initialize` answer's `userAgent`, not from `--version`. The Settings button reads "Copy List".
- **Task 4.** `system:hook_started` and `system:hook_response` are on Claude's ignored list. They appear at startup on this Mac (user hooks) and in no fixture, because the old scrubber dropped them.
- **Task 5.** The three test-backed checks run as one `swift test`: SwiftPM queues concurrent runs on one build folder, so running them side by side gains nothing. Unknown line types in real Claude history are counted, not failed: the newest real files hold about twenty the reader skips on purpose. The Codex history check reads folders from the 200 newest files, because one-off runs and subagents are not listed by the server. `--record-tested` refuses `--claude` and `--codex`.
- **Task 6.** Scenarios `initialize`, `edit`, `approval`, `interrupt` and `resume` exist for both CLIs and `background-task` for Claude only; each was recorded and replayed once. No new fixture was committed: against all fixtures the fresh recordings add only fields no decoder reads. `shape_diff.py` takes a folder as OLD, collapses keys that are ids and skips tool input. Codex account notifications keep approved fields instead of being emptied, because plan usage is mapped from them.
- **Added after the plan: feature checks.** Chris asked what else the check could cover. `RealClaudeTests` and `RealCodexTests` run Shuttle's own code against the real CLIs with no message sent (catalog with skills and plugins, every control, plan usage, context, settings; for Codex the catalog, modes, plan usage and settings changes), and `check-clis.sh` reports them as "Features that need no reply". Seven live tests cover what needs a reply: Claude's checklist, subagent, compact, a skill run from its command and a file attachment, and Codex's image attachment. A live Codex checklist test failed at first, which showed that Codex checklists could never appear: Codex's plan tool is off by default and Shuttle never turned it on. Chris chose to turn it on for every session; `thread/start` and `thread/resume` now send the setting and `liveChecklistAppears` passes. `docs/updating.md` has the feature-by-feature table and "When Shuttle gains a feature".
- **From the review.** The drift record drops a name not seen for 30 days and makes its folder; the check command refuses a missing path value, unsets the live switches, makes `--claude` and `--codex` paths absolute, and reads a plain copy of the test log (a `grep -q` on a pipe failed at random under `pipefail`); GitHub tokens are matched by the scrubber and the privacy check.
