# Shuttle: a warmer, livelier look (Gold)

Date: 2026-12-24
Status: approved by Chris 2026-12-24 (after one builder check)
Mockup: https://claude.ai/artifact/GqHpA5pXVGBFg544iRxXms (the "Gold" look). Where it and this document differ, this document counts.
Builds on: `2026-12-19-shuttle-design.md`, `2026-12-23-status-area-design.md`

## Intent

Shuttle works well but feels cold: grey surfaces, one cool blue, thin boxes, and almost everything appears or vanishes in a single frame. Chris wants it to feel live and inviting. Claude Duet showed the kind of polish he means; it is an inspiration, not something to copy.

The warmth comes from Shuttle's own icon, five retro threads (red, orange, gold, teal, navy) on cream. Today none of it is seen inside the app.

## Goals

1. The window looks like it belongs to the icon, in light and in dark.
2. The things Chris does most (sending, opening a panel, switching sessions, answering a card) move from one state to the next instead of cutting.
3. Movement that repeats means an agent is working, and nothing else.
4. Shuttle stays as fast as it is now.

## Non-goals

- Changing what any screen, card, menu or key does.
- A theme picker. There is one look, in light and dark. (Choosing between those two came later:
  `2026-12-27-settings-redesign-design.md`.)
- Duet's colors, fonts, mascot or launch animation; bubbles around replies.
- The ⌘K switcher from the earlier mockups. It is a feature of its own.

## Anti-goals: it fails, even if it works, if...

- Motion makes Chris wait. No click, key or message ever waits for an animation to end.
- Scrolling or streaming in a long thread gets worse.
- The sidebar loses its keyboard movement, its VoiceOver behavior or its drag and drop.
- It looks busy. Color marks what is Chris's or what is active; the rest stays quiet.

## Color

| Role | Light | Dark |
|---|---|---|
| Window | `#FFFEFA` | `#191F2C` |
| Sidebar and right panel | `#FBF4E6` | `#202838` |
| Card, menu, message box | `#FFFFFF` | `#232C3D` |
| Text | `#26231D` | `#F4ECDC` |
| Secondary text | `#686155` | `#B0AB9F` |
| Lines | `#E8DCC5` | `#343E51` |
| Selected row, picked answer | `#F9DFA3` | `#54461F` |
| Return's choice on a card | `#F3EBDA` | `#323D52` |
| Chris's messages | `#FCEDC9` | `#43391F` |
| Accent (Send, main button, usage bars) | `#1B3A57` navy | `#F5E6C8` cream |
| On the accent | `#FFFFFF` | `#1B2436` |

| Thread | Light | Dark |
|---|---|---|
| Red, orange, gold | `#D9263E`, `#F46036`, `#F9B233` | `#F04050`, `#FF7A45`, `#FFC145` |
| Teal, navy | `#2A9D8F`, `#1B3A57` | `#3DBFAE`, `#F5E6C8` (cream) |

**The large surfaces are cream, with gold for the open session, the picked answer and Chris's messages.** On 2026-12-24 Chris also tried them in gold (`#FDEBBE` on a white window, a gold accent in dark) and went back: "the gold is a bit much", cream "felt much more refined".

These are starting values. The other colors in `ActivityPalette` (greys, hover fills, the blue task chip, code backgrounds) get warm equivalents. `PaletteTests` stays the judge: its limits don't change, its table gains the new surfaces, and a color that fails is adjusted.

- **Status colors keep their meaning.** Orange still means waiting or near a limit, red an error, green finished. So usage bars are navy, not thread colors as in the mockup.
- **Thread colors are never the only sign of anything.** Orange and gold are too faint on cream for that (2.9:1 and 1.7:1), so a folder's mark always stands beside its name.
- **Text on a selected row uses the main text color**, its time included: secondary text reaches only 4.0:1 there in dark.
- **The accent is light in dark mode**, so whatever sits on it needs the "on the accent" color. White is written out today in the Tasks count and the Fast switch's knob.
- **Links are teal**, `#1B6B61` in light and `#6FD3C4` in dark, and so are skill names and commands: Chris found the old blue out of place on 2026-12-24. In code, the blues became navy and teal. Settings, sheets and alerts stay standard.
- **Words in the sidebar** have a color only when something needs Chris. "Working", "Finished" and "Clear" are secondary text, and a row that just changed lights up in gold.
- **System controls** (switches, standard buttons, text selection) take their color from the app's `AccentColor`, today the same blue as the palette's accent. It becomes navy `#1B3A57` in light and `#44739C` in dark, since cream would make a switched-on switch look off. The palette gets an entry for it, and the test that ties the two together checks that entry. A Mac set to an accent of its own keeps it.

## Shape and type

- Corners come from one short scale: 6 (small chips, inline code), 10 (rows, chips), 14 (blocks inside a card), 20 (cards, bubbles, the working pill), and a pill for buttons and the one-line message box, whose corners stay 26 as it grows.
- Text sizes shrink to a short scale too: 11.5, 12.5, 13, 15 and the greeting's 28, with 13 for code. Headings inside replies keep their 21, 18 and 16. An odd size stays only where the layout needs it. The sidebar's measures stay.
- SF Rounded, part of macOS, for the greeting, folder names, panel headings and card titles. Everything Chris reads at length stays in the normal system font. The window's title stays the system's.
- Finished work ("Worked 2m · 6 commands · Edited 2 files") loses its box and reads as quiet text with a chevron. Words, counts and the density setting stay the same.
- The line under the title goes. Thread text fades out below the title and never shows behind it.

## Folders get a thread

Each folder has one of the five colors as a small thread mark before its name.

- A new folder takes the color used least. Existing folders get theirs from the current order, once. The color is saved with the folder, so reordering doesn't change it. "No folder" is always navy (cream in dark).
- An older Shuttle must still be able to read the saved file.
- The mark takes the chevron's column. The chevron moves after the name: always there on a closed folder, on hover for an open one.
- Choosing a folder's color by hand is not included.

## Motion

One small set of timings in one place, used everywhere:

| Name | Time | For |
|---|---|---|
| Quick | 0.15 s | Hover, press, small fades |
| Swap | 0.2 s | One thing replacing another |
| Move | 0.32 s | Panels, cards, the pill's width |
| Send | 0.42 s | The message and the message box |

Moves start fast and settle gently, without bouncing.

Rules for all of it:

- **Lay out once, then move the picture.** The app settles on the final layout in one pass, and the animation shifts what is drawn. Text never wraps again on every frame.
- **Only live events move.** Opening a session, loading history or restoring the window shows everything in place.
- **An interruption goes on from where things are** (a panel closed while it opens). Nothing queues up.
- **Following the thread keeps its rules.** A reader at the end stays there; one who scrolled up isn't moved.
- **Reduce Motion** turns moves off and leaves short fades.

What moves:

1. **Sending.** The text lifts out of the message box and becomes the bubble. A message with attachments, or taller than about six lines, fades up in place. Commands Shuttle handles itself don't fly.
2. **Panels.** Activity, Side chat and task details slide in from the right and the thread moves over with them. Over a narrow thread the panel slides across it and the text stays put.
3. **Switching sessions.** The row lights up at once. When the new thread is ready it fades in over the old one. The fade adds no wait, two live threads are never laid out for it, and today's rule for a slow load (old thread hidden after 150 ms) stays.
4. **Send and Stop** cross-fade in place.
5. **Rows** (finished work, tools, thinking) open and close with the shared timing.

## The weaving threads

While an agent works, five thin threads weave in a small pill that names the current step, with the elapsed time beside it. They replace the pulsing dot.

The pill is a new look for what the thread already shows, not a new kind of row. Every work row that is still running is a pill, and so is the "Working" line at the end of the thread, which has no steps to open. How rows are built, and what each density shows, stays the same: in Full and Answers only, the line at the end is the only pill.

- The pill widens to fit each new step. A step stays at least 0.6 s, so fast tools don't flicker.
- Clicking a work row's pill opens its steps, as today.
- When the agent waits for Chris, the threads lie flat and the pill says "Waiting for you". When a work row ends, its pill becomes the quiet finished line.
- In the sidebar, a working session shows two woven threads in place of the spinner. A session that waits keeps today's shield or question mark, since those say what it needs.
- The Activity panel keeps its ring for tasks and steps, in the new colors. With nothing running it says "Nothing running right now." (Five still threads stood there at first; Chris on 2026-12-25: "I don't understand why we just have the threads there when it doesn't do anything".)
- They run as Core Animation layers through `LoopingLayerView`, like the pulse and the spinner now. With Reduce Motion they are drawn woven but still, so working and waiting still look different.

## Cards

Approvals, questions and plans rise out of the message box and sink back when answered, for both agents.

- Same choices, keys, tabs, notes and "Other" field as today. Only the look and the entrance change: larger corners, a small colored symbol by the title, the picked answer in gold, Return's choice in a pale row with a filled key badge. (It was a filled navy row at first; Chris on 2026-12-25: "I definitely want paler not the navy".)
- A question with several parts slides sideways between them, with "1 of 2" beside the title.
- A plan starts open at today's height limit, so Chris sees what he approves, and can be folded to its title. (The mockup starts it folded.)
- A card can be clicked from the moment it appears; the animation never delays it. Keys keep today's guard: for the first 300 ms they don't reach a new card, so a Return meant for the message box can't approve something.
- The next waiting card replaces the one before it without a trip down and up.

## A new session

- The greeting stays "What should we do in Shuttle?" ("What do you want to work on?" without a folder), larger and rounded, with the folder's path and "Change folder" under it.
- The message box sits in the middle of the window, under the greeting. On send it glides to the bottom while the message flies up. Menus and the slash list work the same in both places.
- **The ribbon:** the icon's S crosses the window above the greeting. It draws itself on the first new session after Shuttle opens and runs out when a message is sent. Later new sessions show a small, still S instead, and a click on it plays the ribbon. It counts as played only when it drew to its end where Chris could see it.
- When the space is too low or narrow for all of it, the ribbon goes first, then the S.
- **When the right panel lies over the thread**, as it always does in a 900-wide window, the message box sits at the bottom, where it is today, and the panel never covers it. The greeting takes the space left free and goes below 260 pt, as now. Opening or closing the panel, or resizing past that point, glides the box between the two places.
- If a message fails to send, the box stays at the bottom with the error, as now.

## Approaches

1. **One pass over the whole window, in steps (chosen).** Color, shape and motion share one set of values, so it feels like one app. Each step can be tried on its own.
2. **Motion only.** Quicker, but the window would stay cold, which is what Chris feels most.
3. **A redesign of the layout.** Shuttle's layout already does its job; the feel is what is missing.

Chris preferred Gold over Teal (cooler) and By folder (the whole accent follows the project), without being certain. That is why every color stays in the palette file: changing his mind later costs little.

## Order of work

Each step ends in a Shuttle Dev build that Chris can use and stop at.

0. **A baseline to measure against.** The driver used on December 22 isn't in the repository and only its results are left, so a new one is written, kept under `scripts/` this time, and run on the app as it is now.
1. **Try the sidebar first.** Its background and selected row are drawn by macOS today. A short trial has to show cream and gold there with arrow keys, VoiceOver, drag and drop and the inactive window intact. If either can't be replaced safely, stop and show Chris the choices, since the other surfaces depend on it. The right panel always matches the sidebar, whatever that turns out to be.
2. Color, shape, type, the title fade and the folder marks.
3. The shared timings, then panels, switching, Send/Stop and rows.
4. The weaving threads and the pill.
5. Cards.
6. The new session, the ribbon and the send animation.

## What it must not cost

Measured the way `docs/notes/performance-2026-12-22.md` describes, with the driver from step 0, on the same Mac: once before step 1, then after steps 3, 4, 5 and 6. The new baseline also times opening a panel and sending, which the old one didn't.

- Scrolling a long thread, streaming into one, and idle: no more than 5% more processor work than before.
- An agent working with nothing to show: Shuttle stays under 1% of a core, and WindowServer no higher than today's pulse and spinners.
- Opening a panel or sending in a thread of 200 rows holds the main thread no longer than today's jump does.

A step that misses gets fixed or simplified before the next one starts. Fading in words as they stream, which the mockup does, is left out for this reason.

## Other documents this changes

- `2026-12-19-shuttle-design.md`: "one blue accent", "hairline borders, no gradients" and the ring spinner give way to this. One light and one dark look stays.
- `implementation-notes.md`: "Colors", "Right panel background", "Animations that run while an agent works", "Main window" and "Switching sessions" are updated with the step that changes them.
- `scripts/check-clis.sh` needs nothing: no new part of either CLI is used.

## Left to the builder

- How each move is made, as long as the rules above hold.
- Whether a card's own drawing or the thread is what moves when it rises.
- Exact warm values for the colors not listed, line widths and speed of the weave, symbols for the cards.
- Splitting the steps into plans.

## Done when

- `PaletteTests` passes in light and dark with the new surfaces. Tests cover a folder's color (assigned, saved, kept when reordered, an older file), the pill's label timing, which messages fly, and when the ribbon shows.
- The existing tests for following the thread, approval keys and the sidebar pass without being loosened.
- In Shuttle Dev, with Claude and with Codex, in light, dark and Reduce Motion: a new session, a send, a send while an agent works, an approval, a question with two parts, a plan, a session switch during a reply, and the panel in a wide and a narrow window each behave as described.
- The measurements above hold.
