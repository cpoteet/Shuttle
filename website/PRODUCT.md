# Product

<!-- impeccable:product-schema 1 -->

*Written unattended on 2026-12-25 from the repository and Chris's brief. Lines marked (inferred) need his yes.*

## Platform

web

## Stack
delegated: static HTML, CSS and JavaScript with no dependencies and no build step, fonts self-hosted. It matches the app's own rule (no third-party code) and can be hosted anywhere.

## Users
- **Primary:** people on a Mac who already use Claude Code, Codex or both, often with several sessions going at once, and who lose track of which one is waiting for them. (inferred from the status area's intent)
- **Current users:** want to know what changed, whether a CLI update is safe, and how something works.
- **Not for:** people without either CLI, Windows or Linux users, teams looking for cloud agents.

## Product Purpose
Shuttle is a native Mac window for the Claude Code and Codex command line tools: a sidebar of projects and sessions, a narrow reading thread, a message box and an Activity panel. It exists because Chris likes the Claude Code and Codex desktop apps but not what they cost his Mac, and doesn't want to work in a terminal. Shuttle is the middle: light like a terminal, with the best parts of a desktop app. The website succeeds when the right visitor downloads the app and gets to a first reply.

## Positioning
The name comes from the part of a loom that carries thread back and forth. Sessions are threads. One calm window says what needs you, what is working and what finished. It stays out of the way until something needs you: light on the Mac is the first half of that, threads are the second. Neighbors sell more agents at once; Shuttle sells knowing where you stand with them.

## Operating Context
Used beside an editor, a browser and a terminal, on the user's own machine, with the user's own plan or key through each vendor's own CLI. Claude Code and Codex must be installed with Homebrew and signed in.

## Capabilities and Constraints
Verified in code, specs or notes:
- Claude Code and Codex in one window; one agent per session.
- Status area: Needs you, Working, Finished. A pill says when another session needs you.
- Approval, question and plan cards rise from the message box; digits, Return and Esc answer them; Deny can carry a note.
- A short command can be allowed or denied from its Mac notification, under Options. Everything else opens Shuttle at the session.
- Activity panel: a checklist for work that takes a few steps, background tasks with elapsed time, output and stop; plan usage limits; per-session tokens, cache hit, active time, lines.
- A subagent's thread reads like the main one, and names the model it ran.
- Folders can be renamed and given one of five colors in the sidebar. The folder on disk keeps its name.
- Changed files card with diffs. A terminal icon marks files changed by commands. There is no undo.
- Side chat: ask about a session without adding to it.
- Search finds sessions by title and by what was said in them, and opens the message (⌘F).
- Fork a session at any reply, or edit an earlier message. Files are never touched.
- Run on a one-line command in a reply, with its output in the right panel. The agent doesn't see it, and the command gets no input.
- MCP servers can be switched per session and signed in to. Claude's connectors and Artifacts start off.
- Follows a Claude session into a git worktree, but makes and removes none. Keeps a session open for a scheduled task (Claude Code only).
- Unsent messages survive a quit. Light, dark or like the Mac.
- Sub-sessions (Claude Code only): start, steer and hear back.
- Sessions without a folder, in the permission mode you use everywhere else; the agent asks where a new file should go.
- Sessions are read from the CLIs' own history, so earlier ones are already there.
- Shuttle never upgrades a CLI; it says when Homebrew has a newer one.
- Native SwiftUI, no third-party dependencies, macOS 26 or later. The installed build is Apple silicon only and 17 MB.
- Measured against the Claude app, the Codex app and Terminal with the same task: `docs/notes/performance-2026-12-29.md`.
- Knows the live state only of sessions it runs. Quitting ends their agents, after asking.
- No account and no analytics in the code. Asks Homebrew for CLI versions and GitHub for Shuttle's own at most every 6 hours, and fetches the icons of MCP servers.
- Apache 2.0 license; includes code from Clarc.

Not decided or not true yet:
- Price, support address, Intel build.

## Brand Commitments
- Name: Shuttle. Icon: five threads (red, orange, gold, teal, navy) forming an S on cream, or on navy in dark.
- The app's warm look, light and dark (`docs/superpowers/specs/2026-12-24-warm-look-design.md`). Chris asked for the site to use the app's design and feel.
- Thread colors are never the only sign of anything. Repeating movement means an agent is working, and nothing else.
- Agents are called Claude Code and Codex.
- Chris likes animations that surprise and delight, does not care for heavy scroll animation, and wants something innovative and interactive.

## Evidence on Hand
Performance notes, the git history (for a real changelog), the icon, the app's own strings and palette. No testimonials, users, logos, ratings, press or star counts: none may be implied.

## Product Principles
1. Show the app working before describing it.
2. Say the limits out loud; a wrong claim is worse than none.
3. Calm: color marks what is yours or active, the rest is quiet.
4. Nothing makes the visitor wait for an animation.

## Accessibility & Inclusion
Keyboard use throughout, Reduce Motion honored, light and dark, WCAG AA contrast.
