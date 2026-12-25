# Shuttle: one start page

Date: 2026-12-25
Status: agreed with Chris 2026-12-25
Builds on: `2026-12-21-everyday-use-design.md` (item 12, No folder), and replaces its rule that ⌘N starts in No folder
when it can't pick a project; and `2026-12-24-warm-look-design.md` (the greeting)

## Intent

Launching Shuttle showed an old thread one time and an empty "Choose a session or press ⌘N." the next. Chris wants every
launch to look the same, and no session to end up without a folder by accident.

## What it does

- **Launch** always opens a new session, in the folder a message was last sent in, with the agent last used. The last
  selected session is no longer reopened or saved.
- **No known folder** (first launch, or that project was removed): with one project it is that one. Otherwise the page
  asks for a folder. Typing works; Send opens the folder menu, which also offers "No folder". The message stays.
- **⌘N** uses the selected session's folder, as before. Where it had nothing to go by it now follows the launch rule
  instead of starting in No folder.
- **No folder** stays, for when it is picked: in the folder menu, or with its own + in the sidebar.
- **The empty screen is gone.** Deleting the open session, or opening it in the agent's own app, leads to a new session
  in the same folder. Removing its project leads to the launch rule.
- **A start page Shuttle opened by itself** leaves the sidebar when another session is opened and nothing was typed.
- A clicked notification still opens its session, also when the click launches Shuttle. Closing and reopening the
  window keeps the session that was open.

## Not included

- Removing No folder. It answers "every session needs a folder" from 2026-12-21, and both agents have rules for it.
- Asking for a folder at every launch.

## Approaches

1. **Last folder, shown large and easy to change (chosen).** No extra click when carrying on; a wrong guess stands out.
2. **Ask every time.** Never wrong, but one more step at every launch.
3. **Reopen the last thread, fixing only the blank case.** Least change, but launches still differ.
