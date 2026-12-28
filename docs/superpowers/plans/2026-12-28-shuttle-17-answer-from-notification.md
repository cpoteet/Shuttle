# Shuttle Plan 17: allow or deny from a notification

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans
> to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A short command can be allowed or denied from its notification, and the website's afternoon section shows it.

**Architecture:** The notice of a wait carries its whole request. `NoticeAnswers` (core) remembers which request each
notification was posted for, watches the session through observation, and passes an answer on only while that request is
still pending. `ApprovalNotice` (interface) decides whether a request fits and writes its text. `NotificationService`
(app) only talks to macOS.

**Tech Stack:** Swift 6, UserNotifications, Observation, CoreText, Swift Testing. The website: plain HTML, CSS, JS.

**Spec:** `docs/superpowers/specs/2026-12-28-answer-from-notification-design.md`

**Execution:** native, in the session that wrote it. Chris approved the start on 2026-12-28.

## Global Constraints

- No commit until Chris asks. Shuttle Dev only; never open or change Shuttle or its data.
- No third-party dependencies. macOS 15+, Swift 6. Core and interface name no CLI.
- Comments: none by default, one line at most; longer notes in `docs/notes/implementation-notes.md`.
- Exact words: subtitle `<agent> needs your approval` (no period), actions `Allow` and `Deny`, `Asked by <name>`.
- Fit: system font 13 pt, 270 pt wide, three lines. Empty lines keep the command, where it is over 175 pt, out of the
  last two.
- Nothing polls.

## Seen on macOS 27.3, 2026-12-28

- Text widths measured with `NSFont.systemFont(ofSize: 13)` match the real notification within 1.3 pt.
- `%`, `%%`, `\n` and runs of spaces in a body show as sent, though Apple's documentation says `%` must be doubled.
- An action's response arrives without the app coming forward, and macOS removes the notification.

## Review Focus

- The same command asked again after a restart, with Codex's id 0 again: the old notification must not answer it. (Task 1)
- The request is answered while its notification still waits to be posted: nothing is posted. (Task 1, `isOpen`)
- A command padded with spaces or line breaks to push its end out of sight: no buttons. (Task 2)
- Allow and the card's answer at nearly the same time: one answer reaches the agent. (Task 1)
- Any action used to open the session; now only a plain click does. (Task 3)

### Task 1: An answer finds only its own request

**Files:** Create `Packages/Sources/ShuttleCore/Session/NoticeAnswers.swift`,
`Packages/Tests/ShuttleCoreTests/NoticeAnswersTests.swift`. Modify `SessionNotice.swift`, `SessionController.swift`
(`notices(after:…)`) and the tests that name `.waiting(isQuestion:)`.

**Interfaces, produced:**

```swift
case waiting(ApprovalRequest)          // SessionNotice, replaces waiting(isQuestion:)

@MainActor public final class NoticeAnswers {
    public init(workspace: Workspace, onGone: @escaping ([String]) -> Void)
    public func track(_ id: String, _ request: ApprovalRequest, of ref: SessionRef)
    public func isOpen(_ id: String) -> Bool
    public func answer(_ id: String, with decision: ApprovalDecision) async
}
```

- [ ] Write the tests, on a real `Workspace` with a fake engine:
  - `allowReachesTheSession`: one response with the request's id.
  - `aSecondAnswerIsDropped`: two answers, one response.
  - `answeredInTheAppFirst`: after `controller.respond`, `onGone` gets the id, `isOpen` is false, no second response.
  - `withdrawnOrChanged`: `.approvalWithdrawn`, and the same id with another command, each close it.
  - `sameIDInANewProcess`: answer, suspend, resume, same request again; the first id answers nothing.
  - `otherRequestsStay`: two pending, one answered; the other is still open.
  - `withoutAFolder`: the notice's request equals the pending one after its adjustment, so an answer arrives.
- [ ] Run `cd Packages && swift test --filter NoticeAnswersTests`: fails to compile.
- [ ] Implement. An entry is the ref, the request and the controller's `openCount`. It is open while the hosted
  controller has the same `openCount` and its `pendingApprovals` contains an equal request. One
  `withObservationTracking` covers all entries and starts again after each change, as `DockBadge` does; none runs without
  entries. `answer` removes the entry before it awaits.
- [ ] Run the filter, then `SessionNoticeTests`, `InAppNoticesTests`, `FamilyReportsTests`, `WorkspaceFamilyTests`: pass.

### Task 2: What fits in a notification

**Files:** Create `Packages/Sources/ShuttleUI/Approvals/ApprovalNotice.swift`,
`Packages/Tests/ShuttleUITests/ApprovalNoticeTests.swift`.

**Interfaces, produced:**

```swift
public enum ApprovalNotice {
    public static let allow: ApprovalDecision   // .allow
    public static let deny: ApprovalDecision    // ApprovalChoices.bareDeny
    /// nil when the notification can't show all the card would.
    public static func body(for request: ApprovalRequest) -> String?
}
```

- [ ] Write the tests: `git push` gives itself; the reason and `Asked by Explore` follow on their own lines; a question,
  plan, sub-session, edit, `.other` tool and a request with a link give nil; four lines give nil; 400 characters give
  nil; a third line of 200 pt gives nil and one of 100 pt doesn't; a tab, a zero-width space, a right-to-left override
  and a no-break space each give nil; an empty command gives nil; `echo é 日本` is fine.
- [ ] Run `swift test --filter ApprovalNoticeTests`: fails to compile.
- [ ] Implement with `CTTypesetterSuggestLineBreak` per paragraph. Refused scalars: general categories control (except
  `\n`), format, line and paragraph separator, private use, unassigned, and any space but U+0020.
- [ ] Run the filter: passes.

### Task 3: The notification itself

**Files:** Modify `Shuttle/Services/NotificationService.swift`, `Shuttle/ShuttleApp.swift`,
`docs/notes/implementation-notes.md` (Notifications, Session notices).

**Interfaces, consumed:** `NoticeAnswers`, `ApprovalNotice.body(for:)`, `.allow`, `.deny`.

- [ ] Register category `approval` with actions `allow` and `deny`, both `.authenticationRequired`.
- [ ] Every `.waiting` notice gets an id `approval-<UUID>` and is tracked, so it goes once answered, with or without
  buttons. Its content is built when it is delivered: skipped when no longer open, with buttons only if `body(for:)`
  gives text and `showPreviewsSetting` isn't `.never`. After adding, one that closed meanwhile is removed.
- [ ] The default action opens the session; `allow` and `deny` go to `NoticeAnswers`; anything else does nothing.
- [ ] At launch remove delivered notifications whose id starts with `approval-`; at quit, the open ones.
- [ ] Run `cd Packages && swift test`: all pass. Run `scripts/build.sh`: builds.
- [ ] In Shuttle Dev, with a real Claude Code and a real Codex session: see the spec's Checks.

### Task 4: The website

**Files:** Modify `website/index.html`, `website/assets/js/day.js`, `website/assets/css/site.css`,
`website/assets/css/app.css` (old `.day-list` rules go), `website/whats-new.html`, `website/README.md`,
`website/DESIGN.md`, `website/PRODUCT.md`, `website/docs/1-content-strategy.md`, `2-wireframe.md`, `4-process.md`.
**From:** `.superpowers/mockup/while-away/`.

- [ ] Move the mock in, merging its rules into the section's own instead of appending them.
- [ ] Add Options to a notification that can be answered: shown on hover and keyboard focus, always on touch. It opens a
  menu with Allow and Deny; arrow keys, Esc and a click outside work. An edit's notification has none.
- [ ] At rest: `git branch -d` waits (command) and `Edit cli.py` waits (edit, with its diff). Allow in place keeps the
  notes in front; Allow on the card leaves Shuttle open until the visitor goes back.
- [ ] Drive it in Chrome at 1440 and 390 wide, light, dark and Reduce Motion, and in WebKit: no errors, no sideways
  scroll, both ways of answering, keyboard only.
- [ ] Update What's new and the site's docs.
