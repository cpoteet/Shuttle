# Shuttle: reorder the sidebar's folders

Date: 2026-12-24
Status: agreed with Chris 2026-12-24
Builds on: `2026-12-21-everyday-use-design.md`, and replaces its "This section is always first" for No folder

## Intent

Chris wants to put the sidebar's folders in his own order, No folder included. A folder's sessions go with it.

## What it does

- Drag a folder by its name. A line shows where it will land: between folders, never inside one.
- No folder moves like any other folder. It still can't be removed.
- Move Up and Move Down in a folder's right-click menu do the same, for the keyboard and VoiceOver.
- The order is saved. Until something is moved, No folder is first and the projects follow in the order they were added.
- A new project goes to the bottom.
- Nothing moves while searching, since some folders are hidden then.
- Open folders stay open. "Needs you", "Working" and "Finished" stay above the folders.

## Not included

- Reordering sessions inside a folder, or moving them between folders. They stay newest first.

## Approaches

1. **A drag of our own on the folder's name (chosen).** The folder moves as one block; Shuttle draws the line.
2. **The list's built-in reordering.** Less code, but it works row by row, and an open folder is several rows.
3. **Only Move Up and Move Down.** Simplest, slow with many folders.
