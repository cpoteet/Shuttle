# Shuttle: tabs in the slash lists, a spinner in the sidebar

Date: 2026-12-23
Status: approved by Chris 2026-12-23
Builds on: `2026-12-21-everyday-use-design.md` (slash commands) and `2026-12-23-status-area-design.md` (sidebar)

## Intent

Chris sees the slash list as one long, unbroken list: 62 commands come before the first other heading, and about 8 rows
show at a time. He also wants anything that is working to spin, and the sidebar's Working icon stands still.

## Slash lists

- Tabs at the top of both lists, the + menu's and the one "/" opens: All, Commands, Skills, Plugins, each but All with
  its count. The sections of All follow the same order.
- All is the default. Its current section's heading stays in view while scrolling, and never covers the keyboard's row.
- Typing searches everything: it returns to All, counts follow the matches, and a tab with none is gone. With one kind
  of command left there are no tabs.
- The card keeps All's height on every tab, so the tabs don't move under the pointer.
- Arrow keys and Return work on the rows of the chosen tab. The tabs themselves are for the pointer and VoiceOver: every
  key that could change them already does something else.

## Sidebar

- A working session shows the task list's spinner in place of the still "rays" symbol, in the status area and in its
  folder. White on a selected row, still with Reduce Motion.
- This replaces "The 'rays' symbol for Working stands still" in the status area's plan. The spinner is a Core Animation
  layer, so the app does no work for it. The window server's share is in the notes, "Animations that run while an agent
  works".

## Not included

- An MCP tab. MCP servers give the agent tools, and none of the saved lists has an entry from one.
- Hiding Claude's dead commands, such as `/agents` "(removed)". The first spec keeps every command.

## Approaches

1. **Tabs over one list (chosen).** Nobody needs to know what kind a command is to find it.
2. **A submenu for each kind.** Shorter lists, but you must know whether something is a skill or a plugin first.
3. **Pinned headings alone.** Smallest change, but skills stay a long scroll away.

## Steps

1. Spinner: a tint for `ActivitySpinner`, then `StatusIcon`.
2. `SlashTabs`, one pure function for the tabs and the rows shown, used by both lists' keys and views.
3. The pinned heading, from the scroll offset and the fixed row heights; the stack stays plain.
