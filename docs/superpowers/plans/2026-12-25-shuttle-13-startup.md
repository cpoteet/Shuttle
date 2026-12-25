# Shuttle Plan 13: one start page

**Goal:** Every launch, and every moment nothing is selected, shows a new session in the last used folder.

**Architecture:** `Workspace` stops saving the selection and gains `openStart(in:)`. The main window calls it whenever
nothing is selected, which covers launch, deleting the open session and removing its project. A start without a folder is
a No folder session marked as still needing one; the message box holds its first message.

**Spec:** `docs/superpowers/specs/2026-12-25-startup-design.md`

## Constraints

- No commit until Chris asks. Test in Shuttle Dev only. An existing `workspace.json` must load.
- Core and interface name no CLI. Nothing new is asked of a CLI, so `check-clis.sh` and `docs/updating.md` stay as they are.

## Review Focus

- A notification click that launches Shuttle wins over the start page, whichever comes first.
- A draft on the start page survives choosing a folder, choosing No folder, and visiting another thread.
- Launching and quitting leaves nothing about the unsent session in `workspace.json`.
- A removed last folder asks, and does not fall back to an unrelated one.
- ⌘N on a page that still needs a folder doesn't start in No folder.

### Task 1: Core

**Files:** `Workspace.swift`, `WorkspaceStore.swift`, `WorkspaceListing.swift`, `WorkspaceNews.swift`,
`WorkspaceUpdates.swift`, new `WorkspaceStart.swift`; new `WorkspaceStartTests.swift`, and the tests of the restored
selection.

**Produces:** `openStart(in: UUID? = nil)`, `startProject: UUID?`, `needsFolder(_:) -> Bool`,
`isUnusedStart(_:) -> Bool`, `dropStart(_:)`; saved `lastUsedProject: UUID?`.

- [x] Failing tests: the folder rule (last sent, one project, removed, older file), needing a folder and settling it,
  dropping, notifications, what is saved
- [x] Implement; `swift test --filter ShuttleCoreTests` passes

### Task 2: Interface

**Files:** `FolderMenu.swift` (`Place.unchosen`), `SessionStart.swift`, `MessageBox.swift` (`onNeedsFolder`),
`SidebarSessions.swift` (`newSessionSection` returns nil when nothing decides), `SidebarView.swift`, `MainWindow.swift`.

- [x] Failing tests: the menu's rows, the greeting, a held Send keeps the draft, the ⌘N rule
- [x] Implement; the whole suite passes

### Task 3: Notes and a look

- [x] `implementation-notes.md`: Workspace, Window restoration, Main window, Sidebar sections, catalogs
- [x] Shuttle Dev: launch after quitting on an old thread and on an unsent session, no folder yet. Not done: deleting the open session, and Codex
