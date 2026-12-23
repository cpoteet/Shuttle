# Shuttle Plan 10: Status Area Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The sidebar says at a glance which sessions need Chris, which are working and which finished unseen, with notices light enough to ignore.

**Architecture:** Waiting and working are read live from each hosted `SessionModel`; only "finished unseen" and "stopped with an error" are saved, as one mark per session in `workspace.json`. `Workspace` combines both into a status per session and three groups. The views draw those, and a small `InAppNotices` object holds what is lit and which pill shows.

**Tech Stack:** Swift 6, SwiftUI and AppKit, Swift Testing.

**Spec:** `docs/superpowers/specs/2026-12-23-status-area-design.md`, approved by Chris on 2026-12-23. Read all of it first: this plan says where and how, the spec says what and why.

## Global Constraints

- No third-party dependencies. Swift 6, macOS 15+, App Sandbox off, Hardened Runtime on. Newer system features stay behind `#available`.
- Layer rule: `ShuttleCore` and `ShuttleUI` never mention a specific CLI.
- Comments: none by default, one line at most. Longer reasoning goes in `docs/notes/implementation-notes.md`. Never narrate the change. Clarc license headers stay.
- All committed text in English.
- **Never commit unless Chris asks.** No step below commits. Work on `main`.
- Saved state from today's app must load: the new key in `WorkspaceState` decodes with `try?` and a default.
- Tests never write under `~/.claude`, `~/.codex` or `~/Library/Application Support/Shuttle`.
- Each task leaves `cd Packages && swift test` passing and updates the note sections it makes untrue.
- Exact copy: groups "Needs you", "Working", "Finished"; reasons "Needs approval", "Has a question", "Stopped with an error", "Finished"; folder words "Approve", "Question", "Error", "Working", "Finished"; closed folder "1 needs you" / "2 need you"; menu "Mark as Read", "Mark as Unread"; button "Clear".
- A row stays lit, and a pill stays up, for 5 seconds.

## Review Focus

1. **Quitting with work running.** Shuttle stops the agents itself, so the next launch must not list them as errors. Test: Task 2 `quittingLeavesNoErrorMarks`.
2. **"Mark as Unread" on the open session, then switching to another app and back.** The mark must survive that. Test: Task 2 `markedUnreadSurvivesComingBack`.
3. **"Clear" while a session with a finished reply still runs a background task.** It isn't in Finished yet, so it must still arrive there. Test: Task 2 `clearLeavesASessionThatStillWorks`.
4. **The approval is answered or withdrawn while its pill shows.** The pill goes at once instead of pointing at nothing. Test: Task 3 `aPillGoesWhenNothingIsAskedAnyMore`.
5. **One history listed under two projects.** The session counts once in the status area and on the Dock. Test: Task 2 `aSessionInTwoProjectsCountsOnce`.

## Decisions this plan makes

The spec left these open. Say so if one is wrong.

- **Status rows are buttons, not list selections.** Arrow keys then move through folder rows only, as today. The open session is highlighted in both places.
- **The status area scrolls with the folders**, so a long one never squeezes them out.
- **Every session row in a folder reserves room for the icon**, so titles line up whether or not a session has a status.
- **"What it is doing" is the current step's own summary**, else the running background task's name, else "Working".
- **With Shuttle in front but its window closed or minimized,** nothing pops up, as today. The Dock number shows it, and the session still counts as unseen.
- **The "rays" symbol for Working stands still.** The app's notes already record what looping animations cost.

## File Structure

| File | Responsibility |
|---|---|
| **ShuttleCore** | |
| `Session/SessionModel.swift` (modify) | When waiting and working began, and the current step |
| `Session/SessionController.swift` (modify) | A notice for an agent that dies mid-reply; `onTurnStarted` |
| `Workspace/SessionStatus.swift` (create) | `SessionStatus`, `SessionMark`, `StatusRow`, `StatusGroups` |
| `Workspace/WorkspaceStatus.swift` (create) | Status of a session, the groups, marking read and unread |
| `Workspace/Workspace.swift`, `WorkspaceStore.swift` (modify) | Storing marks, `isInFront`, dropping marks with their session |
| **ShuttleUI** | |
| `Sidebar/InAppNotices.swift` (create) | What is lit and which pill shows, for 5 s |
| `Sidebar/StatusLook.swift` (create) | Icon, color and words per status |
| `Sidebar/StatusArea.swift` (create) | The three groups |
| `Thread/NoticePill.swift` (create) | The one-line pill |
| `Sidebar/SessionRow.swift`, `SidebarView.swift` (modify) | Icons and words in folders, closed-folder count, menus |
| **Shuttle** | |
| `Services/DockBadge.swift` (create) | Keeps the Dock number current, window open or not |
| `ShuttleApp.swift`, `Views/MainWindow.swift` (modify) | Wiring |

---

### Task 1: What a session model and controller must report

**Files:**
- Modify: `Packages/Sources/ShuttleCore/Session/SessionModel.swift`, `Session/SessionController.swift`
- Test: `Packages/Tests/ShuttleCoreTests/SessionModelTests.swift`, `SessionNoticeTests.swift`

**Interfaces:**
- Produces, on `SessionModel`: `public private(set) var waitingSince: Date?`, `public var workingSince: Date?`, `public private(set) var currentStep: String?`
- Produces, on `SessionController`: `var onTurnStarted: (() -> Void)?`

- [ ] **Step 1: Write the failing model tests**, with a clock that the test moves:
  - `waitingSinceIsTheFirstOpenRequest`: request `a1` at 100, `a2` at 200: `waitingSince` is 100. Withdraw `a1`: still 100. Withdraw `a2`: `nil`.
  - `workingSinceIsTheEarliestRunningThing`: turn starts at 100, background task at 150, turn finishes: `workingSince` is 150. Task finishes: `nil`.
  - `currentStepFollowsTheTurn`: `nil` after `.turnStarted`; a tool call with summary `"swift test"` gives `"swift test"`; one with an empty summary gives its `name`; `nil` after `.turnFinished` and after `.ended`.
- [ ] **Step 2: Write the failing controller tests** in `SessionNoticeTests`:
  - `anAgentThatDiesMidReplyGivesAnErrorNotice(ending:)`, once with `.ended(exitCode: 1)` and once with the event stream finishing without `.ended`: after `.turnStarted(.user)`, `log.notices == [.replyFinished(failed: true, followsTask: false)]`.
  - `aCloseMidReplyGivesNoNotice`: `.turnStarted(.user)`, then `controller.close()`: no notices.
  - `aReportedFailureThenAnExitNotifiesOnce`: `.turnStarted(.user)`, `finished(.failed(message: "Overloaded"))`, `.ended(exitCode: 1)`: one notice.
  - `turnStartedIsReportedOncePerTurn`: two turns, `onTurnStarted` called twice.
- [ ] **Step 3: Run** `cd Packages && swift test --filter "SessionModelTests|SessionNoticeTests"`. Expected: the new tests fail to compile.
- [ ] **Step 4: Implement the model.** `waitingSince` is set where `pendingApprovals` goes from empty to not empty and cleared where it empties, whichever path did it. `workingSince` is computed from the open turn's `startedAt` and the running tasks' `startedAt`; a running task without a start time counts from when its row was made, so record `now()` for it. Assign `currentStep` only when it changes: rows read it, and streamed text must not redraw them.
- [ ] **Step 5: Implement the controller.** Both endings (`.ended` in `notices(after:wasRunning:watched:)`, and the stream closing without it) give `.replyFinished(failed: true, followsTask:)` only when `wasRunning`, `model.lastError != nil`, `!model.isUserCloseRequested` and not suspending. `onTurnStarted` fires where `model.isTurnRunning` goes from false to true.
- [ ] **Step 6: Run the same filter, then all of `swift test`.** Expected: PASS, including `noNoticeForInterruptStopOrSuspend`.
- [ ] **Step 7:** Add the two endings to the notes' "Session notices".

### Task 2: Status, marks and groups in the workspace

**Files:**
- Create: `Packages/Sources/ShuttleCore/Workspace/SessionStatus.swift`, `Workspace/WorkspaceStatus.swift`
- Modify: `Workspace/Workspace.swift`, `Workspace/WorkspaceStore.swift`
- Test: create `Packages/Tests/ShuttleCoreTests/WorkspaceStatusTests.swift`

**Interfaces:**
- Consumes: Task 1.
- Produces:

```swift
public enum SessionStatus: Sendable, Equatable {
    case approval, question, failed, working, finished, idle
    public var needsYou: Bool      // approval, question, failed
}
struct SessionMark: Codable, Equatable {
    enum Kind: String, Codable { case finished, failed }
    var kind: Kind
    var since: Date
    var isManual = false           // from "Mark as Unread"
}
public struct StatusRow: Identifiable, Equatable, Sendable {
    public var id: SessionRef { session.ref }
    public let session: SidebarSession
    public let folderName: String
    public let status: SessionStatus
    public let since: Date
}
public struct StatusGroups: Equatable, Sendable {
    public var needsYou: [StatusRow], working: [StatusRow], finished: [StatusRow]
    public var isEmpty: Bool
}
extension Workspace {
    public func status(of ref: SessionRef) -> SessionStatus
    public var statusGroups: StatusGroups
    public func currentStep(of ref: SessionRef) -> String?
    public var viewed: SessionRef?                       // selection while isInFront
    public func open(_ ref: SessionRef)                  // selects and clears its mark, also when already selected
    public func markRead(_ ref: SessionRef)
    public func markUnread(_ ref: SessionRef)            // only for an idle session
    public func clearFinished()
}
// On Workspace itself:
public var isInFront = false
// On WorkspaceState, by Shuttle's session id:
var marks: [String: SessionMark] = [:]
```

- [ ] **Step 1: Write the failing status tests** (`SuspendFakeEngine`, temp storage, movable clock):
  - `statusPrecedence`, one row per combination: approval + question pending → `.approval`; question → `.question`; approval + failed mark → `.approval`; failed mark + running task → `.failed`; finished mark + running task → `.working`; finished mark alone → `.finished`; nothing → `.idle`.
  - `groupsAreOrdered`: Needs you is approvals, questions, errors, each oldest `since` first; Working oldest first; Finished newest first.
  - `aSessionInTwoProjectsCountsOnce`: one listed id in two projects, finished: `finished.count == 1`, and its ref is the hosted controller's.
- [ ] **Step 2: Write the failing tests for entering and leaving:**
  - `aReplyFinishedElsewhereIsMarked` and `aReplyInViewIsNot` (selected, `isInFront = true`).
  - `finishedBehindAnotherAppStaysUntilShuttleIsBack`: selected, `isInFront = false`, finishes → `.finished`; `isInFront = true` → `.idle`.
  - `openingClearsFinishedAndError`; `openingLeavesAnApproval`.
  - `aNewTurnClearsTheMark`, for both kinds; `anInterruptedReplyIsNotMarked`.
  - `aReplyThenItsTask`: reply ends while a task runs → `.working`; task ends → `.finished`.
  - `markedUnreadSurvivesComingBack`: selected and in front, `markUnread` → `.finished`; `isInFront` false then true → still `.finished`; `open(ref)` → `.idle`.
  - `markUnreadIgnoresASessionThatIsBusy`.
  - `clearLeavesASessionThatStillWorks`: `clearFinished()` empties the group; the working session with a finished mark becomes `.finished` when its task ends.
- [ ] **Step 3: Write the failing tests for saving:**
  - `marksSurviveARelaunch`: a finished and a failed session, a second `Workspace` on the same storage: same kinds and `since`, once the engine has listed them.
  - `olderAndOddFilesLoad`: a `workspace.json` without `marks`, and one with `"marks": 3`, load their projects with no marks.
  - `deletingOrRemovingDropsMarks`: after `delete`, and after `removeProject`, the saved `marks` lack those ids. A session still listed under another project keeps its mark.
  - `quittingLeavesNoErrorMarks`: turn running, `terminateAllNow()`, then the fake emits `.ended(exitCode: 15)`: saved `marks` is empty.
- [ ] **Step 4: Run** `swift test --filter WorkspaceStatusTests`. Expected: fails to compile.
- [ ] **Step 5: Implement.** In `observe`, `onTurnStarted` drops the mark, and `onNotice` sets one for `.replyFinished` before passing the event on, unless the session is the `viewed` one or `terminateAllNow()` has run. Setting `selection`, or `isInFront` to true, clears the viewed session's mark; the second leaves a manual one. `statusGroups` starts from the hosted controllers and the marks, not from every listed session, and skips a mark whose session isn't listed yet. `forgetUnsaved` drops marks too. `clearFinished()` removes the marks of the rows in `statusGroups.finished`, hidden ones included.
- [ ] **Step 6: Run the filter, then all of `swift test`.** Expected: PASS.
- [ ] **Step 7:** Add a "Session status" section to the notes (precedence, what is saved and why, manual marks, one row per session), and `marks` to "Workspace".

### Task 3: What lights up and which pill shows

**Files:**
- Create: `Packages/Sources/ShuttleUI/Sidebar/InAppNotices.swift`
- Test: create `Packages/Tests/ShuttleUITests/InAppNoticesTests.swift`

**Interfaces:**
- Consumes: `SessionNoticeEvent`, `NoticeChoices.wants(_:)`, `SessionStatus.needsYou`.
- Produces:

```swift
@MainActor @Observable public final class InAppNotices {
    public private(set) var lit: Set<SessionRef>
    public private(set) var pill: SessionNoticeEvent?
    public init(sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) })
    public func show(_ event: SessionNoticeEvent, viewed: SessionRef?, isInFront: Bool, choices: NoticeChoices)
    public func dismiss(_ ref: SessionRef)
    public func visiblePill(status: (SessionRef) -> SessionStatus) -> SessionNoticeEvent?
}
```

- [ ] **Step 1: Write the failing tests:**
  - `whatEachNoticeShows`: completed reply → lit, no pill; failed reply, approval, question → lit and pill; finished task → neither.
  - `nothingForTheOpenSessionOrBehindAnotherApp`: `viewed == event.ref`, and `isInFront == false` → neither.
  - `theSwitchesSilenceOnlyThePill`: `tasks: false` with an approval, `replies: false` with a failed reply → lit, no pill.
  - `aNewerPillReplacesTheOlder`: A then B: pill is B; when A's 5 s end, B stays. Both durations asked for are `.seconds(5)`.
  - `lightAndPillEndAfterFiveSeconds`; `dismissEndsBothAtOnce`.
  - `aPillGoesWhenNothingIsAskedAnyMore`: `visiblePill` is `nil` once `status` returns `.working`, `.finished` or `.idle`.
- [ ] **Step 2: Run** `swift test --filter InAppNoticesTests`. Expected: fails to compile.
- [ ] **Step 3: Implement**, then run the filter again. Expected: PASS.

### Task 4: The sidebar

**Files:**
- Create: `Packages/Sources/ShuttleUI/Sidebar/StatusLook.swift`, `Sidebar/StatusArea.swift`
- Modify: `Sidebar/SessionRow.swift`, `Sidebar/SidebarView.swift`, `Shuttle/Views/MainWindow.swift` (the new argument)
- Test: create `Packages/Tests/ShuttleUITests/StatusAreaTests.swift`; keep `SidebarSessionsTests` passing

**Interfaces:**
- Consumes: Tasks 2 and 3; `SidebarSessions` for Finished's 3 and 5; `RelativeTime`.
- Produces: `SidebarView(workspace:notices:advisories:onDeleteFinished:onSettings:)`, `notices` defaulting to a new `InAppNotices()`; `StatusLook.folderCount(_ count: Int) -> String?`

| Status | SF Symbol | Color (`ActivityPalette`) |
|---|---|---|
| approval | `shield` | `warning` |
| question | `questionmark.circle` | `warning` |
| failed | `exclamationmark.circle` | `failed` |
| working | `rays` | `link` |
| finished | `checkmark.circle` | `completed` |

- [ ] **Step 1: Write the failing look tests:** `everyStatusHasItsWords` (the exact copy above, reason and folder word), `folderCount`: 0 → `nil`, 1 → `"1 needs you"`, 2 → `"2 need you"`.
- [ ] **Step 2: Write the failing window tests**, built like `SidebarListTests`:
  - `theAreaIsGoneWhenNothingIsHappening`: the row count equals today's.
  - `aWaitingSessionShowsInBothPlaces`: with one approval, the table gains the "Needs you" heading, one row and the divider.
  - `arrowKeysPassOverTheStatusArea`: from the first folder session, up arrow leaves the selection as it is.
  - `clickingAStatusRowOpensIt`: the selection becomes that session, and a finished one leaves the area.
  - `searchingHidesTheArea`.
  - `finishedShowsThreeThenMore`: five finished: three rows and "Show more"; after clicking it, five.
- [ ] **Step 3: Run** `swift test --filter "StatusAreaTests|SidebarListTests"`. Expected: the new tests fail.
- [ ] **Step 4: Implement `StatusArea`** as the first content of the sidebar's `List`, not selectable. Row: 14 pt icon, title (13 pt, one line), time since at the trailing edge, then 11.5 pt secondary text "reason · folder", or "current step · folder" for Working. A click calls `workspace.open(ref)` and `notices.dismiss(ref)`. Lit rows have the accent at 20% behind them, fading over 0.9 s, or without animation under Reduce Motion. The Finished heading has "Clear". The groups, and each row's step, are their own views, so a step change redraws one row. VoiceOver reads a row as one element: title, reason, folder, time.
- [ ] **Step 5: Implement the folder side.** `SessionRow` gets the leading icon slot and the word in place of the time ("Deleting…" still wins). `SectionHeader` shows `folderCount` in the warning color while closed. The session menu, in both places, gets "Mark as Read" for finished and failed, and "Mark as Unread" for idle.
- [ ] **Step 6: Run the filter, then all of `swift test`.** Expected: PASS.
- [ ] **Step 7:** Update "Session lists" in the notes.

### Task 5: Pill, Dock number and wiring

**Files:**
- Create: `Packages/Sources/ShuttleUI/Thread/NoticePill.swift`, `Shuttle/Services/DockBadge.swift`
- Modify: `Shuttle/ShuttleApp.swift`, `Shuttle/Views/MainWindow.swift` (the Xcode project picks up new files by itself)
- Test: `Packages/Tests/ShuttleUITests/InAppNoticesTests.swift`

**Interfaces:**
- Consumes: everything above.
- Produces: `NoticePill(notices:workspace:)`, `NoticePill.text(for: SessionNotice) -> String`

- [ ] **Step 1: Write the failing test** `pillText`: "needs approval", "has a question", "stopped with an error". Run it, implement, run again.
- [ ] **Step 2: Implement `NoticePill`** from the mockup: one line, at least 36 pt high, icon, title, then the text in secondary color. It is laid over the top of the thread, centered, 12 pt down, and over "Choose a session or press ⌘N." when nothing is open. It never takes focus or Escape. A click opens the session and dismisses. When it appears, VoiceOver announces "<title> <text>".
- [ ] **Step 3: Wire the app delegate.** It owns the `InAppNotices`. `workspace.onNotice` posts through `NotificationService` as today and calls `notices.show` with `NoticeStorage.choices(in: .standard)`. `workspace.isInFront` is true while the app is active and the main window is visible and not minimized; recompute it when the app activates or resigns and when that window becomes key, closes, minimizes or returns.
- [ ] **Step 4: Implement `DockBadge`** with `withObservationTracking` on `workspace.statusGroups.needsYou.count`, armed again after each change, setting `NSApp.dockTile.badgeLabel` to the number, or `nil` at zero. It must work with the window closed, so it isn't a view.
- [ ] **Step 5: Run** `cd Packages && swift test`, then `scripts/build.sh --debug`. Expected: all pass, and `build/Shuttle.app` is built.
- [ ] **Step 6: Check the built app**, in light and dark, with real sessions in a scratch folder. Ask Chris first whether to use his screen or the VM (`scripts/vm-test.sh --app`). For each, compare with the spec's tables:
  - A session asks for approval while another is open: row lit, pill, Dock number; answering clears all three.
  - A session finishes while another is open: row lit, no pill; opening it clears Finished.
  - An agent process killed mid-reply: Needs you, "Stopped with an error". Kill only a process this check started.
  - The same three with another app in front: Mac notifications as before.
  - Hidden sidebar: the pill still shows. Quit and reopen: Finished is still listed.
- [ ] **Step 7:** Update "Notifications" and "Main window" in the notes. Finish with the "What changed" list and what the check couldn't cover.
