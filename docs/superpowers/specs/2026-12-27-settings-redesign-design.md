# Settings in panes, and a light or dark setting

Date: 2026-12-27. Status: approved by Chris on 2026-12-27.
Mockup: https://claude.ai/artifact/F4NhQwC8UYAjZqy35wSf4Q (a copy is `.superpowers/mockup/settings.html`, not in git).
Where it and this document differ, this document counts.

Chris approved the four panes and the look, and asked for the agents' real logos, in a single color. Marked
**(my call)**: decided by the agent, not confirmed by Chris on its own.

## Why

Settings is one page, 520 pt wide. With two agents it is about 755 pt high, and 949 with every notice showing, and each
new setting makes it longer. Chris also wants to choose light or dark for Shuttle instead of always getting the Mac's.
Claude Duet's settings are the kind of polish he means: an inspiration, not something to copy.

## Goals

1. A setting is found by its pane, not by scrolling.
2. Shuttle can be light, dark, or follow the Mac.
3. Settings looks like the rest of Shuttle.
4. Everything Settings does today still works, with the same stored values.

## Non-goals

- More themes, accent colors or text sizes. There is still one look, in light and dark.
- Settings Shuttle doesn't have, such as usage or memory.
- A search field. There are four panes. **(my call)**
- The logos anywhere but Settings.

## Anti-goals: it fails, even if it works, if...

- The window opens in the wrong colors and then changes.
- A notice that shows today can be missed because its pane is closed.
- The interface names an agent in code.

## The window

A sidebar of 208 pt beside the open pane, about 800 × 628 pt in all, not resizable. It keeps that size in every pane.
628 is what the fullest agent pane needs with a warning, an update and a drift row. When a pane needs more, or the
screen has less room, the pane scrolls and the sidebar stays.

The sidebar reaches up behind the window's buttons, as in the main window. It holds:

- Appearance
- Notifications
- a small heading, "Agents", then a row for each registered agent, with its logo and name

The open pane's row is gold (`selected`). Up and down move between rows, and VoiceOver reads the row, whether it is
selected, and its notice. Settings opens on Appearance; opened again before a quit, on the last pane. **(my call)**

**Notices in the sidebar.** A row shows one sign at its right end: a warning triangle for an agent's advisory or for
blocked notifications, else a down arrow for an update. Unrecognized messages get no sign, since nothing is asked of
Chris. **(my call)**

## The panes

Each starts with its title and one line under it.

**Appearance.** The line says what is in effect: "Shuttle matches your Mac, which is dark right now." or "Shuttle stays
light, whatever your Mac does."

- *Theme:* Light, Dark, System, each a small picture of a Shuttle window in the real palette. In System's, the light
  and dark halves meet along the icon's five threads. The choice has a ring and a filled dot, so color isn't its only
  sign.
- *Show tool activity:* Full, Summary, Answers only, with a sentence on the choice and a small sample of a thread. The
  sample is drawn for this page; it doesn't run the real thread view. **(my call)**

**Notifications.** The two switches, worded as today. When macOS blocks Shuttle, a notice above them says so, with "Open
System Settings", and the line under the title says the choices wait until macOS allows notifications.

**An agent.** Its logo at 32 pt beside its name, and "New sessions start with these choices."

- The advisory, if any, first.
- *Model, Effort, Fast mode, Permission mode*, by today's rules: the "more" models after a divider, efforts that follow
  the model, no Fast row for a model known not to have it, a saved value that isn't listed keeps its row, and the
  mode's summary stands under its name.
- A choice left to the agent reads "Default (Opus 5.6)" instead of "Opus 5.6 (Claude Code's current default)", in the
  secondary color, and "Default" while the value isn't known. The pane already names the agent.
- Under the card: "Default follows Claude Code's own general settings. A project's settings can differ."
- *Command line tool:* the version, "Homebrew · Tested" and the path, which is only a tooltip today. Below, when there
  is something to say, the update with Copy and the unrecognized messages with Copy List.

## Light, dark and system

- One stored value: `system`, `light` or `dark`. Unset or unknown means `system`, so nothing changes for Chris until he
  picks. Shuttle and Shuttle Dev each have their own, like every other setting.
- It is applied to the whole app through `NSApp.appearance` (`nil` for System). `ActivityPalette` and the code colors
  already resolve by appearance, so no view needs to know the setting. The menus and the search window copy their
  window's look when they open, so one left open during a change has to be updated or closed.
- It is set before the first window is made, and again the moment a choice is made. Nothing restarts.
- Notifications, the Dock icon and system dialogs run by macOS keep the Mac's own look.

## The logos

Claude Code gets the Claude spark and Codex the cloud outline with the prompt sign, both in a single color. The shapes
come from the vendors' own apps on Chris's Mac: the spark from Claude, the outline from ChatGPT, which draws it in one
color itself. Both are vectors, so they are sharp at any size. Copies are in `.superpowers/mockup/settings-logos/`; they
move into the repo when this is built.

- They take the color of the symbols around them: in the sidebar the secondary text color, and the main text color on
  the open pane's row and beside the title. So they follow light and dark by themselves.
- The shapes stay as they are, with no tile behind them.
- Each engine module carries its own file, and `EngineDescriptor` gains an optional logo that the interface draws. That
  keeps the layer rule. An engine without one, such as the perf engine, gets a plain symbol.
- They are read when Settings first opens, not at launch, and kept.
- The name always stands beside the logo, so the logo is hidden from VoiceOver.
- They are trademarks of Anthropic and OpenAI, used here only to say which agent is meant. `NOTICE` says so. Neither
  company's brand rules have been checked yet; that comes before a public release that has them.

## Approaches

1. **A sidebar with panes (chosen).** Room for more panes and agents, notices visible from every pane, and the main
   window's own look. It costs a custom window: today's `Form` and fitted height go.
2. **The Mac's toolbar tabs.** Least code, and the system draws it. But tabs have no place for a notice or a group of
   agents, the window changes height at every tab, and it keeps the grey system look.
3. **One page, with sections that fold.** The smallest change. The page still grows, and what is folded is missed.

For light and dark, SwiftUI's `preferredColorScheme` was the other way. It has to be repeated in every window, while
`NSApp.appearance` is one place.

## What this changes elsewhere

- **The warm-look spec** lists a theme picker as a non-goal. Light, dark or system is a choice between its two versions
  of the one look, so the look stands; the spec gets a line pointing here.
- **`implementation-notes.md`:** "Settings" is rewritten. "Colors" says Settings stays the system's; now only sheets and
  alerts do.
- **`docs/updating.md`** says where the version in use shows. The place changes, the words don't.
- **`check-clis.sh`** needs nothing: no new request, field or message from either CLI.
- **Performance:** nothing new runs while a thread scrolls or streams. At launch one stored value is read.

## Checks

- Each stored value gives the right appearance; unset and unknown give System.
- The pickers' tests stay, with the new wording. The logo comes through the descriptor, and an engine without one works.
- `PaletteTests` gains the pairs Settings adds: text and secondary text on a card, on the gold row and on the notice.
- Every pane renders in light and dark. The fullest agent pane fits in 628 pt.
- By hand in Shuttle Dev: switch themes with a thread, a drawing, a menu and the search window in use; change the Mac's
  appearance under System; launch in the theme the Mac isn't in and watch for a flash.

## Left to the builder

- The sidebar behind the window's buttons was tried on 2026-12-27 in a throwaway app on macOS 27.3, and a `Settings`
  scene allows it. On macOS 15 it is still untried; if it fails there, that version keeps an ordinary title bar.
- Standard controls or drawn ones, as long as they have the keyboard and VoiceOver behavior of the standard ones.
- Exact spacing, from `Corner`, `TypeSize` and the mockup.
