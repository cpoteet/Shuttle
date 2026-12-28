# Shuttle website: visual direction

2026-12-25. Start of stage 3. The look is given: Chris asked for the design and feel of the app. This is how it becomes a website.

## Direction contract

- **THESIS:** The page is a loom. Each of the icon's five threads is a project in a working copy of the app, so what you do in the window happens to the threads. It refuses the category's page: "run more agents", a screenshot, a row of feature cards.
- **OWN-WORLD:** Five flat stripes (red, orange, gold, teal, navy) at the scale of a painted wall, on the icon's cream or, in dark, its navy. Tilt Warp, a sign painter's face with cut-vinyl corners, for headings; Figtree to read. The app's own cards, pills and threads as the only components.
- **STORY:** Something is waiting for you. Answer it. Learn why this exists and what it saves your Mac. See how long things wait on an ordinary afternoon. Learn that it runs what you already have. Set it up.
- **FIRST VIEWPORT:** Headline in two lines at the left, one sentence, Download with its requirements beside it. The ribbon enters at the top right, turns behind the live window, and leaves at the left edge. The window is 1180 wide and shows "Needs you" and the waiting card.
- **FORM:** One continuous loom, derived from the product's name. The concept roll was skipped. Impeccable won't roll before Chris answers whether to share usage data, he was away, and the answer isn't mine to give. So the structure was derived by hand, from the app and the market reading.
- **FINISH:** "unreviewed and undocumented is unfinished; this build ends with the finish review, the verdict, DESIGN.md, and every shipping raster carrying its provenance"

## References on Mobbin

| Reference | What it does | What I took | What I left |
|---|---|---|---|
| [Stripe, hero](https://mobbin.com/sites/sections/fc905901-fe5f-4813-bc2a-112fd8de0c21) | A ribbon carries the identity and runs off the page | The ribbon as the picture, cropped by the edges | The gradients. Shuttle's stripes are flat |
| [heyclicky, hero](https://mobbin.com/sites/sections/094777f8-c8ee-470a-a7e3-00914f5aec3e) | "download for mac", with the macOS version right under it | Requirements beside the button | The scattered desktop |
| [Cursor, agent section](https://mobbin.com/sites/sections/bf56c498-7523-420b-a056-934a928c1d46) | The product shot leads with "In progress" and "Ready for review" | The session list tells the story | A still picture |
| [hilos, download](https://mobbin.com/sites/sections/b01fcb69-642b-42c6-97f8-7e5d8530c390) | The download area is one solid field of color | The gold setup field | The cards |
| [Overmind, footer](https://mobbin.com/sites/sections/58672ff3-1506-487c-bb14-31bbbb7083cd) | The page ends in a woven-looking pattern | Ending in a material, not a link list | The pixel style |
| [MANA, 404](https://mobbin.com/sites/sections/1bdcc550-68a0-4c2b-b010-473839dbf7bc) | A small game for a key press | One key does something right away | The mascot |

## Motion

The app has a rule: movement that repeats means an agent is working, and nothing else. The site keeps it.

- **One entrance.** The ribbon draws itself, as it does in the app. Nothing else animates in, and nothing follows the scroll position.
- **Weaving** happens only while a session in the demo works.
- **Everything else answers you:** a card rises, a message flies, a string you brush swings and settles, a day rearranges itself.
- The app's timings: 0.15, 0.2, 0.32 and 0.42 seconds, starting fast and settling without a bounce.
- With Reduce Motion the ribbon stands still, cards fade, and the weave is drawn but doesn't move.

## Risks I'm taking on purpose

- Cream with a soft headline face is what every AI-made page looks like this year. Here cream is the icon's own ground, so it stays, and the stripes, a navy field and a gold field have to do the talking.
- Rebuilding the app in a page means keeping two things in step. The replica covers one window and seven behaviors, and nothing else.

## What the critiques changed

Fable looked at the finished build without knowing what I thought of it.

| It said | What happened |
|---|---|
| The live window reads as a screenshot | "This window works. Press 1 to answer." sits in the open space inside the S, and 1 works right away. The waiting card moved above the fold |
| The best sentence is below the fold of its own section | "At 2:40, four sessions need you" stands above the chart, and the chart fits one screen |
| The phone chart traps the scroll | On touch only the shuttle drags; a swipe scrolls, a tap moves the shuttle |
| The phone never shows the claim | "Needs you" stands at the top of the window there |
| The middle is white paper | It has the app's sidebar cream, with navy headings |
| Gold ignores dark mode | In dark it is the app's own dark gold |
| Five rows of Yes, Yes | Two threads run down the list, and Codex's stops where it has nothing |
| Nothing says you are weaving | A swatch appears in the header with the first thing you do, and grows |

**Not taken**
- *One line for the headline at 1440.* It would squeeze the ribbon into 300 points of height and make it an ornament.
- *Cut the 167 threads.* They stay, because brushing them is fun and the number is real, but the heading now says the plain fact: "0.6% of one core".

Impeccable's finish reviewer added: a cloth made of thread, not squares; a window that fits shorter screens; a Setup page that only says "your download would start now" when you clicked Download; no colliding labels on tablets.

Its motion reviewer read the frames and the code:

| It found | Now |
|---|---|
| An answered card made the thread jump and hid the reply to your click | The card gives its space back at once and the thread glides |
| The sidebar's weave restarted with every update | All weaves run in step |
| A sent message appeared above the box | It lifts off where you typed it and lands where it stays |
| The cloth's shuttle laid no thread | Cloth appears behind it, from the side it came from |
| Reduce Motion cut cards instead of fading them | A short fade |
| The day took 0.7 seconds to rearrange | 0.42, like everything else |

My own finds: Safari's engine cut slits into the ribbon's bends (now drawn as curves), the panel re-wrapped the thread on every frame (now it wraps once, as in the app), weaving took 15% of the main thread (now about 8%, and next to nothing when out of view), and two buttons had no name on phones.

## Chris's first critique

"Your examples treat it more like a chatbot and less like a coding agent." He was right. The work was folded into one grey line, the replies were polite prose, and one session was about buying a router.

- The sessions are repos with real coding work: a race condition, a rate limiter, an async port, a slow test suite, a time zone bug.
- The first thing waiting is an edit. You approve it by reading its diff, not a sentence about it.
- Files read, searches, edits and commands show as rows with what they printed, and appear one by one while the agent works.
- "Hand it a task" runs a whole example: search, read, edit, test, diff.
- The afternoon names what each session was stuck on: `git push`, `docker compose up`.

`assets/js/demo.js` holds all of it, so the examples can change without touching the window.

## What Chris changed on December 26

This replaces what the sections above say about the cloth, the sound, the hint in the ribbon and the 167 threads.

| He said | Now |
|---|---|
| Why I made this is buried | "I wanted something in between" comes right after the opening, in his voice, with a measured comparison |
| I don't understand the weaving | The cloth, its swatch in the header and the recording behind it are gone. A thread means a session, and nothing else |
| Why is there a mute icon? | The sound is gone. The ribbon still swings when brushed |
| "Press 1" points at something below the fold | The hint is on the Allow button. The number keys work only while the choices are in view |
| Nobody sees the Activity panel | It opens with either working session where there is room, until the visitor closes it. "Watch tests run" leads there |
| Shuttle doesn't suggest prompts | The example is typed in the message box, and in the side chat, as a user would |

## What changed on December 28

Chris liked how the afternoon looked but doubted that it helped anyone new. It argued that waiting is bad, which its
visitors know, and its list repeated the opening. The threads stay. Under them there is now a corner of a Mac, where you
write release notes while the agents work:

- A session that stops sends a notification. A short command is answered there, and an edit opens Shuttle.
- Ignoring them stalls all five sessions, which replaces the switch between a late and a prompt day.
- Notifications look and behave as macOS 27.3 showed them, with Allow and Deny under Options. One difference: they stay
  on screen until answered.

## Icons

Every icon on the site is one of Apple's SF Symbols, inside the window at the app's own sizes and weights. `swift scripts/export-symbols.swift` writes them to `assets/js/symbols.js` and needs poppler (`brew install poppler`). The method comes from Quill: SwiftUI draws each symbol into a PDF, where it stays vector, and what lies behind another shape is cut away as geometry. The S marks, the weaves and the dashed circle of a step that hasn't started are Shuttle's own drawings, as in the app.

**Before publishing:** Chris will settle whether Apple's license covers this (2026-12-25). It allows the symbols in mock-ups of Mac software, which the window is. The site's own buttons (copy, the "Go on, it works" circles) are the harder case; they stand together under "The site's own buttons" in the script.
