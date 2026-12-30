# Waiting for the next release

What people will notice in the next release. `scripts/release.sh` moves it to `whats-new.html` and empties this list.
This file isn't published. An empty list is fine: small fixes don't need an entry.

Each entry goes under the day its heading was committed here, so commit it together with the change it's about.

One heading and one or two sentences each, the most important first. Say what changed for the person using Shuttle, in
the voice of `docs/1-content-strategy.md`. Put `Claude Code only` or `Codex only` on a line of its own where it applies.

For something big, put `Announcement` on a line of its own. The entry becomes a gold card at the top of the release's
day.

---

## See how full an older session is

Open an older session and the ring by the message box shows how much of its context is used, before you send anything.
Click it for the exact numbers. For Claude Code, the full breakdown still appears once the session is running.

## Number keys wait a moment too

A number key now answers a new card only once it has been on screen for a second, as Return does. If a card appears just
as you start a message with "1.", the 1 goes into your message instead of allowing something you haven't read. When
several cards are waiting, you can still answer one after another without the longer wait.
