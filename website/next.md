# Waiting for the next release

What people will notice in the next release. `scripts/release.sh` moves it to `whats-new.html` under that day's date and
empties this list. This file isn't published. An empty list is fine: small fixes don't need an entry.

One heading and one or two sentences each, the most important first. Say what changed for the person using Shuttle, in
the voice of `docs/1-content-strategy.md`. Put `Claude Code only` or `Codex only` on a line of its own where it applies.

For something big, put `Announcement` on a line of its own. The entry becomes a gold card at the top of its day.

---

## Shuttle is now public

Today is Shuttle's first public release. Anyone can download it, and the code is on GitHub. Below is everything new
since yesterday, and the older dates show how it got here.

Announcement

## Shuttle asks before it trusts a folder

A project can bring its own setup for Claude Code: commands and skills, and also hooks and MCP servers, which can run
commands without asking. The first time you open a folder that has one, Shuttle asks whether you trust it. Until you
say yes, sessions there use only your own setup. Folders you've already trusted in Claude Code aren't asked about.

Claude Code only

## Search everything that was said

⌘F, or the magnifying glass beside New session, now looks through your conversations as well as their titles. Pick a
result and the session opens at that message.

## Fork a session, or edit an earlier message

Fork copies a session up to the point you choose and leaves the original as it was, while Edit replaces one of your
messages and everything after it. Your files stay as they are either way.

## Run a command from a reply

When an agent gives you a one-line command, you can click Run beside it. The output shows in the right panel, and the
agent doesn't see it.

## Choose which MCP servers a session has

The + menu lists your MCP servers and lets you switch them for one session. Settings has the same list for new sessions,
where Claude's connectors now start switched off.

## Sign in to an MCP server

If a server needs you to sign in, you can do that from its card in the session, from the + menu or from Settings. Your
browser opens, and the session can use the server right after.

## Unsent messages stay

If you quit with a message half written, it's still in the message box when you come back, along with its attachments.

## Light, dark, or like your Mac

Settings now has a page for each subject, and Appearance lets you keep Shuttle light or dark whatever your Mac does.

## Publish pages with Artifacts

Claude Code can now make and update pages on claude.ai from Shuttle, and new pages start private. Turn on Artifacts
first, under MCP servers in the + menu or in Settings.

Claude Code only

## Shuttle follows Claude into a worktree

When Claude moves a session into a git worktree, links, commands and approvals now use the worktree's files, and the
folder's name says where you are.

Claude Code only

## Scheduled tasks run on time

A session with a task scheduled now stays open until the task has run. Before, Shuttle could close it for being idle.

Claude Code only

## Know when Shuttle has an update

The bottom of the sidebar tells you when there's a newer Shuttle, with links to the news and the download. It never
updates itself.

## Shuttle is lighter while your agents work

A reply that streams in takes noticeably less of your Mac's processor than before, and long conversations scroll more
smoothly. Opening Shuttle takes about half as much work, and it needs less memory while it waits on an agent.

## Less work after every reply

Claude Code no longer reads through a week of your conversations each time Shuttle checks your plan's limits, which could
cost over a second of processor time after every reply.

Claude Code only

## Return waits a moment before it allows

Return still answers a card with Allow, but only once the card has been on screen for a second, so a Return meant for
your message can't approve something you haven't read. The number keys work as before.

## Headings that are easier to find

Folder names, panels, cards and the headings in a reply are now bolder, and most are a little larger. Replies also have
more space between the lines.
