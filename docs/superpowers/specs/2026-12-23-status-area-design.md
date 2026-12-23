# Shuttle: status area and lighter notices

Date: 2026-12-23
Status: approved by Chris 2026-12-23
Mockup: https://claude.ai/artifact/VKdgN3XX2UkMaTHFxzCM3H (tick "Finished gets its own group"; keep "Small pill when one needs you")
Builds on: `2026-12-19-shuttle-design.md` and `2026-12-21-everyday-use-design.md` (sidebar length, search)

## Intent

Chris loses track of which sessions are running, which wait for him and which are done, short of opening each one. The sidebar should answer that at a glance. Viewing by folder is very important to him and stays as it is. Notices should be subtle.

## Goals

- One place at the top of the sidebar says what needs Chris, what is working and what finished unseen.
- Folders keep every session, in the same order as today.
- Something that needs Chris while he reads another session in Shuttle is noticed without a heavy card.
- Nothing leaves the status area unless Chris dealt with it or its state changed.

## Non-goals

- Sessions running in Claude Desktop, Codex or a terminal. Shuttle knows the live state only of sessions it runs.
- Answering an approval from the sidebar or the pill.
- A board view, snoozing, archiving, or clearing by age.
- Bringing back an approval after Shuttle quits. Quitting ends the agent's process and the request with it.

## The status area

It sits between Search and the folders. A group with no sessions isn't shown, and with no groups the whole area is gone.

| Group | Holds | Order |
|---|---|---|
| Needs you | Approval waiting, question waiting, stopped with an error | That order, then longest wait first |
| Working | A reply or background task is running | Longest running first |
| Finished | A reply completed and Chris hasn't seen it | Newest first, 3 shown, then "Show more" (5 at a time) |

A session is in one group at most: waiting beats error, error beats working, working beats finished. A reply that ends while a background task still runs stays in Working and moves to Finished when the task ends.

Each row has an icon, the title, how long it has been in that state, and a second line: the reason (or what it is doing, when known) and the folder. Each heading shows its count.

In the folders, a session's row shows Approve, Question, Error, Working or Finished in place of its time, with the same icon. A closed folder shows how many inside need Chris. A folder's short list still always shows sessions that are working or waiting; a finished one gets no such exception, since the status area lists it.

While searching, the status area is hidden and matches show in their folders.

## Leaving Finished

- Opening the session. An error in Needs you leaves the same way.
- Being in view when it finishes, so it never enters. In view means selected, in Shuttle's window, with Shuttle in front. If Shuttle isn't in front, it enters and leaves when Chris comes back to it.
- Starting to work again, which moves it to Working.
- "Mark as Read" in its menu, or "Clear" on the Finished heading for all of them.
- Deleting the session or removing its project.

"Mark as Unread" puts an idle session back in Finished, even while it is open; it then stays until it is opened again.

Approvals and questions leave only when they are answered or the session stops. A reply Chris stopped himself never enters Finished.

Finished and error marks survive quitting Shuttle.

## Notices

| Where Chris is | Needs him | Finishes |
|---|---|---|
| In that session | Nothing extra | Nothing extra |
| Elsewhere in Shuttle | Row lights up for 5 s, and a one-line pill at the top of the thread for 5 s | Row lights up for 5 s |
| In another app | Mac notification, as today | Mac notification, as today |

- Clicking the pill opens the session. A newer pill replaces the one showing. It never takes keyboard focus, and VoiceOver reads it.
- With Reduce Motion on, the light and the pill appear and go without animation.
- The Dock icon shows the Needs you count and nothing at zero.
- No new settings. The pill follows the existing switch for approvals; for an error it follows the switch for replies.

## Approaches

1. **Live state plus a small saved mark (chosen).** Waiting and working are read from the running session, as the sidebar's dot is today. Only "finished unseen" and "stopped with an error" are saved, with their time, by session in `workspace.json`. Little to keep in step, and it can't show an approval that no longer exists.
2. **A saved inbox of events.** Every notice becomes an entry with its own read state. It gives a history, but it can disagree with the session's real state, and Chris asked for status rather than a log.
3. **Better marks on the folder rows only.** Smallest change, but a session in a closed folder or below "Show more" is still lost, which is the problem.

The how is Claude's call, as Chris described outcomes.

## What the code already gives

- `Workspace.onNotice` reports finished replies, failed replies, approvals and questions for every session Shuttle runs. The marks and the pill can start from it.
- `NotificationService` and `NoticeGate` post only while Shuttle isn't active. That stays; the pill is the other half.
- An agent process that dies in the middle of a reply sets the session's error but gives no notice. It must count as an error here and give one.
- `SessionRow` draws the running dot in its own small view, so a state change redraws only that. The new rows keep that property.

## Left to the builder

- How one session can be listed twice in a `List` whose selection is the session, with both rows highlighted and the arrow keys moving through folder rows only.
- Where in the session core the combined state lives. It names no CLI (layer rule).
- Icons and exact spacing, from the existing palette.

## Done when

- Tests cover the group a session is in for each combination of states, every way of leaving Finished, saving and loading marks (including an older `workspace.json`), and which notice shows in each place.
- In the built app, a session that asks, one that fails and one that finishes in the background each behave as the tables say, in light and dark.
