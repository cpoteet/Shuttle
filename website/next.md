# Waiting for the next release

What people will notice in the next release. `scripts/release.sh` moves it to `whats-new.html` and empties this list.
This file isn't published. An empty list is fine: small fixes don't need an entry.

Each entry goes under the day its heading was committed here, so commit it together with the change it's about.

One heading and one or two sentences each, the most important first. Say what changed for the person using Shuttle, in
the voice of `docs/1-content-strategy.md`. Put `Claude Code only` or `Codex only` on a line of its own where it applies.

For something big, put `Announcement` on a line of its own. The entry becomes a gold card at the top of the release's
day.

For the next release: `setup.html`, `index.html`, the README and `docs/1-content-strategy.md` still say that signing in
needs a terminal. Change that when Shuttle's own sign-in ships, then remove this paragraph.

---

## Shuttle helps you get started

If neither Claude Code nor Codex is ready yet, Shuttle now opens with a short checklist that takes you to your first
message. You can sign in right from the app, and your browser does the rest.

## Shuttle only shows the agents you use

An agent you haven't installed or signed in to no longer fills the model menu and Settings with things that can't work. You'll
find it in Settings whenever you want to set it up.

## Sessions without a folder stop asking about everything

A session without a folder now follows your usual permission mode, and you can switch to any other, just as you can in a
project. The agent still asks you where a new file should go.
