# Shuttle Plan 11: Warm Look (Gold) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Shuttle looks like its own icon, moves from one state to the next instead of cutting, and stays as fast as it is.

**Architecture:** All colors, corners, sizes and timings live in `ShuttleUI/Theme`. Every move lays the window out once in its final state and then shifts what is drawn; where something leaves, a still picture of it fades or slides away, so no second thread or panel is ever live. Loops are Core Animation layers (`LoopingLayerView`). The rules that decide something (a folder's color, how long a step shows, what flies, where the message box sits) are pure types with tests; the views only draw them.

**Tech Stack:** Swift 6, SwiftUI, AppKit, Core Animation, Swift Testing.

**Spec:** `docs/superpowers/specs/2026-12-24-warm-look-design.md`, approved by Chris on 2026-12-24. Read all of it first: this plan says where and how, the spec says what and why.

## Global Constraints

- No third-party dependencies. Swift 6, macOS 15+, App Sandbox off, Hardened Runtime on. Newer system features stay behind `#available`.
- Layer rule: `ShuttleCore` and `ShuttleUI` never mention a specific CLI. Everything here works for Claude and Codex alike.
- Comments: none by default, one line at most. Longer reasoning goes in `docs/notes/implementation-notes.md`. Never narrate the change. Clarc license headers stay.
- All committed text in English.
- **Never commit unless Chris asks.** No step below commits. Work on `main`.
- Build, open and test only Shuttle Dev. Never open, quit or drive Shuttle.
- Tests never write under `~/.claude`, `~/.codex` or `~/Library/Application Support/Shuttle`.
- Each task leaves `cd Packages && swift test` passing and updates the note sections it makes untrue.
- Existing tests for following the thread, approval keys, the sidebar and `PaletteTests`' limits are never loosened.
- Timings: quick 0.15 s, swap 0.2 s, move 0.32 s, send 0.42 s; curve `(0.2, 0.8, 0.2, 1)`. With Reduce Motion no move runs and fades stay.
- Corners 6, 10, 14, 20; message box 26; buttons are capsules. Text 11.5, 12.5, 13, 15, 28; code 13; headings in replies 21, 18, 16.
- No click, key or message waits for an animation.
- Exact copy: "Waiting for you", "Nothing running right now.", "What should we do in <folder>?", "What do you want to work on?", "1 of 2".

## Review Focus

1. **The sent message's row never reports where it is** (long thread, reader scrolled up, session switched at once). The bubble must still show; it may never stay hidden. Test: Task 12 `aFlightWithoutATargetGivesUp`.
2. **An approval comes while a work row's pill is on screen.** Rows are `Equatable` and redraw only when their own values change, so the pill could go on weaving. Test: Task 9 `aRunningRowLearnsThatItWaits`.
3. **`workspace.json` holds a thread color this version doesn't know.** One bad value must not make the whole file unreadable and lose every folder. Test: Task 5 `anUnknownThreadKeepsTheFolder`.
4. **The panel is closed while it still slides in, or toggled quickly.** It ends where the last click says, with no picture left behind. Test: Task 7 `aCloseDuringTheSlideEndsClosed`.
5. **The right panel opens on a new session in a small window.** The message box has to leave the middle before the panel covers it. Test: Task 11 `aPanelOverTheThreadSendsTheBoxDown`.

## Decisions this plan makes

The spec left these open. Say so if one is wrong.

- **What leaves is a picture.** Closing a panel, switching a session and answering a card take a still picture of the visible part, and that picture moves or fades. If taking one costs more than 16 ms in a 200-row thread, that move becomes a fade-in of what comes, with nothing leaving. Task 7 decides it by measuring.
- **The first folder is teal**, then orange, gold, red and navy. Red on the first folder would look like an error.
- **The thread scrolls up under a rising card** instead of jumping: the last text stays put, then moves with the card.
- **A step's name changes at most every 0.6 s**, and always to the newest one. Steps in between are only in the list.
- **The ribbon shows from 640 by 560 pt of free space, the small S from 360 by 440.** Below that only the greeting shows.
- **Measuring uses a build of its own**, Shuttle Perf, with a built-in fake agent and its own storage, so no run touches Shuttle Dev's data or the plan.

## Status

Tasks 1 to 5 are done and in one commit (`5edbd89`, 2026-12-24). Chris tried the still look and chose it. Tasks 6 and 7
are done too (`830840b`): one set of timings, Send and Stop as one button, panels that slide, sessions that fade in.
Tasks 8 to 12 were built together in one session, overnight at Chris's wish and without the stops: the weaving threads,
the working pill, the cards, the new session with its ribbon, and the message that flies, with teal links and quieter
words in the sidebar in between. All of it was seen in the VM with a fake agent. No real reply, approval, question or
plan with either agent has been tried (Task 10, Step 6 and Task 13, Step 2), nor VoiceOver by ear (Task 13, Step 3).
The speed runs are done, the last one on the final code. `send_200`, `switch` and `start_send` miss their limit for the
longest hold (Task 12, Step 6): see `docs/notes/performance-warm-look.md`, "The final code". A Codex review and a fresh reviewer went over
the whole change, and Codex once more at the end; what held up is fixed. One finding stays: when the panel opens over a
new session in a small window, it covers the right end of the message box for a moment while both move.

After Task 13 came Chris's changes from trying it (2026-12-25): see "After Task 13" below.

**Next in line:** the extra short waits at a send in a long thread.

## Built differently

Where the code differs from the text below, and why.

- **Cream stays.** Chris tried the large surfaces in gold, found it too much and went back to the cream of the spec's
  table. Gold is for the open session, the picked answer and Chris's messages.
- **Task 1.** `idle` is judged by `cpu_pct` (at most 0.1%), not by 5% of `minstr`: it is 2 to 4 million instructions in
  10 s, so chance alone moves it by half. A third message, `brief`, gets a one-line reply, so the send scenes measure
  the send.
- **Task 3.** Lines are `#E8DCC5` and `#343E51`, a shade stronger than first planned: `#EADFC9` measured 1.14:1 on a tool
  row in the panel and `#333C4E` was too faint at a menu's 60% (limit 1.15). `UserBubbleTests`
  finds the bubble by its blue channel and `LoopingLayersTests` reads the accent in a light window, since both located
  things by the old colors; no limit changed.
- **Task 4.** Symbols say `Font.symbol(_:_:)` instead of being listed in the test. Panel headings are 15, as in the
  mockup, and section headings 13. The composer's and the toolbar's chips are capsules, the + button a circle. A
  running task's log stays 11.5: its card is narrow. The fade is `fadesUnderTitle()` on the thread; `TitleFade` itself is
  internal.
- **Task 5.** `workspace.json` is saved at launch when a folder had no thread. `FolderThread`'s order isn't the
  palette's: `ThreadMark` maps it with `paletteIndex`.
- **Task 6.** The side chat's Ask and Stop are the same button (`SendStopButton`). Hover fades only on fills
  (`hoverFill`), keyed on the pointer, so a selected row and the keyboard's row in a menu light at once. With Reduce
  Motion a row opens at once, without a fade.
- **Task 7, no pictures.** A still picture took 24 to 57 ms of a thread and 37 ms of Activity, over the 16 ms allowed, so
  there is no `StillPicture` and no `StillPictureTests`. A new thread fades in with nothing leaving. A closing panel is
  the panel itself, kept until its move is over with what it last showed: one panel, and an interruption goes on from
  where it is.
- **Task 7, the shift.** The thread moves so that the left edge of its text starts where it was. In a wide window that is
  the 156 pt below; in a narrower one half the panel's width started the text under the sidebar. `PanelMove` therefore
  also takes `oldWidth` and `available`. The tests of the moves are in `PanelMoveTests.swift`.
- **Task 7, the title.** Part 1 hid the toolbar's background, which cost 44% more work to scroll. From
  macOS 26 on it is hidden only while no thread shows; with one it looks the same without.

- **Task 8.** `WeaveView(.pill)`, without a `size:` label, which `ThemeTests` would read as a text size. The icon's period
  is its own 14 pt: with 24 the two threads looked like one arch where they meet. `StatusIcon(color:)` and the spinner's
  `tint` are gone, with the test that was their only user.
- **Task 8, Activity.** Chris found the five threads alone "kinda weird" and asked for a move in and out of the task
  list: they run out to the right as the first task fades in, and tasks move to their places.
- **Task 9.** `WorkingPill` is only the line at the end. A work row is drawn by `PillRow` and `StepsLayout` around the same
  view it is afterwards, so steps opened in the pill stay open when the turn ends.
- **Task 9, opening the pill** keeps a reader at the end there, with the label under the pointer. As an expand like any
  other it pushed the label out of view and stopped following.
- **Task 10, no picture.** The card itself sinks (`ApprovalStage`), and the next one fades in within the card that stands.
  There is no `StillPicture`.
- **Task 10, the scroll.** Not `scrollToBottomSoon(_ motion:)`: SwiftUI didn't animate that scroll. `EndRide` steps the
  scroll view by a display link.
- **Task 10, small things.** A tool card shows its tool's own symbol, `terminal` for a command. The last tab of several
  questions is titled "Your answers". `ApprovalScrollBlock` takes its height in one pass, since a new card had three.

- **Colors after Task 10.** Links went from blue to teal, and only words that need Chris have a color in the sidebar. See
  the spec's "Color".
- **Task 11.** The greeting and the ribbon never move while a draft grows: the box takes one line upward, then grows down.
  The ribbon is lower than 216 pt where there is less room. `StartPlacement` also gives `greetingHeight`.
- **Task 12.** The text's copy stands in the box's place from the moment of the send, and the box shows its placeholder
  again after the flight. A reader more than a window's height from the end jumps there.

- **After Task 13, the ribbon.** It stood there finished instead of drawing itself, until the layout changed: the first
  layout comes before the window. It now counts as played only when Chris could see it to its end, and a click on the
  small S plays it.
- **After Task 13, Chris's choices.** Return's choice on a card is a pale row with a filled key badge, no longer a navy
  row. The five still threads in Activity are gone, with their way out.
- **After Task 13, full screen.** The strip above the sidebar was the system's gray, and now and then the rest of it white.
  `FullScreenTitle` hides both backgrounds, so the window's own colors show; see the notes' "Title".

## What later tasks should know

- **`scripts/check-clis.sh` runs the whole suite on this Mac**, windows and all. Ask first when Chris wants his screen.
- **Measuring.** The baseline build is in `build/perf/baseline/`, which git ignores. If it is gone, check out `9e5708e`
  elsewhere, add `Shuttle/Perf`, `scripts/perf.sh` and the changes to `Shuttle.xcconfig` and `Shuttle/ShuttleApp.swift`,
  and build it there. `build/perf/still` is `5edbd89` and `build/perf/motion` is Tasks 1 to 7, to tell where a miss
  comes from. `switch` holds the main thread 7 to 10 ms (2 to 3%) longer than the baseline since part 1; the cause
  wasn't found. Compare only within one `run baseline <name>`: the same build once took 60% more to scroll while
  the Mac was in use. Leave the Mac alone meanwhile; one full run of two builds takes about 13 minutes.
- **Moving things.** Shift what is drawn with a `GeometryEffect` and `ignoredByLayout()`, in whole pixels, and scope the
  animation with `animation(_:body:)`; `SessionLayout`'s `Lag` lets a second move add to the first. What moves as one
  piece needs `geometryGroup()`, or its loose texts are drawn again in every frame. Look for that with `sample` before
  anything else when `main_max_ms` jumps. `onChange` needs `initial: true` where a change can come before the first
  layout. See the notes' "Panel moves".
- **A scroll that moves** is `EndRide`'s, never `withAnimation` around a `ScrollPosition`. A fade inside an animated
  modifier needs `.animation(nil, value:)`, or it trails behind; see the notes' "Panel moves".
- **Pictures are too slow**, so what leaves is the view itself, kept for the move and out of reach at once: keys too.
- **Trying a move.** Screenshots right after a click land in the middle of it and show what no test does.
- **Seeing it in the VM.** No CLI runs there. A scratch copy of the repository with a scripted `PerfEngine` shows any
  state, and longer times in `Motion.swift` make a move slow enough for screenshots. Dark and Reduce Motion are set in the
  VM's System Settings; put them back, or the tests run with them.
- **Colors.** `text` and `onAccent` are set by the views themselves; the window's two columns, menus and cards set
  `text` as the default. Lines are `Hairline`, not `Divider`.
- **Trying it.** Light mode without changing the Mac's:
  `open -g "build/Shuttle Dev.app" --args -NSRequiresAquaSystemAppearance YES`. Background control can't finish a drag or
  open a context menu.
- **Not tried yet:** VoiceOver by ear, and macOS 15.

## File Structure

| File | Responsibility |
|---|---|
| **scripts and Shuttle** | |
| `scripts/perf.sh`, `Shuttle/Perf/PerfDriver.swift`, `Shuttle/Perf/PerfEngine.swift` (create), `Shuttle.xcconfig` (modify) | The measuring build, compiled only with `SHUTTLE_PERF` |
| `Shuttle/Views/MainWindow.swift` (modify) | Wiring: panel, switching, cards, new session, flight |
| `Shuttle/Assets.xcassets/AccentColor.colorset` (modify) | Color of system controls |
| **ShuttleCore** | |
| `Workspace/FolderThread.swift` (create) | The five threads and which one a new folder gets |
| `Workspace/Workspace.swift` (modify) | `Project.thread`, assigned and saved |
| **ShuttleUI/Theme** | |
| `Palette.swift`, `ShuttleTheme.swift` (modify) | Gold's colors, thread colors |
| `Shapes.swift`, `Type.swift`, `Motion.swift` (create) | Corners, text sizes, timings |
| `StillPicture.swift` (create) | A picture of a view as it stands |
| **ShuttleUI, views** | |
| `Thread/TitleFade.swift`, `Thread/WeaveView.swift`, `Thread/WorkingPill.swift`, `Thread/StepLabel.swift` (create) | Fade under the title, weaving threads, the pill and its label |
| `Thread/SendFlight.swift` (create) | What flies, from where to where |
| `Thread/StartPlacement.swift`, `Thread/RibbonView.swift` (create) | Where the message box sits, the ribbon and the small S |
| `Sidebar/ThreadMark.swift`, `Sidebar/SidebarSurface.swift` (create) | A folder's mark; the sidebar's background and selected row |
| `Thread/SessionLayout.swift`, `SessionStart.swift`, `ThreadView.swift`, `WorkSummaryView.swift`, `Composer/*`, `Approvals/*`, `Activity/*`, `Sidebar/*` (modify) | Use all of the above |

---

### Task 1: Something to measure with

Spec step 0. The app itself doesn't change.

**Files:**
- Create: `scripts/perf.sh`, `Shuttle/Perf/PerfDriver.swift`, `Shuttle/Perf/PerfEngine.swift`
- Modify: `Shuttle.xcconfig`, `Shuttle/ShuttleApp.swift` (`AppDelegate.init`, `applicationDidFinishLaunching`), `docs/notes/implementation-notes.md` (new section "Measuring")

**Interfaces:**
- Produces: `scripts/perf.sh build <name>` puts `Shuttle Perf.app` in `build/perf/<name>/`; `scripts/perf.sh run <name> [<name>…]` runs each three times, alternating, and prints the median per scene.

- [x] **Step 1: The build.** A third edition in `Shuttle.xcconfig`, beside DEV and INSTALLED: name `Shuttle Perf`, id `com.siolon.Shuttle.perf`, the Dev icon, debuggable, and `SWIFT_ACTIVE_COMPILATION_CONDITIONS = $(inherited) $(SHUTTLE_CONDITIONS_$(SHUTTLE_EDITION))` with `SHUTTLE_CONDITIONS_PERF = SHUTTLE_PERF`. `perf.sh build` calls `xcodebuild` as `scripts/install.sh` does, in Release with `SHUTTLE_EDITION=PERF` and its own `-derivedDataPath build/perf/DD`. Never pass a name or id on the command line: it would rename the packages' products too. Both files in `Shuttle/Perf` are inside `#if SHUTTLE_PERF`.
- [x] **Step 2: `PerfEngine: AgentEngine`.** History: one thread of 200 rows and one of 20, generated from a fixed seed. A sent message streams 9 KB of fixed markdown at 60 events a second; the message `wait` runs one tool for 10 s with no output. Under `SHUTTLE_PERF`, `AppDelegate.init` builds its `Workspace` from this engine and a new temporary folder.
- [x] **Step 3: `PerfDriver`.** With `-scene <name>` it opens the window at 1240 by 780, plays one scene, prints one line to standard output and quits. Scenes: `idle`, `working`, `scroll_200`, `stream_200`, `panel_200` (Activity opened and closed 10 times), `send_200` (5 sends), `switch` (10 switches), `start_send` (a new session, one send). Scrolling and Return go through the window as `NSEvent`s. Each line has `minstr`, `cpu_pct` (`proc_pid_rusage`), `ws_pct` (WindowServer, from `ps`), `main_max_ms` and `main_over16` (main run loop, from a `CFRunLoopObserver`).
- [x] **Step 4: Check it.** `scripts/perf.sh build baseline && scripts/perf.sh run baseline`. Expected: eight scenes, each with a median, and `minstr` within 5% between the three runs of every scene. If a scene varies more, lengthen it until it doesn't.
- [x] **Step 5: Check that nothing leaked.** `strings "build/Shuttle Dev.app/Contents/MacOS/Shuttle Dev" | grep -c PerfDriver` after `scripts/build.sh` prints `0`.
- [x] **Step 6:** Save the output as `docs/notes/performance-warm-look.md` under "Baseline", with the commit it was built from. Keep `build/perf/baseline/`: later runs alternate against it.

---

### Task 2: A trial of the sidebar

Spec step 1. **Chris decides here if it fails.**

**Files:**
- Create: `Packages/Sources/ShuttleUI/Sidebar/SidebarSurface.swift`
- Modify: `Sidebar/SidebarView.swift`, `Sidebar/SessionRow.swift`, `Theme/Palette.swift` (`panel`, `panelInactive`, `sidebarOpen`, `sidebarHover`)
- Test: `Packages/Tests/ShuttleUITests/SidebarSessionsTests.swift`, `SidebarSurfaceTests.swift` (create)

**Interfaces:**
- Produces: `struct SidebarSurface: View` (the opaque background, up to the window's top edge); `func plainSelection() -> some View` on the list; `struct SelectedRowFill: View` for `.listRowBackground`

- [x] **Step 1: Write the failing tests**, hosted like `SidebarSessionsTests`' keyboard test:
  - `theListDrawsNoHighlightOfItsOwn`: the `NSTableView` found in the host has `selectionHighlightStyle == .none`, also after a session is added and after the list is rebuilt by a search.
  - `theSelectedRowIsGold`: a bitmap of the selected row's middle is `#F9DFA3` in aqua and `#54461F` in dark aqua, within 2 per channel; the row above it isn't.
- [x] **Step 2: Run** `cd Packages && swift test --filter "SidebarSurfaceTests|SidebarSessionsTests"`. Expected: the new tests fail, the old ones pass.
- [x] **Step 3: Implement.** `SidebarSurface` goes behind the whole sidebar, ignoring the top safe area, and covers the system's glass. `plainSelection()` finds the enclosing `NSTableView` and turns its highlight off whenever SwiftUI has put it back. The row's fill comes from the workspace's selection, with corner 10. `SessionRow` drops its white-on-blue colors and uses `ActivityPalette.text` for a selected row, its time included.
- [x] **Step 4: Run the same filter.** Expected: PASS, with `SidebarSessionsTests` unchanged.
- [x] **Step 5: Try it in Shuttle Dev** (`scripts/build.sh`), in light and dark, and note each result: arrow keys, type-select, a click and a right-click on a row, dragging a folder, search, the inactive window, resizing and hiding the sidebar, full screen, VoiceOver reading "selected" on the right row, and Increase Contrast.
- [x] **Step 6: Decide.** All good: go on. Anything lost that can't be restored: undo Steps 3 to 5, show Chris what failed with a picture of each choice (system highlight on cream, or the system's whole sidebar with a matching right panel), and wait.

---

### Task 3: Gold's colors

Paths without a package below are under `Packages/Sources/ShuttleUI/`, tests under `Packages/Tests/ShuttleUITests/`, here and in every later task.

**Files:**
- Modify: `Theme/Palette.swift`, `Theme/ShuttleTheme.swift`, `Theme/PanelBackground.swift`, `Shuttle/Assets.xcassets/AccentColor.colorset/Contents.json`, and every use of `windowBackgroundColor`, `textBackgroundColor` and `.white` on the accent
- Test: `Packages/Tests/ShuttleUITests/PaletteTests.swift`

**Interfaces:**
- Produces, on `ActivityPalette`: `window`, `selected`, `onAccent`, `systemAccent`, and `static func thread(_ index: Int) -> Color` (0 red, 1 orange, 2 gold, 3 teal, 4 navy, or cream in dark). `card` becomes the surface of cards, menus and the message box. `accent`, `text`, `secondary`, `bubble`, `panel` keep their names and get the spec's values.

- [x] **Step 1: Change the tests first.** In `PaletteTests`, `window` is `ActivityPalette.window` and `box` is `ActivityPalette.card`. Add surfaces `selectedRow` (`selected` on `panel`) and `pickedAnswer` (`selected` on `card`). Add pairs: `text` on both, 4.5 or more; `onAccent` on `accent`, 4.5 or more, in place of "white count"; `text` on `panel`. `theAppsAccentIsThePalettes` compares the asset with `systemAccent`. No limit changes.
- [x] **Step 2: Add** `noViewUsesTheSystemsSurfaces`: reads the sources under `Sources/ShuttleUI` and expects no `windowBackgroundColor` or `textBackgroundColor` outside `Theme/`.
- [x] **Step 3: Run** `swift test --filter PaletteTests`. Expected: FAIL.
- [x] **Step 4: Put in the spec's values**, `systemAccent` as `#1B3A57` and `#44739C`. For each color the spec doesn't list, keep its lightness and give it the hue of `secondary`; then change lightness only as far as its pair needs. The task chip becomes `selected` at half strength with `text` on it. Links, code colors and the green, red and orange of a status keep their hue.
- [x] **Step 5: Replace the uses.** The Send button is `accent` with `onAccent`. The Tasks count and the Fast switch's knob use `onAccent`. Usage bars and the context ring stay on `accent`, their warning state on `warning`.
- [x] **Step 6: Run the filter, then all tests.** Expected: PASS.
- [x] **Step 7:** Rewrite the notes' "Colors" and "Right panel background". In `2026-12-19-shuttle-design.md`, add to its "Look" line that the warm look replaces it.

---

### Task 4: Corners, type, quiet finished work, and the title

**Files:**
- Create: `Theme/Shapes.swift`, `Theme/Type.swift`, `Thread/TitleFade.swift`
- Modify: every file with a `cornerRadius:` or `.system(size:)` in `ShuttleUI`; `Thread/WorkSummaryView.swift`; `Thread/ThreadView.swift`; `Shuttle/Views/MainWindow.swift`
- Test: `ThemeTests.swift` (create), `SessionLayoutTests.swift`

**Interfaces:**
- Produces: `enum Corner { static let small = 6.0, row = 10.0, block = 14.0, card = 20.0, box = 26.0; static func shape(_ radius: CGFloat) -> RoundedRectangle }`; `enum TypeSize { static let small = 11.5, detail = 12.5, body = 13.0, reading = 15.0, greeting = 28.0, code = 13.0 }`; `extension Font { static func heading(_ size: CGFloat) -> Font }` (SF Rounded, semibold); `struct TitleFade: View`

- [x] **Step 1: Write the failing tests.** `cornersComeFromTheScale` and `sizesComeFromTheScale` read the sources and list every literal radius or text size outside `Theme/`. An allowed list in the test names the exceptions, each with its reason: symbol sizes, headings in replies (21, 18, 16), and bars and marks no taller than 8 pt. `finishedWorkHasNoBox`: a hosted, finished `WorkSummaryView` is as high as its text line plus 8 pt, and a bitmap of its corner is the window's color.
- [x] **Step 2: Run** `swift test --filter ThemeTests`. Expected: FAIL, with the list of places to change.
- [x] **Step 3: Go through the list.** Nearest value on the scale; between two, the larger corner and the smaller text. `heading` goes on folder names, panel headings and card titles; names of sessions, replies and rows stay in the normal font.
- [x] **Step 4: Finished work.** A finished work row is its label in `detail` size and secondary color with a chevron after it, no fill and no border. A running one keeps its box until Task 9.
- [x] **Step 5: The title.** The toolbar's background and its line go. `TitleFade` lies over the top of the thread: the window color, solid behind the toolbar, then fading out over 24 pt. It takes no clicks, and the thread itself gets no mask, since a mask would redraw it on every scroll. On macOS 26 and later the system's own scroll edge effect is turned off there.
- [x] **Step 6: Run all tests, then look** at a long thread scrolled to its middle in Shuttle Dev, light and dark, with the panel open and closed. Expected: no text behind the title.

---

### Task 5: Folders get a thread

**Files:**
- Create: `ShuttleCore/Workspace/FolderThread.swift`, `ShuttleUI/Sidebar/ThreadMark.swift`
- Modify: `ShuttleCore/Workspace/Workspace.swift` (`Project`, `init`, `addProject`), `ShuttleUI/Sidebar/SidebarView.swift` (`SectionHeader`)
- Test: `ShuttleCoreTests/WorkspaceTests.swift`, `WorkspaceOrderTests.swift`, `ShuttleUITests/SidebarSessionsTests.swift`

**Interfaces:**
- Consumes: `ActivityPalette.thread(_:)`
- Produces: `public enum FolderThread: String, Codable, CaseIterable, Sendable { case teal, orange, gold, red, navy }` with `static func leastUsed(in: [FolderThread]) -> FolderThread` (a tie goes to the first case); `Project.thread: FolderThread?`; `struct ThreadMark: View { let thread: FolderThread }`

- [x] **Step 1: Write the failing core tests:**
  - `newFoldersTakeTheThreadUsedLeast`: five folders get teal, orange, gold, red, navy; the sixth teal. Remove the gold one, add another: gold.
  - `savedFoldersGetThreadsInTheirOrderOnce`: a `workspace.json` without threads loads with teal, orange, gold for its three folders, and a second launch after a reorder keeps each folder's own.
  - `noFolderIsNavy`: `noFolder.thread == .navy`, and it doesn't count as a use.
  - `anUnknownThreadKeepsTheFolder`: `"thread": "violet"` loads the folder and gives it a thread; titles and selection are intact.
  - `todaysShuttleReadsTheFile`: the saved JSON decodes into a copy of the old `Project` (id, folder, name).
- [x] **Step 2: Run** `swift test --filter "WorkspaceTests|WorkspaceOrderTests"`. Expected: FAIL.
- [x] **Step 3: Implement.** `Project` gets its own `init(from:)` that reads `thread` with `try?`. Missing ones are filled in when the workspace loads, and saved.
- [x] **Step 4: The heading.** The mark, a small S in the thread's color, stands in the 14 pt icon column. The chevron follows the name: always on a closed folder, on hover on an open one, with its place kept so the name doesn't move. The button's value stays "Expanded" or "Collapsed"; the mark is hidden from VoiceOver.
- [x] **Step 5: Run all tests**, then drag a folder in Shuttle Dev and quit and reopen it. Expected: each folder keeps its color.

**Stop here: Chris tries the still look** (`scripts/build.sh`).

---

### Task 6: One set of timings

**Files:**
- Create: `Theme/Motion.swift`
- Modify: every `withAnimation`, `.animation(` and `.transition(` in `ShuttleUI`; `Composer/MessageBox.swift` (`sendButton`)
- Test: `MotionTests.swift` (create), `MessageBoxSmokeTests.swift`

**Interfaces:**
- Produces: `enum Motion: Double { case quick = 0.15, swap = 0.2, move = 0.32, send = 0.42 }` with `var curve: Animation`, `func fade() -> Animation` and `func move(reduceMotion: Bool) -> Animation?` (nil when true); `CAMediaTimingFunction.shuttle`

- [x] **Step 1: Write the failing tests.** `movesStopWithReduceMotionAndFadesStay`. `timingsComeFromMotion`: no literal `duration:` in the sources outside `Theme/Motion.swift` and the looping layers; the 0.9 s light on a status row and the 0.4 s highlight in Activity are the named exceptions. `sendAndStopAreOneButton`: when a turn starts, the button keeps its identity, its label goes from "Send" to "Stop", and ⌘. works only as Stop.
- [x] **Step 2: Run** `swift test --filter "MotionTests|MessageBoxSmokeTests"`. Expected: FAIL.
- [x] **Step 3: Replace the literals.** Rows opening and closing use `move`. Hover fills use `quick`.
- [x] **Step 4: Send and Stop** become one button with both symbols on it, cross-fading with `swap`. What a click does follows `showsStop` at the time of the click.
- [x] **Step 5: Run all tests.** Expected: PASS, `ThreadFollowingTests` included.

---

### Task 7: Panels slide, sessions fade

**Files:**
- Create: `Theme/StillPicture.swift`
- Modify: `Thread/SessionLayout.swift`, `Shuttle/Views/MainWindow.swift`
- Test: `SessionLayoutTests.swift`, `StillPictureTests.swift` (create)

**Interfaces:**
- Consumes: `Motion`
- Produces: `@MainActor enum StillPicture { static func take(of view: NSView, in rect: CGRect) -> NSImage? }`; `struct PanelMove: Equatable { init(from: PanelPlacement, to: PanelPlacement, panelWidth: CGFloat); let panelOffset: CGFloat; let threadShift: CGFloat }`

- [x] **Step 1: Measure first.** Time `StillPicture.take` on the visible part of the 200-row thread and of the Activity panel, in the Task 1 build. Write the numbers in the notes. Over 16 ms, or a picture that differs from the screen: use the fallback from "Decisions" for that move and go on.
- [x] **Step 2: Write the failing tests:**
  - `aMoveStartsWhereThingsWere`: hidden to docked with a 312 panel: `panelOffset` 312, `threadShift` 156. Docked to hidden: `threadShift` -156. Anything to over the thread: `threadShift` 0. Docked to docked at another width: `panelOffset` 0.
  - `layoutIsFinalAtOnce`: 50 ms after `content` changes, the frames equal those of the existing tests, so nothing is laid out again during the slide.
  - `aCloseDuringTheSlideEndsClosed`: open, then close after 100 ms; after 600 ms there is no panel and no picture, and the thread is at its full width with no shift.
  - `aResizeMovesNothing`: a new width without new content starts no move.
- [x] **Step 3: Run** `swift test --filter "SessionLayoutTests|StillPictureTests"`. Expected: FAIL.
- [x] **Step 4: Implement the panel.** The layout takes its final widths in one pass. The panel and the thread column get an `offset` from `PanelMove` that goes to 0 with `move`. On closing, a picture of the panel slides out in its place. Going between Activity and a detail is a `swap` fade. A toggle during a move starts from the offset on screen.
- [x] **Step 5: Implement switching** in `MainWindow`. When `shown` changes to another session, a picture of the old thread lies over the new one and fades out with `swap`, taking no clicks. After a slow load (`isSwitchSlow`) and at launch there is none. Title, sidebar row and message box change at once.
- [x] **Step 6: Run all tests**, then `scripts/perf.sh build motion && scripts/perf.sh run baseline motion`. Expected, against the baseline: `scroll_200`, `stream_200` and `idle` at most 5% more `minstr`; `main_max_ms` of `panel_200` and `switch` no higher. Add the numbers to `performance-warm-look.md`. A miss is fixed or simplified before Task 8.
- [x] **Step 7:** Update the notes' "Main window" and "Switching sessions".

**Stop here: Chris tries the panels and switching.**

---

### Task 8: The weaving threads

**Files:**
- Create: `Thread/WeaveView.swift`
- Modify: `Sidebar/StatusLook.swift` (`StatusIcon`), `Activity/TaskSections.swift` (nothing running), `Activity/ActivitySpinner.swift` (colors)
- Test: `LoopingLayersTests.swift`, `StatusAreaTests.swift`

**Interfaces:**
- Consumes: `LoopingLayerView`, `ActivityPalette.thread(_:)`
- Produces: `struct WeaveView: View { enum Size { case pill, icon }; init(size: Size, isResting: Bool = false) }`; `final class WeaveLayerView: LoopingLayerView` with `var isResting: Bool`

- [x] **Step 1: Write the failing tests:** `fiveThreadsWeaveInThePillAndTwoInTheSidebar` (that many layers with a loop, neighbors moving opposite ways); `restingThreadsLieFlat` (no loops, every path flat, five different heights); `reduceMotionShowsThemWovenButStill` (no loops, paths not flat); `loopsStartAgainInAWindow`, as the pulse's test does.
- [x] **Step 2: Run** `swift test --filter LoopingLayersTests`. Expected: FAIL.
- [x] **Step 3: Implement.** Each thread is a sine line drawn one period longer than the view and moved by exactly one period (`transform.translation.x`), so the loop has no seam. Pill: 38 by 18 pt, period 24, 2.6 s and 3.2 s in turn, line 1.9. Icon: 14 by 14, orange and teal, line 2.2. 15 frames a second. The pill's ends fade out through a gradient mask on the view's own layer. Going to rest is one 0.5 s move of the paths.
- [x] **Step 4: Use it.** `StatusIcon` shows the icon size for a working session. With no tasks, Activity shows five resting threads across the panel, and `TaskSections.emptyMessage` says "Nothing running right now." in place of "No background tasks" (an agent that doesn't report tasks keeps today's sentence).
- [x] **Step 5: Run all tests.** Expected: PASS.

---

### Task 9: The working pill

**Files:**
- Create: `Thread/StepLabel.swift`, `Thread/WorkingPill.swift`
- Modify: `Thread/WorkSummaryView.swift`, `Thread/ThreadView.swift` (`rowView`, `ThreadRowView`, `footer`)
- Delete: `Thread/PulseRingView.swift`; its test in `LoopingLayersTests` moves to `WeaveView`
- Test: `WorkSummaryTests.swift`, `ThreadViewSmokeTests.swift`, `StepLabelTests.swift` (create)

**Interfaces:**
- Consumes: `WeaveView`, `Motion`, `Corner.card`
- Produces: `struct StepLabel: Equatable { static let hold = 0.6; mutating func offer(_ text: String, at now: Date) -> Date?; private(set) var shown: String }` (the returned date is when to look again); `struct WorkingPill: View { let label: String; let isWaiting: Bool; let startedAt: Date?; var steps: Steps? }`

- [x] **Step 1: Write the failing tests:**
  - `aStepStaysLongEnoughToRead`: "A" at 0 shows; "B" at 0.2 returns 0.6 and "A" still shows; "C" at 0.4; at 0.6 "C" shows and "B" never did.
  - `waitingShowsAtOnce`: "Waiting for you" doesn't wait for the hold.
  - `aRunningRowLearnsThatItWaits`: a hosted `ThreadView` with a running tool; an approval request arrives and the row's text becomes "Waiting for you"; answered, it names the tool again.
  - `thePillEndsAsQuietText`: after the turn, the same row reads its summary, opened if it was open.
  - `otherDensitiesHaveOnePill`: in Full and Answers only, only the line at the end is a pill, and it isn't a button.
- [x] **Step 2: Run** `swift test --filter "StepLabelTests|WorkSummaryTests|ThreadViewSmokeTests"`. Expected: FAIL.
- [x] **Step 3: Implement.** `ThreadRowView` gets `isWaiting`, part of its `==`, true only for running rows while `model.pendingApprovals` isn't empty. Words of a new step fade and rise in one after another, 55 ms apart; with Reduce Motion they fade together. The pill's width goes to the new label's with `move`: the row is laid out at the final width, and only the drawn shape grows. The time stays outside the pill, in an overlay as in the footer today.
- [x] **Step 4: Opening it** shows the steps above the label, inside the same shape, through the row's `rowToggleRelay` call as now.
- [x] **Step 5: Run all tests**, `ThreadFollowingTests` included, then the perf run as `weave` against `baseline`. Expected: `working` under 1% `cpu_pct` with `ws_pct` no higher than the baseline's; `stream_200` within 5%. Record it.
- [x] **Step 6:** Rewrite the notes' "Animations that run while an agent works".

**Stop here: Chris watches an agent work, with Claude and with Codex.**

---

### Task 10: Cards

**Files:**
- Modify: `Approvals/ApprovalView.swift` (`ApprovalLook`, `ApprovalCardChrome`, `ApprovalChoiceRow`), `PermissionCard.swift`, `QuestionCard.swift`, `PlanCard.swift`, `Shuttle/Views/MainWindow.swift` (`ApprovalSlot`), `Thread/ThreadView.swift` (`scrollToBottomSoon`)
- Test: `ApprovalViewSmokeTests.swift`, `ApprovalCardWindowTests.swift`, `ThreadFollowingTests.swift`

**Interfaces:**
- Consumes: `StillPicture`, `Motion`, `Corner`, `ActivityPalette.selected`
- Produces: `struct CardHeader: View { let symbol: String; let thread: Int; let title: String; var place: String? }`; `func scrollToBottomSoon(_ motion: Motion? = nil)`

- [x] **Step 1: Write the failing tests:** `aCardTakesClicksAtOnce` (a click on its first choice 20 ms after it appears is answered); `theNextCardDoesNotFallFirst` (with two requests waiting, answering the first never leaves the slot empty); `twoQuestionsSayWhichOne` ("1 of 2", then "2 of 2", nothing for a single question); `aPlanStartsOpenAndFolds` (its text shows, folding leaves the title and every choice); `aRisingCardKeepsTheEndInView` and `aRisingCardLeavesAReaderAlone`, for a reader at the end and one who scrolled up.
- [x] **Step 2: Run** `swift test --filter "Approval|ThreadFollowingTests"`. Expected: the new tests fail; every existing one passes, `ApprovalKeyRouter`'s 300 ms included.
- [x] **Step 3: The look.** Corner 20, padding 16, blocks inside at 14. `CardHeader` shows `terminal` in orange for a tool, `questionmark.circle` in teal for a question and `list.bullet.rectangle` in red for a plan, with the title in `heading(15)`. Return's choice is a filled row, `accent` with `onAccent`; a picked option is `selected`. Key badges, tabs, "Other", notes, Decline and their order don't change.
- [x] **Step 4: The plan** keeps `ApprovalLook.plan`'s height limit and gets a button in its header that folds the text.
- [x] **Step 5: The entrance.** The card is laid out at its full height at once. Its drawing starts 26 pt lower and clear, and rises with `move`, clipped at the message box. A reader at the end follows by an animated scroll with the same motion. Answered with nothing else waiting, its picture sinks back; a next card cross-fades with `swap`, and between questions the content moves 26 pt sideways.
- [ ] **Step 6: Run all tests** and the perf run as `cards`. Expected: PASS and within the limits. Then answer one real approval, one two-part question and one plan in Shuttle Dev, with each agent where it has them, by mouse and by keys.

**Stop here: Chris tries the cards.**

---

### Task 11: A new session

**Files:**
- Create: `Thread/StartPlacement.swift`, `Thread/RibbonView.swift`
- Modify: `Thread/SessionStart.swift`, `Thread/SessionLayout.swift`, `Composer/ComposerBar.swift` (`boxShape`), `Shuttle/Views/MainWindow.swift` (`StartSlot`, `SessionDetail`)
- Test: `StartPlacementTests.swift` (create), `SessionStartTests.swift`, `SessionLayoutTests.swift`

**Interfaces:**
- Consumes: `PanelPlacement`, `Motion`, `ActivityPalette.thread(_:)`
- Produces: `struct StartPlacement: Equatable { enum Art { case none, mark, ribbon }; init(size: CGSize, composerHeight: CGFloat, panel: PanelPlacement, isStart: Bool); let composerLift: CGFloat; let art: Art }`; `@MainActor @Observable final class RibbonOnce { func art(for: StartPlacement.Art) -> StartPlacement.Art; func shown() }`; `struct RibbonView: View { let isLeaving: Bool }`; on `SessionLayout`, `isStart: Bool = false`

- [x] **Step 1: Write the failing tests:**
  - `theBoxSitsInTheMiddle`: 980 by 728 with a 130 pt composer and no panel: the box's middle is within 40 pt of the window's middle, and `art == .ribbon`.
  - `aPanelOverTheThreadSendsTheBoxDown`: 644 by 468 with `.overThread`: `composerLift == 0`, `art == .none`. With `.docked` at 980 wide it stays lifted.
  - `artGivesWayBeforeTheGreeting`: at 639 by 560 the S, at 359 wide nothing; at 440 high the greeting and the box still don't touch.
  - `aSessionWithMessagesHasNoLift`.
  - `theRibbonComesOncePerLaunch`: ribbon, and after `shown()` the mark. A start too small for the ribbon doesn't use it up.
  - `aNarrowPanelCoversTheThreadOnly` holds with `isStart: true`.
- [x] **Step 2: Run** `swift test --filter "StartPlacementTests|SessionStartTests|SessionLayoutTests"`. Expected: FAIL.
- [x] **Step 3: The placement.** The composer stays where it is in the layout and is lifted by an `offset`; going up or down uses `send`. A taller draft grows upward from the same bottom edge until it would touch the greeting, then the lift gives way. The slash list, the menus and the space they measure (`ComposerLook.sessionSpace`) follow the lifted place.
- [x] **Step 4: The greeting.** `heading(28)`, one or two lines, then the folder's path and "Change folder" as now, centered above the box. The copy in `SessionStart.title` and `detail` doesn't change. `RibbonOnce` lives in `MainWindow`.
- [x] **Step 5: The ribbon.** Five `CAShapeLayer`s with the S from `sPath` in `scripts/make-icon.swift`, its two ends reaching the window's edges, 216 pt high. It draws in with `strokeEnd` over 1.15 s, 45 ms apart, and leaves with `strokeStart` over 0.55 s. With Reduce Motion it fades. The small S is the same shape, 44 pt high, still. Neither takes clicks, and VoiceOver skips both.
- [x] **Step 6: The box** has corner 26 at any height.
- [x] **Step 7: Run all tests**, then look at 900 by 520 and full screen, with the panel toggled, with a ten-line draft, with an attachment, and with `/` typed.

---

### Task 12: The message flies

**Files:**
- Create: `Thread/SendFlight.swift`
- Modify: `Composer/MessageBox.swift` (`submit`), `Thread/ThreadView.swift`, `Thread/UserMessageView.swift`, `Shuttle/Views/MainWindow.swift` (`SessionDetail`)
- Test: `SendFlightTests.swift` (create), `MessageBoxSmokeTests.swift`

**Interfaces:**
- Consumes: `Motion.send`, `ComposerLook.sessionSpace`, `ThreadView.lastSentMessageID`
- Produces: `@MainActor @Observable final class SendFlight { static let patience: Duration = .milliseconds(150); static func flies(text: String, attachments: Int, height: CGFloat, reduceMotion: Bool) -> Bool; func leave(_ text: String, from: CGRect); func arrive(_ id: UUID); func land(at: CGRect); private(set) var hidden: UUID? }`

- [x] **Step 1: Write the failing tests:**
  - `shortTextFlies`: true for one line; false with an attachment, with a height over 140 pt (about six lines), with empty text, or with Reduce Motion.
  - `aFlightWithoutATargetGivesUp`: `leave`, `arrive(id)`, no `land`: `hidden == id`, and `nil` 150 ms later.
  - `aSecondSendEndsTheFirst`: two sends 100 ms apart: only the newer message may be hidden.
  - `anotherSessionEndsTheFlight`.
  - `aCommandDoesNotFly`: `/model` opens the picker and starts no flight.
  - `theBoxIsEmptyAtOnce`: right after `submit` the draft is empty and takes typing.
- [x] **Step 2: Run** `swift test --filter "SendFlightTests|MessageBoxSmokeTests"`. Expected: FAIL.
- [x] **Step 3: Implement.** `submit` calls `leave` with the text view's frame before it empties the draft, only when `CommandRouting` says `.send`. The new row hides its bubble while `hidden` is its id and reports the bubble's frame; only the bubble reads that, so no other row redraws. A copy of the bubble over the session goes from the box to the row: position, width and fill over `send`, the fill within its first third. The thread's scroll to the end uses the same motion, and the flight aims at where the bubble ends up.
- [x] **Step 4: Everything that doesn't fly** fades and rises 7 pt in place. A message sent while the agent works flies too and lands with its "Queued" line.
- [x] **Step 5: Run all tests.** Expected: PASS, `ThreadFollowingTests` unchanged.
- [ ] **Step 6: The perf run** as `final` against `baseline`: all of the spec's limits, with `send_200` and `start_send` no higher in `main_max_ms`. Record it.

---

### Task 13: All of it together

- [x] **Step 1:** `cd Packages && swift test`, then `scripts/check-clis.sh`. Expected: PASS, no new check needed.
- [ ] **Step 2: In Shuttle Dev**, once with Claude and once with Codex, in light, dark, and with Reduce Motion: a new session, a send, a send while the agent works, an approval, a question with two parts, a plan, a switch during a reply, and the panel at 1240 and at 900 wide. Where an agent has no such card, say so instead of ticking it. Fix what differs from the spec.
- [ ] **Step 3: With VoiceOver**, go through a new session, a working pill and a card. Expected: nothing decorative is read, and "Waiting for you" is.
- [x] **Step 4:** Read the notes' changed sections against the code. Finish `performance-warm-look.md` with one table, baseline against final.
- [x] **Step 5:** Tell Chris what was tried, what the numbers say and what was left out. Installing Shuttle and committing wait for him.
