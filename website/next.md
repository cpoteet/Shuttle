# Waiting for the next release

What people will notice in the next release. `scripts/release.sh` moves it to `whats-new.html` and empties this list.
This file isn't published. An empty list is fine: small fixes don't need an entry.

Each entry goes under the day its heading was committed here, so commit it together with the change it's about.

One heading and one or two sentences each, the most important first. Say what changed for the person using Shuttle, in
the voice of `docs/1-content-strategy.md`. Put `Claude Code only` or `Codex only` on a line of its own where it applies.

For something big, put `Announcement` on a line of its own. The entry becomes a gold card at the top of the release's
day.

---

## Checklists show up for real work

When you ask for something that takes a few steps, the agent now writes them down first and ticks them off in the
Activity panel as it goes. This works with Claude Code and Codex, also in the sessions you already have. Quick questions
stay without one.

## Name your folders, and pick their color

Right-click a folder in the sidebar to give it another name or one of five colors. The folder on your Mac keeps the name
it has.

## See what a subagent did, and which model it ran

A subagent's thread now looks like the main one: its steps fold into a line you can open, and its report reads as a
normal reply. It follows your "Show tool activity" setting too. The model it runs is shown in the Activity panel and at
the top of its thread.

## Claude can look up what you did in the cloud

Claude Code only

Ask about something you worked out in a Claude Code cloud session, and Claude now looks for that session in your commits
and scheduled tasks and reads it. If it can't find the one you mean, it asks you for the link.

## Shuttle now needs macOS 26

If your Mac is still on macOS 15, the version of Shuttle you have keeps working, but this one and later ones won't open
until you update macOS.
