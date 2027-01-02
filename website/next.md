# Waiting for the next release

What people will notice in the next release. `scripts/release.sh` moves it to `whats-new.html` and empties this list.
This file isn't published. An empty list is fine: small fixes don't need an entry.

Each entry goes under the day its heading was committed here, so commit it together with the change it's about.

One heading and one or two sentences each, the most important first. Say what changed for the person using Shuttle, in
the voice of `docs/1-content-strategy.md`. Put `Claude Code only` or `Codex only` on a line of its own where it applies.

For something big, put `Announcement` on a line of its own. The entry becomes a gold card at the top of the release's
day.

---

## Claude can use the apps on your Mac

Codex could already work in your Mac apps, and now Claude can too. Turn on Computer use in the + menu, and Claude can
read a window, press its buttons and type in it, while you watch each step in the conversation. It's off until you turn
it on, and only for that session, and Shuttle asks before Claude uses an app: you can allow one action, or that app for
the rest of the session. It works through Codex's computer use, so you need the ChatGPT app and Codex on your Mac.

Claude Code only

## You can follow Codex's computer use

While Codex works on your screen, Shuttle now tells you what it's doing at each step, such as "Opening a new Safari
tab". When it's done, the line above its answer says how it went in a few words.

Codex only
