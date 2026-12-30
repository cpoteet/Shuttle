---
name: Shuttle website
description: The Shuttle app's own look, extended to the web.
colors:
  thread-red: "#d9263e"
  thread-orange: "#f46036"
  thread-gold: "#f9b233"
  thread-teal: "#2a9d8f"
  navy: "#1b3a57"
  on-navy: "#ffffff"
  ground-cream: "#fff5e2"
  ground-cream-deep: "#ffe9c8"
  page: "#fffefa"
  panel: "#fbf4e6"
  card: "#ffffff"
  ink: "#26231d"
  ink-soft: "#5d564a"
  window-ink-soft: "#686155"
  line: "#e8dcc5"
  link-teal: "#1b6b61"
  night: "#1b3a57"
  on-night: "#fff6e6"
  on-night-soft: "#d6dbe0"
  gold-field: "#f9b233"
  gold-field-ink: "#1b3a57"
  command-cream: "#fff8ea"
  selected-gold: "#f9dfa3"
  return-sand: "#f3ebda"
  bubble-gold: "#fcedc9"
  code-sand: "#f8f3e8"
  waiting: "#b23a0a"
  done: "#2a7247"
  removed: "#b42318"
typography:
  display:
    fontFamily: "Tilt Warp, ui-rounded, system-ui, sans-serif"
    fontSize: "clamp(3.25rem, 7.1vw, 6rem)"
    fontWeight: 400
    lineHeight: 0.96
    letterSpacing: "-0.018em"
  headline:
    fontFamily: "Tilt Warp, ui-rounded, system-ui, sans-serif"
    fontSize: "clamp(2.1rem, 4.1vw, 3.5rem)"
    fontWeight: 400
    lineHeight: 1.02
    letterSpacing: "-0.012em"
  headline-page:
    fontFamily: "Tilt Warp, ui-rounded, system-ui, sans-serif"
    fontSize: "clamp(1.75rem, 2.7vw, 2.375rem)"
    fontWeight: 400
    lineHeight: 1.02
    letterSpacing: "-0.012em"
  title:
    fontFamily: "Figtree, system-ui, sans-serif"
    fontSize: "1.1875rem"
    fontWeight: 700
    lineHeight: 1.3
  lead:
    fontFamily: "Figtree, system-ui, sans-serif"
    fontSize: "clamp(1.125rem, 1.35vw, 1.25rem)"
    fontWeight: 400
    lineHeight: 1.45
  body:
    fontFamily: "Figtree, system-ui, sans-serif"
    fontSize: "18px"
    fontWeight: 400
    lineHeight: 1.55
  label:
    fontFamily: "Figtree, system-ui, sans-serif"
    fontSize: "1.0625rem"
    fontWeight: 600
    lineHeight: 1
  small:
    fontFamily: "Figtree, system-ui, sans-serif"
    fontSize: "0.9375rem"
    fontWeight: 400
    lineHeight: 1.55
  command:
    fontFamily: "ui-monospace, SF Mono, Menlo, IBM Plex Mono, Consolas, monospace"
    fontSize: "0.875rem"
    fontWeight: 400
    lineHeight: 1.45
  window:
    fontFamily: "-apple-system, BlinkMacSystemFont, Inter, system-ui, sans-serif"
    fontSize: "13px"
    fontWeight: 400
    lineHeight: 1.45
  window-thread:
    fontFamily: "-apple-system, BlinkMacSystemFont, Inter, system-ui, sans-serif"
    fontSize: "15px"
    fontWeight: 400
    lineHeight: 1.5
rounded:
  key: "6px"
  row: "10px"
  box: "14px"
  card: "20px"
  composer: "26px"
  pill: "99px"
spacing:
  gutter: "clamp(18px, 4.4vw, 64px)"
  column-gap: "clamp(28px, 6vw, 88px)"
  section: "clamp(72px, 9vw, 128px)"
  section-field: "clamp(64px, 8vw, 112px)"
components:
  button-primary:
    backgroundColor: "{colors.navy}"
    textColor: "{colors.on-navy}"
    typography: "{typography.label}"
    rounded: "{rounded.pill}"
    padding: "0 26px"
    height: "52px"
  button-small:
    backgroundColor: "{colors.navy}"
    textColor: "{colors.on-navy}"
    rounded: "{rounded.pill}"
    padding: "0 18px"
    height: "40px"
  button-quiet:
    textColor: "{colors.navy}"
    typography: "{typography.label}"
    rounded: "{rounded.pill}"
    padding: "0 26px"
    height: "52px"
  icon-button:
    textColor: "{colors.navy}"
    rounded: "{rounded.pill}"
    size: "44px"
  segmented-choice:
    textColor: "{colors.ink}"
    rounded: "{rounded.pill}"
    padding: "0 18px"
    height: "44px"
  segmented-choice-checked:
    backgroundColor: "{colors.navy}"
    textColor: "{colors.on-navy}"
  command-box:
    backgroundColor: "{colors.command-cream}"
    textColor: "{colors.ink}"
    typography: "{typography.command}"
    rounded: "{rounded.box}"
    padding: "4px 4px 4px 16px"
    height: "52px"
  answer-card:
    backgroundColor: "{colors.card}"
    textColor: "{colors.ink}"
    typography: "{typography.window}"
    rounded: "{rounded.card}"
    padding: "14px 10px 10px"
  answer-choice-return:
    backgroundColor: "{colors.return-sand}"
    textColor: "{colors.ink}"
    rounded: "{rounded.row}"
    padding: "4px 8px"
    height: "34px"
  message-bubble:
    backgroundColor: "{colors.bubble-gold}"
    textColor: "{colors.ink}"
    typography: "{typography.window-thread}"
    rounded: "{rounded.card}"
    padding: "10px 15px"
  message-box:
    backgroundColor: "{colors.card}"
    textColor: "{colors.ink}"
    typography: "{typography.window-thread}"
    rounded: "{rounded.composer}"
    padding: "7px 7px 7px 18px"
---

# Design System: Shuttle website

## Overview

**Creative North Star: "The Loom"**

The page is a loom. The five stripes of the app's icon are its threads, and each one is a project in a working copy of the app. What you do in that window moves the threads.

This is not a new look. It is the look of the Shuttle app, made bigger for the web. The five stripes are as big as a painted wall. They sit on the icon's cream or, in dark, on its navy. Headings look like a painted sign, and the text stays quiet.

The site has two layers. The page has its own type, sizes and buttons. The window is a copy of a Mac app and follows the app's. Don't mix the two sets of sizes.

**Key Characteristics:**
- Five flat stripes, always in the same order: red, orange, gold, teal, navy.
- Warm cream in light, deep navy in dark. Both are complete.
- One heavy, rounded sign face for headings. One plain face to read.
- Round buttons, and cards with soft corners.
- A real, working window instead of a screenshot.
- Repeating movement only while an agent works.

## Colors

Warm paper, navy ink and five thread colors. The hex values above are for light. Every pair below is light, then dark. The site always follows the system.

**Safari's Adaptive Dark Mode** (27.3) recolors pages that are light while the Mac is dark. It leaves a page alone that declares `light dark`, so every page does, in its head and in `site.css`. See [WebKit's post](https://webkit.org/blog/18541/introducing-adaptive-dark-mode/).

**The colors come from the app.** The source is `Packages/Sources/ShuttleUI/Theme/Palette.swift` in the main repository. The site copies it by hand in three places, and all three must be kept in step with it:
- `assets/css/app.css`: the window's `--a-` colors.
- `assets/css/site.css`: the colors on `:root`.
- `assets/js/core.js`: the `light` and `dark` thread lists, for the drawings.

The afternoon and thread drawings, and a few CSS rules, also contain hex values of their own. Search for the old value when a color changes. The copied colors matched the app on 2026-12-25.

### Primary
- **Navy** (`#1b3a57`, `#f5e6c8`): headings, buttons, icons and the picked choice. It turns cream in dark. Text on it is `#ffffff`, `#1b2436`.

### Secondary: the five threads
- **Thread red** (`#d9263e`, `#f04050`)
- **Thread orange** (`#f46036`, `#ff7a45`): also the current page's underline and the Claude Code column.
- **Focus ring** (`#1b3a57`, `#ffc145`): navy on light grounds, gold on dark ones and on the navy sections.
- **Thread gold** (`#f9b233`, `#ffc145`): also selected text.
- **Thread teal** (`#2a9d8f`, `#3dbfae`): also the Codex column.
- **Thread navy**: the same pair as Navy.

### Neutral
- **Page** (`#fffefa`, `#191f2c`): the plain background, and the window's.
- **Panel** (`#fbf4e6`, `#202838`): the sidebar, and the middle sections of the home page.
- **Card** (`#ffffff`, `#232c3d`): cards, menus and the message box.
- **Ink** (`#26231d`, `#f4ecdc`): text.
- **Soft ink** (`#5d564a`, `#c2bcaf`): second-rank text on the page. The window's own is `#686155`, `#b0ab9f`.
- **Line** (`#e8dcc5`, `#343e51`): thin borders and rules.
- **Link teal** (`#1b6b61`, `#6fd3c4`): links in text.

### Window states
- **Selected** (`#f9dfa3`, `#54461f`): the open session and the choice you just made.
- **Return choice** (`#f3ebda`, `#323d52`): the choice that Return picks.
- **Your message** (`#fcedc9`, `#43391f`): your bubble in the thread.
- **Code** (`#f8f3e8`, `#141924`): commands and diffs.
- **Waiting** (`#b23a0a`, `#ee8f54`), **Done** (`#2a7247`, `#5cba84`), **Removed** (`#b42318`, `#ee6c61`): status icons, times and line counts.

### Only on the website
These are not in the app's palette.
- **Cream ground** (`#fff5e2` to `#ffe9c8`, `#212f49` to `#131b2d`): behind the ribbon and at the top of the other pages, blended from top to bottom.
- **Night field** (`#1b3a57`, `#0f1624`): the afternoon and the footer. Headings on it are `#fff6e6`, text is `#d6dbe0`.
- **Gold field** (`#f9b233`, `#3b321c`): the setup steps, the keys and announcements. Headings on it are `#1b3a57`, `#ffc145`. Text is Ink.
- **Command box** (`#fff8ea`, `#1f1a0f` on gold; `#fff8ea`, `#141924` on the other pages).

### Named Rules
**The Flat Stripe Rule.** A stripe is one solid color with a hard edge. Colors never blend into each other. Only the cream ground behind them blends.

**The Same Order Rule.** The stripes always run red, orange, gold, teal, navy. When all five appear, none is left out or moved.

**The Never Only Color Rule.** A thread color never carries a meaning by itself. A word, an icon or a shape says it too.

## Typography

**Display Font:** Tilt Warp (then ui-rounded, system-ui)
**Body Font:** Figtree (then system-ui)
**Command Font:** ui-monospace (then SF Mono, Menlo, IBM Plex Mono, Consolas)
**Window Font:** the Mac's system font (then Inter)

Tilt Warp is a sign painter's face with corners like cut vinyl. It comes in one weight. Figtree is plain and easy to read. Both files are in `assets/fonts`, so nothing loads from another site. They contain Latin letters only.

### Hierarchy
- **Display** (400, 52 to 96px, line height 0.96): one per page, the `h1`. On the home page it is 11.2% of its column (32 to 72px), so each phrase keeps its own line.
- **Headline** (400, 34 to 56px, 1.02): section headings on the home page, and Keys.
- **Page headline** (400, 28 to 38px, 1.02): dates and steps on the other pages.
- **Small Tilt Warp** (400, 22 to 34px): the name in the header, the afternoon's sentence, short headings.
- **Title** (700, 19px, 1.3): small headings in Figtree. Titles are 22px in the gold field and 21px in What's new.
- **Lead** (400, 18 to 20px, 1.45): the sentence under the first headline.
- **Body** (400, 18px, 1.55; 17px on phones): text, 30 to 36em wide at most.
- **Label** (600, 15 to 17px): buttons, header links and choices.
- **Small** (400, 15px): requirements, measurements and the footer.
- **Command** (400, 14px, 1.45): commands to copy.

In the window, text uses the Mac's system font at 11.5, 12.5, 13 and 15px. Its headings use the rounded system font in bold: 12px for the sidebar's groups, 13px in panels, 13.5px for folders, 16px on cards, 18px for a panel's name and 34px for the greeting. Browsers without the rounded font show the plain one. This is on purpose: it copies a native app. It does not apply to the page.

A computer without Apple's fonts, such as one with Windows, gets Inter for SF Pro and IBM Plex Mono for SF Mono, since Apple's license doesn't allow serving its own. `size-adjust` in `site.css` brings both to the widths of `docs/images/shuttle.png`. In the window, use `--ui`, `--ui-heading` and `--mono`, never `system-ui` first: on Windows that is always Segoe UI. A Mac never loads the stand-ins.

### Named Rules
**The Sign and Page Rule.** Tilt Warp is for headings and short lines. Running text is always Figtree.

## Layout

The content is at most 1308px wide, including a side margin of 18 to 64px (`--gutter`). Colored fields, the ribbon and the afternoon run to the edges of the screen.

Most sections have two unequal columns, five parts to seven or seven to five, with 28 to 88px between them. Sections have 72 to 128px above and below. The night and gold fields have about 64 to 112px. The setup steps on the home page are three equal columns.

The header is 64px high and stays at the top. On the home page its Download button appears once the main one has scrolled away.

The page changes at these widths:
- **1079px and below:** the window's sidebar gets narrower and its right panel slides over the thread.
- **860px and below:** two columns become one, and the steps stack.
- **699px and below:** the phone layout. The header leaves out Download, body text is 17px, the window is one column and its sidebar slides in. Most controls in the window grow to 44px.

## Elevation & Depth

The page is flat. Sections are told apart by color, not by shadow. Shadows belong to the window and to things that lie on top of something else. In light they are warm brown, in dark black.

### Shadow Vocabulary
Light values. The dark ones are in `assets/css/app.css`.
- **Window** (`0 0 0 1px rgb(38 35 29 / .16), 0 24px 60px -12px rgb(60 40 0 / .34), 0 6px 16px rgb(60 40 0 / .1)`): lifts the window off the ribbon.
- **Answer card** (`0 0 0 1px #e8dcc5, 0 8px 24px rgb(60 40 0 / .1)`): a card that needs you.
- **Message box** (`0 0 0 1px #e8dcc5, 0 2px 8px rgb(60 40 0 / .06)`): at rest. With focus the line turns navy and is 1.5px wide.
- **Menu** (`0 0 0 1px #e8dcc5, 0 12px 32px rgb(60 40 0 / .18)`): the model menu.

### Motion
Movement starts fast and settles without a bounce: `cubic-bezier(.2, .8, .2, 1)`. The app's four times are used: 0.15s for small things, 0.2s for swaps, 0.32s for moves, and 0.42s for a sent message or a rearranged day. An answered card leaves in 0.2s, starting slowly.

- **On arrival** the ribbon draws itself in about 1.4 seconds. Nothing else moves because you scroll.
- **While a session works** the ribbon's thread for that project ripples, and the small weave in the window slides. When the work stops, they lie flat. A task's ring turns while the task runs.
- **When you act** a card rises, a message flies up, a brushed thread swings and comes to rest.
- **With Reduce Motion** the ribbon stands still, cards fade in 0.2s, the weave is drawn but does not move, and other changes happen at once.

### Named Rules
**The Working Thread Rule.** Movement that repeats means an agent is working. Nothing else on the site loops.

## Shapes

Corners are soft, and bigger things have rounder ones. The steps come from the app:
- **6px:** key badges in the window.
- **10px:** rows, search and code.
- **14px:** command boxes, menus, changed files and tasks.
- **20px:** the window, cards, bubbles and things to try.
- **26px:** the message box.
- **99px:** buttons, choices and other pills.

The key badges on the page are 8px. The page's stripes have cut ends, or run off the edge of the screen. The S comes from the icon: two half circles joined by straight lines. Icons are Apple's SF Symbols, written to `assets/js/symbols.js` by `scripts/export-symbols.swift`, at the app's sizes and weights.

## Components

### Buttons
Round, solid and calm.
- **Shape:** a full pill, 52px high with 26px at the sides. The small one is 40px high with 18px at the sides.
- **Main button:** navy with white text, or cream with dark text in dark mode and on the night field.
- **Hover and focus:** the five stripes slide in along the bottom edge, 5px high, in 0.32s.
- **Pressed:** slightly darker.
- **Icon button:** a 44px circle. It gets a faint tint on hover.

### Film link
A play sign in a circle, "Watch the film" and its length, beside the main button and quieter than it: no fill, a faint tint on hover. The film opens over the page on a dark ground, with the browser's own controls. Phones get the tall version.

### Announcement
A gold card on What's new, first in its day, for something bigger than a new feature. The corners are 20px, the heading is small Tilt Warp, and the five stripes close the bottom edge, 2px each. Keep it rare.

### Choices (one of a few)
A pill-shaped track with a filled pill that slides to your choice in 0.32s. Each choice is 44px high. The fill is navy, or cream on the night field. The arrow keys work. Use it for two or three short choices.

### Navigation
The brand on the left, then links and Download. Links are 44px high with a faint tint on hover. The current page has a 3px orange underline. Every link opens a page, never a part of one. The last one leaves the site, for GitHub, and is GitHub's mark at 20px instead of a word, as on Quill's site. On phones all three stay in the header.

### Command box
One command and a copy button, in a 14px box that is 52px high. Long commands break only between words. After copying, the icon becomes a tick for 1.6 seconds. On the setup page it has a thin line around it.

### Answer card
A white card with 20px corners that rises from the message box when a session needs you. It says what is asked, shows the command, and lists numbered choices. The one that Return picks is sand colored with a navy number. The one you picked turns gold as the card leaves. You can always answer with a number key.

### Message box
White, with 26px corners. The round send button turns navy when there is something to send.

### The window
A working copy of the app with made-up projects. It has the sidebar with Needs you, Working and Finished, the thread, the message box and a right panel. Copy what the app does. Don't invent parts the app doesn't have: an example is typed in a box, never offered as a button.

The page speaks inside the window only through a **hint**: a gold pill in Figtree, on the Allow button and beside the example. It goes away once used. Under the window, four things to try lead to what a visitor would miss.

### The ribbon
The five stripes at full size, in the shape of the icon's S. It comes in at the top right, turns behind the window and leaves at the left. Each stripe swings when you brush it.

### The afternoon and its Mac
Five threads on the night field, woven up to the shuttle you drag. Under them, a corner of a Mac: a menu bar, your notes, a Dock with grey tiles and Shuttle's icon, and notifications at the top right. Copy macOS for the notification and the app for its Shuttle window. Options shows when you point at a notification, and always on touch screens. Don't draw other companies' icons.

### The comparison
Bars 20px high from one baseline, in two groups. Shuttle's part is the five stripes, another app's part is brown (`#85775a`, `#8592aa`), and the agent inside either is sand (`#d9c9a8`, `#465066`). The total stands at the end of the bar. A choice switches between memory and processor, and a table holds every number. How they were measured is in `docs/notes/performance-2026-12-29.md` in the main repository.

### Two agents, two threads
The comparison is a list with one stripe per agent: orange for Claude Code, teal for Codex. A ring marks what works. A stripe that ends early means the agent doesn't have it. Screen readers get Yes or No.

### Stripe edge
On the other pages, the five stripes close the cream top as a 25px band, 5px each.

### Images
The site ships one image file: the app icon as the browser tab's icon (`assets/img/favicon.png`), copied from `Shuttle/Assets.xcassets`. Everything else is drawn in code, apart from the SF Symbols, which ship as paths.

## Do's and Don'ts

### Do:
- **Do** change a copied color in the app's `Palette.swift` first, then in `app.css`, `site.css` and `core.js`.
- **Do** set both the light and the dark value of every color.
- **Do** keep the page's sizes and the window's sizes apart.
- **Do** use the four times (0.15, 0.2, 0.32 and 0.42s) for anything that answers the visitor.
- **Do** give every movement a still version for Reduce Motion.
- **Do** say in words what a color shows.
- **Do** keep page controls at least 40px high, and 44px on phones where they fit.

### Don't:
- **Don't** blend the stripes into each other or change their order.
- **Don't** loop any movement unless an agent is working.
- **Don't** tie movement to the scroll position, or make sections fade in as you scroll.
- **Don't** put a screenshot where the working window can stand.
- **Don't** set running text in Tilt Warp, or page headings in a system font. The window keeps the system font because the app does.
- **Don't** describe features with a row of cards that all look the same.
- **Don't** load fonts, scripts or images from other sites.
