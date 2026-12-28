# Shuttle Plan 16: settings in panes, and light or dark

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans
> to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Settings opens as a sidebar with four panes in Shuttle's own colors, and Shuttle can be light, dark or follow
the Mac.

**Architecture:** `AppTheme` is one stored value applied through `NSApp.appearance`; the palette already follows that.
Each engine module hands its logo to the interface as SVG text in `EngineDescriptor`. `SettingsView` becomes a sidebar
and one open pane, fed by today's `AgentSettings`, so what is stored and read doesn't change.

**Tech Stack:** Swift 6, SwiftUI, AppKit, Swift Testing.

**Spec:** `docs/superpowers/specs/2026-12-27-settings-redesign-design.md`. **Mockup:** `.superpowers/mockup/settings.html`;
its CSS and SVG hold the measures this plan doesn't repeat. **Logos:** `.superpowers/mockup/settings-logos/`.

## Global Constraints

- No commit until Chris asks. Shuttle Dev only; never open or change Shuttle or its data.
- No third-party dependencies. macOS 15+, Swift 6. Core and interface name no CLI.
- Stored keys and values that exist today stay as they are.
- Comments: none by default, one line at most; longer notes in `docs/notes/implementation-notes.md`.
- Sizes, corners, colors and timings only from `TypeSize`, `Corner`, `ActivityPalette` and `Motion`.
- The window is 800 × 628 pt, title area included; the sidebar 208 pt; logos 16 pt in the sidebar, 32 beside a title.
- Exact words: panes `Appearance`, `Notifications`; heading `Agents`; themes `Light`, `Dark`, `System`;
  `Default (<value>)`, `Default`; `New sessions start with these choices.`;
  `Default follows <agent>’s own general settings. A project’s settings can differ.`; `Command line tool`. The rest is
  given where it is used. Apostrophes are curly.

## Review Focus

- The Mac switches between light and dark while Settings is open on System: the window and the line under "Appearance"
  follow at once. (Task 4)
- The search window or a menu is open while the look changes: it changes too, and isn't left dark on light. (Task 1)
- A stored theme Shuttle doesn't know, such as one from a later version: System, not a crash or a blank choice. (Task 1)
- A very long model id or permission profile: it shortens in the middle, and its label stays whole. (Task 5)
- No agent registered, or the pane's agent is gone: Appearance opens and no empty "Agents" heading shows. (Task 4)

## Tried on 2026-12-27

In a throwaway app on macOS 27.3, not on macOS 15:

- A `Settings` scene takes a full-height sidebar with all of these: `.fullSizeContentView`,
  `titlebarAppearsTransparent` and `titleVisibility = .hidden` set on its window, and
  `.toolbarBackgroundVisibility(.hidden, for: .windowToolbar)` on the content. Without the last, a dark band covers the
  title area.
- `.ignoresSafeArea(.container, edges: .top)` goes inside the fixed frame, and that frame is the title area's height
  less than the window. With a 628 pt frame the window came out 660.
- `NSApp.appearance` set in `applicationWillFinishLaunching` comes before any window exists.
- `NSImage(data:)` reads both logos from SVG, and they draw sharp in one color as template images.

## Files

| File | Holds |
|---|---|
| `ShuttleUI/Theme/AppTheme.swift` | The stored theme and applying it |
| `ShuttleCore/Engine/EngineLogo.swift` | A logo as SVG text |
| `ClaudeEngine/ClaudeLogo.swift`, `CodexEngine/CodexLogo.swift` | Each agent's own |
| `ShuttleUI/Settings/AgentLogo.swift` | Draws one, in the text color around it |
| `ShuttleUI/Settings/SettingsPane.swift` | Which panes there are, their signs, moving between them |
| `ShuttleUI/Settings/SettingsView.swift`, `SettingsSidebar.swift` | The window's content and its sidebar |
| `ShuttleUI/Settings/SettingsCard.swift` | A pane's title, card, row and notice |
| `ShuttleUI/Settings/AppearancePane.swift`, `ThemePicture.swift`, `ToolActivitySample.swift` | Appearance |
| `ShuttleUI/Settings/NotificationsPane.swift`, `AgentPane.swift` | The other panes |

`AgentDefaultsForm.swift` and `SettingsWindowSize.swift` go, with the tests of `FittedHeight` and `WindowFit`.

### Task 1: Light, dark or system

**Files:** create `Theme/AppTheme.swift`; modify `Shuttle/ShuttleApp.swift`, `Search/SearchWindow.swift`,
`Menus/ComposerMenuPanel.swift`; test `ShuttleUITests/AppThemeTests.swift`, `SearchWindowTests.swift`,
`ComposerMenuTests.swift`.

**Produces:** `public nonisolated enum AppTheme: String, CaseIterable, Identifiable, Sendable { case light, dark, system }`:
- `static let storageKey = "appearance"`, `static let defaultValue = AppTheme.system`, `var title: String`
- `static func stored(in defaults: UserDefaults) -> AppTheme`
- `var appearanceName: NSAppearance.Name?` (`.aqua`, `.darkAqua`, nil)
- `@MainActor func apply()`, which sets `NSApp.appearance`

- [x] Failing tests: `unsetAndUnknownAreSystem` (nothing stored, and `"sepia"`), `storedValuesAreRead` (`"light"`,
  `"dark"`, `"system"`), `eachThemeHasItsAppearance`, `titlesInOrder` (`["Light", "Dark", "System"]`). Use `ScratchDefaults`
- [x] Failing tests that the search panel and a menu panel take `parent.appearance`: nil when the parent's is nil, and
  `.aqua` when the parent's is
- [x] Run `swift test --filter "AppThemeTests|SearchWindowTests|ComposerMenuTests"`: the new tests fail
- [x] Implement. In both panels `panel.appearance = parent.appearance` replaces `parent.effectiveAppearance`. The app's
  windows have none of their own, so an open panel then follows `NSApp`
- [x] First line of `applicationWillFinishLaunching`: `AppTheme.stored(in: .standard).apply()`
- [x] The same command passes

### Task 2: The logos

**Files:** create `Engine/EngineLogo.swift`, `ClaudeLogo.swift`, `CodexLogo.swift`, `Settings/AgentLogo.swift`; modify
`Engine/AgentEngine.swift`, `ClaudeEngine.swift`, `CodexEngine.swift`, `Settings/SettingsView.swift` (`AgentSettings`),
`Settings/WorkspaceSettings.swift`, `NOTICE`; test `ClaudeLiveSessionTests.swift`, `CodexEngineTests.swift`,
`ShuttleUITests/AgentLogoTests.swift`, `SettingsTests.swift`.

**Produces:**
- `public struct EngineLogo: Sendable, Equatable { public let svg: String; public init(svg: String) }`
- `EngineDescriptor.logo: EngineLogo?`, last in its `init`, `= nil`
- `ClaudeLogo.logo`, `CodexLogo.logo` (internal), the text of `claude.svg` and `codex.svg` as they are
- `AgentSettings.logo: EngineLogo?`, `= nil` in its `init`, filled from the descriptor in `all(in:)`
- `struct AgentLogo: View { init(_ logo: EngineLogo?, size: CGFloat) }` and
  `static func image(for logo: EngineLogo) -> NSImage?`

- [x] Failing tests: `descriptorNamesClaude` expects `logo: ClaudeLogo.logo`; `descriptorFlags` expects `CodexLogo.logo`; in
  both modules the logo is one `NSImage(data:)` can read, with a square size
- [x] Failing tests in `AgentLogoTests`: `isATemplate`, `isReadOnce` (the same `NSImage` twice), `brokenTextGivesNothing`
  (`"<svg"`). In `SettingsTests`, `theLogoComesFromItsEngine`: one fake engine with a logo and one without
- [x] Run `swift test --filter "AgentLogoTests|SettingsTests|ClaudeEngineAvailabilityTests|CodexEngineTests"`: they fail
- [x] Implement. A view that has no image shows the symbol `terminal`. The logo is hidden from VoiceOver. Images are kept
  by their SVG text and made when first drawn, so nothing is read at launch
- [x] `NOTICE` gains: "The Claude and Codex logos are trademarks of Anthropic and OpenAI. Shuttle shows them only to say
  which agent is meant."
- [x] The same command passes

### Task 3: "Default (…)"

**Files:** modify `Settings/AgentDefaultsItems.swift`; test `SettingsTests.swift`.

**Produces:** the first choice of each list reads `Default (Opus 5.6)`, or `Default` while the value isn't known.
`AgentDefaultsItems.title(of:in:)` gives a picker's shown words:
`static func title<Value>(of value: Value?, in choices: [Option<Value>]) -> String`, empty when none matches.

- [x] Change the expected words in `unsetComesFirst`, `unsetRowsNameTheValueInEffect`, `unsetRowsWithoutAReading`,
  `aModelTheCatalogLacksShowsItsID`, `effortsFollowTheModel`, `savedValuesReadPlainBeforeTheCatalogArrives` and
  `pageShowsTheValuesInEffect`; add `theShownWordsAreTheChoices`, over every selection of `everySelectionHasARow`
- [x] Run `swift test --filter SettingsTests`: they fail
- [x] Implement in `unset(_:)`; nothing else in the type changes
- [x] `swift test --filter SettingsTests` passes

### Task 4: The window, Appearance and Notifications

**Files:** create `SettingsPane.swift`, `SettingsSidebar.swift`, `SettingsCard.swift`, `AppearancePane.swift`,
`ThemePicture.swift`, `ToolActivitySample.swift`, `NotificationsPane.swift`; modify `SettingsView.swift`, `Theme/Palette.swift`,
`Shuttle/Views/SettingsRoot.swift`, `Shuttle/ShuttleApp.swift`; delete `SettingsWindowSize.swift`; test
`ShuttleUITests/SettingsPaneTests.swift`, `SettingsTests.swift`, `PaletteTests.swift`.

**Consumes:** `AppTheme`, `AgentLogo`, `AgentSettings.logo`.

**Produces:**
- `public enum SettingsPane: Hashable, Sendable { case appearance, notifications, agent(EngineID) }`
- `struct SettingsPaneRow: Identifiable, Equatable { let pane: SettingsPane; let title: String; let sign: SettingsSign? }`
  with `static func all(agents: [AgentSettings], notificationsBlocked: Bool) -> [SettingsPaneRow]`
- `enum SettingsSign { case warning, update }`, `var label: String`: `Warning`, `Update available`
- `SettingsPane.shown(in rows: [SettingsPaneRow]) -> SettingsPane`: itself, else `.appearance`;
  `SettingsPane.moved(by: Int, in rows: [SettingsPaneRow]) -> SettingsPane`, which stops at both ends
- `SettingsView(agents:notificationsBlocked:onOpenSystemSettings:pane: Binding<SettingsPane>)`
- `PaneTitle(title:detail:logo:)`, `SettingsCard { }`, `SettingsRow(title:detail:) { control }`,
  `SettingsNotice(text:) { button }`, used by Task 5
- `AppearancePane.detail(theme: AppTheme, isDark: Bool) -> String`,
  `NotificationsPane.detail(choices: NoticeChoices, isBlocked: Bool) -> String`

- [x] Failing tests in `SettingsPaneTests`:
  - `rowsInOrder`: Appearance, Notifications, then the agents as given
  - `anAdvisoryComesBeforeAnUpdate`, `driftHasNoSign`, `blockedNotificationsWarn`
  - `anUnknownAgentOpensAppearance`, `withoutAgentsThereAreTwoRows`, `movingStopsAtTheEnds`
  - `theLineSaysWhatIsInEffect`: `Shuttle matches your Mac, which is dark right now.` (and `light`),
    `Shuttle stays light, whatever your Mac does.` (and `dark`)
  - `theLineAboutNotifications`: `Shuttle tells you when something needs a look.`; with both off
    `Shuttle won’t notify you.`; blocked `Your choices here wait until macOS allows notifications.`
- [x] Failing test `picturesKeepTheirOwnColors`: hosted in an aqua and in a dark window, `ThemePicture(.light)`'s and
  `ThemePicture(.dark)`'s sidebars are the palette's light and dark `panel`
- [x] Failing test `theLineFollowsTheMac`: Appearance on System, hosted in a window that goes from aqua to dark; its
  accessibility text goes from `light` to `dark`. `isDark` is the view's own `colorScheme`
- [x] `PaletteTests`: a surface `settingsNotice` (`window`, `taskChip`), with `text` at 4.5 and `warning` at 3 on it;
  `secondary` at 4.5 on `box` and at 3 on `panel` for a symbol; `text` and `warning` on `panel` are there already
- [x] Run `swift test --filter "SettingsPaneTests|PaletteTests"`: the new tests fail
- [x] Implement the sidebar: buttons in a column that takes the focus and answers `onMoveCommand`. The open row is
  `ActivityPalette.selected`, `Corner.row`; its symbol, logo and sign take `text`, the others `secondary`, `link` for an
  update and `warning` for a warning. Symbols: `circle.lefthalf.filled`, `bell`, `arrow.down.circle`,
  `exclamationmark.triangle.fill`. A row is one VoiceOver element, with its sign's label as the value and `.isSelected`.
  The "Agents" heading shows only with an agent
- [x] Implement `ThemePicture(_ theme: AppTheme)` from the mockup's `mini` and `seam`, in its 170 × 108 box, with
  `.environment(\.colorScheme, …)` for each half and `ActivityPalette.thread(_:)` in light along the seam. The ground
  behind the small window is a new palette color, `desk` (`0xFFE9C8`, `0x101520`)
- [x] Implement Appearance. The theme choices are buttons with the picture, a filled dot and a ring in `systemAccent`,
  marked `.isSelected`. *Show tool activity* is a segmented `Picker` on `ThreadDensity`'s stored value, with
  `Every step and thought has its own row.`, `Steps and thinking fold into one row.` or
  `Only the last answer to each message.`; `ToolActivitySample(density:)` below has the mockup's words, a fixed height
  and is hidden from VoiceOver
- [x] Implement Notifications with system switches on `NoticeStorage`'s keys. The notice reads
  `Notifications are turned off for Shuttle in System Settings.` and has `Open System Settings`
- [x] A pane change fades with `Motion.swap`, and starts at the top. The agent panes show today's rows until Task 5
- [x] `SettingsRoot`: the window setup from "Tried"; the title area's height from
  `NSWindow.frameRect(forContentRect: .zero, styleMask: .titled).height`; the window's height is
  `min(628, visibleFrame.height)` of its screen, read again when it changes screens; `AppTheme` applied in `onChange`
  of its stored value. The refreshes on `appearsActive` stay as they are
- [x] `ShuttleApp` holds `@State private var settingsPane = SettingsPane.appearance` and passes the binding, so the pane is
  kept until quit
- [x] `swift test --filter "SettingsPaneTests|SettingsTests|PaletteTests|ThemeTests"` passes; build Shuttle Dev, open
  Settings, and check that a drag at the top moves the window and that nothing sits under its buttons

### Task 5: The agent panes

**Files:** create `AgentPane.swift`; modify `SettingsView.swift`; delete `AgentDefaultsForm.swift`; test
`SettingsTests.swift`.

**Consumes:** the parts of Task 4, `AgentDefaultsItems.title(of:in:)`.

**Produces:** `AgentPane(agent: AgentSettings)`; `AgentSettings.productLine: String?` and `statusLine: String?`, the parts
of `installation` before and after its first ` · `.

- [x] Failing tests: `theInstallationIsTwoLines` (`Agent One 2.1.360`, `Homebrew · Newer than the last tested version
  (2.1.352)`; nil for both without an installation), `theFullestPaneFits` (advisory, update, drift, four rows: at a width of 592
  its height is at most 628), `aLongValueLeavesItsLabelWhole` (a mode id of 120 characters: the pane is still 592 wide
  and no higher than with a short one)
- [x] Replace the four `Self.render("settings…")` calls with one per pane, `settings-appearance`,
  `settings-notifications`, `settings-agent` and `settings-agent-full`, each at 800 × 628
- [x] Run `swift test --filter SettingsTests`: the new tests fail
- [x] Implement, from the top: `PaneTitle` with the logo; the advisory as a `SettingsNotice`; the card with Model, Effort,
  Fast mode and Permission mode; the line about defaults; "Command line tool"
- [x] A choice is a `Menu` holding an inline `Picker`, so its label can be ours: the shown words, one line, shortened in the
  middle, `secondary` while unset and `text` once chosen, with the symbol `chevron.up.chevron.down`. Its VoiceOver label is
  the row's title and its value the shown words. "More" models follow a `Divider`; a model goes through `choosing(model:)`
- [x] "Command line tool": the two lines and the path, which can be selected; then the update with `Copy` and
  `Copies the Homebrew command that installs it.`; then drift with `Copy List` and
  `Copies names and counts, no message text.` The card is left out when all three are missing. `UpdateRow` stays for the
  main window's sidebar; both use its "Copied" for 2 seconds
- [x] `swift test --filter SettingsTests` passes. Look at the pictures from
  `SHUTTLE_RENDERS=<folder> swift test --filter settingsRender` beside the mockup, light and dark

### Task 6: Notes, checks and a look

- [x] `docs/notes/implementation-notes.md`: rewrite "Settings"; in "Colors", only sheets and alerts stay the system's; a new
  "Light, dark and system", which also says why panels take `parent.appearance`; "Tried" above goes under "Settings"
- [x] `docs/updating.md`: Settings shows the copy in use in the agent's pane, under "Command line tool". The warm-look spec's
  "A theme picker" line points to this spec
- [x] The whole suite passes: `cd Packages && swift test`. `scripts/build.sh` builds. `scripts/check-clis.sh` needs no change
- [x] In Shuttle Dev, with Settings beside the main window: Light, Dark and System with a thread, a drawing, an open menu
  and the search window; each pane by mouse, arrow keys and accessibility tree. Not done live: the Mac's own switch
  under System (it is on Auto; `theLineFollowsTheMac` covers it), a drawing, and VoiceOver itself
- [ ] Quit and open Shuttle Dev in the look the Mac isn't in: it opens in its own look; a flash was not filmed
- [ ] On macOS 15, if a VM has it: the sidebar behind the window's buttons. Otherwise tell Chris it wasn't checked there
