# Allow or deny from a notification, and the website section that shows it

Date: 2026-12-28. Status: approved by Chris on 2026-12-28. Issue: https://github.com/cpoteet/Shuttle/issues/7
Mock of the website section, from before the buttons: `.superpowers/mockup/while-away/index.html` (not in git).

Chris approved the direction on 2026-12-28. Marked **(my call)**: decided by the agent, not confirmed by Chris.

## Why

When an agent asks for something simple while Chris is in another app, answering it means switching to Shuttle and back.
The website's "An afternoon with five sessions" looks good but teaches nothing about Shuttle. Its replacement shows how
Shuttle reaches you while you work elsewhere, and is stronger if you can answer without leaving.

## Goals

1. A simple command can be allowed or denied from its notification, for Claude Code and Codex.
2. The notification shows everything the card would show about what is allowed.
3. The website section shows this as macOS really does it.

## Non-goals

- Answering questions, plans, edits, network access or sub-sessions from a notification.
- "Allow for this session", or a note with Deny.
- A new setting. The two switches decide what is posted, as today. **(my call)**

## Anti-goals: it fails, even if it works, if...

- An answer reaches another request than the one shown.
- Something is allowed that the notification cut off or hid.
- The website shows something the app or macOS doesn't do.

## What macOS 27.3 does

Seen on Chris's Mac on 2026-12-28 with a small test app, since removed:

- A notification has five lines: title, subtitle, and three of body, each about 270 pt wide. A longer body ends in "…".
- Two actions sit in an **Options** menu, shown when the pointer is over the notification. It covers the right end of the
  third body line.
- New apps get the banner style: it leaves after a few seconds and waits in Notification Center.

- Allow, clicked in the menu, arrived in the app. macOS sent it without bringing the app forward, and removed the
  notification itself.

Not seen yet: what `authenticationRequired` does on a locked Mac.

## Approaches

1. **Allow and Deny (chosen).** What the issue asks for. Two clicks, both in the Options menu.
2. **Allow alone.** macOS may show a single action as its own button, so one click. Not tested. Deny would need Shuttle,
   and one stray click would run a command.
3. **Buttons on every request.** Rejected: an edit or a plan can't be judged in three lines.

## Which requests get the buttons

All of these, else the notification is what it is today and a click opens the session:

- It is a tool request of kind `command`.
- The command, the reason and "Asked by <subagent>" fit in the three lines, measured in the system font, not counted in
  characters. Empty lines under them keep the command clear of the Options button, which covers the end of the last line
  and fades the one above. **(my call)**
- The command is a single line, so that its second line can't read as the reason.
- The text has no control or invisible characters other than line breaks. **(my call)**
- macOS shows previews. With previews set to "Never" the command would be hidden, so there are no buttons. **(my call)**

The rule lives in the session core or interface package, names no agent and has its own tests.

## The notification

- Title: the session's title. Subtitle: "Codex needs your approval". Body: the command, then the reason, then who asked.
- Allow is the card's plain Allow, for this one time. Deny is the card's Deny, which also stops the reply.
- Both need an unlocked Mac.
- Neither brings Shuttle forward. A click elsewhere on the notification opens the session, as today.

## One answer, for one request

Codex numbers its requests from 0 in each process, so the request's id can't identify it.

- Each notification gets its own random identifier. Shuttle remembers in memory which session and which whole request it
  was posted for.
- An answer counts only while that session still has that same request pending. If the content changed, it doesn't count.
- When a request is answered, withdrawn or changed, or its process ends, the entry is dropped and the notification is
  removed, also when it was still waiting to be posted.
- Shuttle removes these notifications when it quits, and any left from a crash when it starts. A button on one that is
  left does nothing.
- The answer goes through `SessionController.respond`, so the rules for sessions without a folder hold.
- Nothing polls. The work happens only when a request comes or goes.

## The website

The section becomes the mock, with these changes:

- Pointing at a notification shows Options, with Allow and Deny. On touch screens and with the keyboard, Options is always
  there. **(my call)**
- At rest two sessions wait: one with a command, answered in place while the notes stay in front, and one with an edit,
  whose notification opens Shuttle at the diff.
- After Allow on the card, Shuttle stays open until the visitor goes back to the notes, as in real life.
- The text under the sentence says that short commands can be answered from the notification and the rest opens Shuttle.
- The demo keeps notifications on screen, unlike macOS's banner style. The text says they wait in Notification Center.

What's new gets an entry for both agents. The website's docs that describe the old section are updated.

## Checks

- Tests for the rule, the match between answer and request, a reused id, a changed request, a session without a folder,
  and removal in each case.
- By hand in Shuttle Dev, with a real Claude Code and a real Codex session: Allow, Deny, answered in the app first, too
  long, quit with one waiting, and a locked Mac.
- The website in Chrome and Safari's engine, at desktop and phone width, light and dark, with the keyboard and with
  Reduce Motion.
- Nothing new is used from either CLI, so `scripts/check-clis.sh` needs no new check.

## Left to the builder

Type and file names, how the core reports that a request is gone, and the exact widths, checked against a real
notification.
