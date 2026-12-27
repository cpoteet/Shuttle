# Shuttle Plan 15: search inside conversations

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans
> to implement this plan task-by-task. Steps use checkbox (`- [x]`) syntax for tracking.

**Goal:** ⌘F opens a window that finds any session in the sidebar by what was said in it, and opens it at that message.

**Architecture:** `SearchIndex`, an actor in ShuttleCore, keeps the text of each session in a SQLite FTS5 file, read through
`AgentEngine.history(of:in:)`. `SessionSearch`, on the main actor, brings it up to date while the window is open and
holds the query, results and choice. `SearchWindow` in ShuttleUI draws that. `Workspace.open(_:at:)` leaves a
`ThreadTarget`, which `ThreadView` scrolls to.

**Tech Stack:** Swift 6, SwiftUI, the system's SQLite (`import SQLite3`), Swift Testing.

**Spec:** `docs/superpowers/specs/2026-12-27-session-search-design.md`. **Mockup:** `.superpowers/mockup/search.html`, layout A.

## Global Constraints

- No commit until Chris asks. Shuttle Dev only; never open or change Shuttle or its data.
- No third-party dependencies. macOS 15+, Swift 6. Core and interface name no CLI.
- Nothing runs while the search window is closed.
- Comments: none by default, one line at most; longer notes in `docs/notes/implementation-notes.md`.
- Sizes, corners, colors and timings only from `TypeSize`, `Corner`, `ActivityPalette` and `Motion`.
- Exact words: tooltip `Search (⌘F)`; menu item `Search Sessions`; placeholder `Search titles and conversations`;
  `No session mentions “<query>”`; `Reading 40 of 212 sessions…`; `Searching titles only`.

## Review Focus

- A query with quotes, `*`, `-`, `:` or `AND` in it is text to find, never FTS syntax or an error. (Task 2)
- A session read while its agent is still writing is read again the next time, also within the same second. (Task 3)
- Return pressed before the results for the last letters arrive opens a result of the query shown, not an old one. (Task 3)
- An agent whose list fails or is late: none of its sessions are dropped from the index. (Task 3)
- Typing in an input method (Japanese, Chinese): Return and the arrows belong to it while it composes. (Task 4)

## Files

| File | Holds |
|---|---|
| `ShuttleCore/Search/SearchPassage.swift` | What text of a history is searched, and whose it is |
| `ShuttleCore/Search/SearchIndex.swift` | The database: update, drop, search |
| `ShuttleCore/Search/SessionSearch.swift` | One window's state: updating, query, results, choice |
| `ShuttleUI/Search/SearchWindow.swift`, `SearchResultRow.swift` | The window and a row |
| `ShuttleUI/Thread/ThreadJump.swift` | Which row an item is in, and how the thread gets there |

### Task 1: The thread opens at a message

**Tried on 2026-12-27** in a throwaway copy, with made-up threads in a hosted window:

- `scrollPosition.scrollTo(id: rowID, anchor: .top)` alone lands exactly (0 pt off) up to 1,600 rows, opening there or
  already open, and stays. From 2,400 rows it does nothing for some places.
- Going near the place first lands exactly up to 4,000 rows, in 0 to 2 steps, under 0.2 s in all but one case (under
  0.7 s: 4,000 rows, near the start). The longest real session has about 770 messages and tool calls.
- After it, real wheel events move the thread both ways and it stays; a running reply doesn't pull it away. A scroll made
  in code, not by the reader, was once taken back, so test with real events only.

**Files:** create `ShuttleUI/Thread/ThreadJump.swift`; modify `ThreadView.swift`, `Workspace/Workspace.swift`,
`Workspace/WorkspaceStatus.swift`, `Shuttle/Views/MainWindow.swift`; test `ShuttleUITests/ThreadJumpTests.swift`,
`ShuttleCoreTests/WorkspaceStatusTests.swift`.

**Produces:**
- `public struct ThreadTarget: Equatable, Sendable { let ref: SessionRef; let itemID: String; let request: Int }`
- `Workspace.threadTarget: ThreadTarget?` (public, set internally); `Workspace.open(_ ref: SessionRef, at itemID: String)`.
  Any other selection or `open(_:)` clears it.
- `ThreadJump.rowID(for itemID: String, in rows: [ThreadRow], model: SessionModel) -> String?`
- `ThreadView.init(…, target: ThreadTarget? = nil)`

- [x] Failing tests for `rowID`: an item with its own row gives that row; one inside a `.work` row gives the work row; one
  hidden by "Answers only" gives the nearest row of its turn, a later one before an earlier one; an unknown id gives nil
- [x] Failing tests in a hosted window (as `ThreadFollowingTests` makes one), with replies of 1 to 90 sentences and code
  blocks, for 100, 400 and 2,000 turns, at 2%, 50% and 97% of the thread, both opening there and already open:
  `landsOnTheMessage` (after 1 s the row's top is within 40 pt of the top of the view, or the thread is at its end),
  `staysThere` (it moved less than 2 pt between 0.6 and 1.2 s), `aRunningReplyDoesNotPullItAway`,
  `theReaderScrollsAwayDuringTheJump` (the jump gives up), `theSameTargetAgainJumpsAgain`
- [x] Failing test `openingAtAnItemSetsTheTarget`: `open(ref, at: "x")` selects, counts `openCount`, sets the target with a
  new `request`; `open(ref)` clears it
- [x] Implement. The way there: ask for the row by its id and wait 30 ms; if it isn't laid out, go to
  `guess * content height`, wait 30 ms, ask again. `guess` starts at the row's index over the row count; when all
  laid-out rows are before the wanted one it becomes the lower bound, when all are after it the upper, and the next
  guess is the middle. At most 14 steps, then the thread stays where it got. The jump stops the ride and following first, as `editorOpened` does, and any `ReaderScroll` ends it. The
  row's outline is `ActivityPalette.selected`, 2 pt, `Corner.block`, and goes after 2 s with `Motion.move.fade()`; a new
  timing goes into `MotionTests`' list
- [x] `swift test --filter "ThreadJumpTests|ThreadFollowingTests|WorkspaceStatusTests"` passes

### Task 2: The index

**Files:** create `Search/SearchPassage.swift`, `Search/SearchIndex.swift`; test `ShuttleCoreTests/SearchPassageTests.swift`,
`SearchIndexTests.swift`, `ClaudeEngineTests/SearchPassageIDTests.swift`, `CodexEngineTests/SearchPassageIDTests.swift`.

**Produces:**
- `public struct SearchPassage: Equatable, Sendable { let itemID: String; let speaker: Speaker; let text: String }`,
  `enum Speaker: Equatable, Sendable { case user, agent, session(String) }`
- `SearchPassage.all(in entries: [HistoryEntry]) -> [SearchPassage]`
- `actor SearchIndex { init(file: URL) throws }` with
  `stamps() -> [SearchKey: Date]`, `replace(_ key: SearchKey, stamp: Date, passages: [SearchPassage])`,
  `drop(_ keys: Set<SearchKey>)`, `find(_ query: String) -> [SearchHit]`
- `struct SearchKey: Hashable, Sendable { engine: EngineID; sessionID: String }` (the agent's id);
  `struct SearchHit: Equatable, Sendable { key; itemID; speaker; snippet: String; marks: [Range<Int>] }`, one per session

- [x] Failing tests for passages: user text, replies, `.commandOutput`, session lines (named after the other session; `.sent`
  is the agent's), `.question` and `.plan` calls (input and result text joined, since Claude keeps it in the result and
  Codex in the input); a text sent twice under one id keeps the last; nothing from other tools, thinking, notices or
  blank text
- [x] Failing tests that every passage's `itemID` is the id of an item in a `SessionModel` that loaded the same entries, over
  the recorded histories of both engines
- [x] Failing tests for the index: `wordsInAnyOrder` ("card approval"), `wordsMatchFromTheirStart` ("app" finds "approval",
  "roval" doesn't), `caseAndAccents` ("resume" finds "Résumé"), `allWordsInOneMessage`, `oneHitPerSession` (most
  relevant, then newest), `syntaxIsText` (`"`, `*`, `-x`, `a:b`, `AND`, `session.ts`, an emoji, only punctuation),
  `replaceForgetsTheOldText`, `aDamagedFileIsMadeAgain`, `anOtherVersionIsMadeAgain`, `onlyTheUserCanRead` (mode 0600,
  also the files SQLite puts beside it)
- [x] Implement. FTS5 with `unicode61 remove_diacritics 2`; each word becomes a quoted prefix term; words with nothing to
  find are left out, and a query with none finds nothing; `PRAGMA user_version` is the version; a session is replaced in
  one transaction
- [x] `swift test --filter "SearchPassage|SearchIndex"` passes

### Task 3: Searching

**Files:** create `Search/SessionSearch.swift`; modify `Workspace.swift`; test `ShuttleCoreTests/SessionSearchTests.swift`.

**Consumes:** `SearchIndex`, `SearchPassage.all`, `Workspace.open(_:at:)`.

**Produces:** `@MainActor @Observable public final class SessionSearch`, held by the app for its lifetime:
- `init(workspace: Workspace, file: URL)`; `func opened()`, `func closed()`; `var query: String`
- `private(set) var results: [SearchResult]`, `progress: (read: Int, of: Int)?`, `isTitlesOnly: Bool`
- `var chosen: SearchResult.ID?`; `func move(by: Int)`; `func openChosen() async -> Bool`
- `struct SearchResult: Identifiable, Equatable { session: SidebarSession; folder: String; agent: String; hit: SearchHit?;
  titleMarks: [Range<Int>] }`
- `Workspace.listedForSearch(_ engine: EngineID) -> [SessionSummary]?`, nil while that agent hasn't answered for every
  section

- [x] Failing tests, with a fake engine that counts and holds back `history` calls: `nothingIsReadBeforeTheWindowOpens`,
  `fourAtATimeNewestFirst`, `onlyChangedSessionsAreReadAgain`, `aSessionReadInTheSecondItChangedIsReadAgain`,
  `closingStopsAfterThoseInHand`, `anUnreadableSessionIsFoundByTitleAndTriedAgain`,
  `aFailedOrMissingListDropsNothing`, `aDeletedSessionGoes`, `aRenamedAgentIDIsUsed` (aliases)
- [x] Failing tests for results: titles first, then the rest, newest first in both; at most 50; an empty query gives the
  most recent; a title match alone opens without a target; a session in two projects once; only the last query's results show; the chosen result stays chosen when
  results arrive; `openChosen` waits for the results of the query as typed; an index that can't be opened gives
  `isTitlesOnly`
- [x] Implement; no `Task` outlives `closed()` but the reads in hand
- [x] `swift test --filter SessionSearchTests` passes

### Task 4: The window

**Files:** create `ShuttleUI/Search/SearchWindow.swift`, `SearchResultRow.swift`; modify `SidebarView.swift`,
`SidebarSessions.swift`, `MainWindow.swift`, `ShuttleApp.swift`, `Workspace.swift`; test `ShuttleUITests/SearchWindowTests.swift`,
`PaletteTests`, and the sidebar's tests.

**Consumes:** `SessionSearch`. **Produces:** `SidebarActions.search: () -> Void` in place of `focusSearch`.

- [x] Failing tests in a hosted window: `theFieldHasTheFocusAtOnce`, `arrowsChooseAndReturnOpens`, `escapeCloses`,
  `aClickOutsideCloses`, `keysNeverReachAnApprovalCard` (Return, Escape and 1 with a card behind),
  `returnWhileComposingOpensNothing`, `theLastSearchIsSelected`, `focusGoesBackToTheMessageBox`, `commandFWhenOpenSelectsTheText`
- [x] Failing tests for the words at the bottom and for no match; `PaletteTests` pairs for the marks, on a plain and on a
  chosen row
- [x] Implement as an overlay of the main window, 500 pt wide: `Corner.card`, the menus' card look, `ActivityPalette.selected`
  behind the words found, `returnChoice` behind the chosen row. VoiceOver reads a row as one element and the window as modal
- [x] Sidebar: the magnifying glass at the right of New session. Remove `SidebarSearchField`, `Workspace.filtered`,
  `isSearching` and their tests
- [x] `swift test --filter "ShuttleUITests|ShuttleCoreTests"` passes

### Task 5: Checks, notes and a look

- [x] `docs/notes/implementation-notes.md`: "Search", "Opening at a message"; "Session lists" without searching.
  `docs/updating.md`: a row in both tables. The first design's ⌘F line
- [x] `RealHistoryTests`: passages from the newest real sessions of both agents are not empty. `scripts/check-clis.sh` passes
- [x] The whole suite passes; build Shuttle Dev
- [x] In Shuttle Dev, both agents, light and dark: the first fill (time and memory against the spec's table), a second
  opening, open at an early, middle and last message, a thread over 400 rows, "Answers only", a running reply, an approval
  waiting behind the window
- [x] Idle processor time and memory with the window closed, before and after: no difference
