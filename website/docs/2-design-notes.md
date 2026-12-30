# Design notes

Why the website is the way it is. What it says is in the [content strategy](1-content-strategy.md), and how it looks and moves is in [DESIGN.md](../DESIGN.md). Condensed on 2026-12-28 from the wireframe, direction and process notes.

## The idea

Shuttle is named after the part of a loom that carries thread. Sessions are threads, and the icon is five of them. So the page is a loom: each of the five threads is a project in a working copy of the app, and what you do in the window happens to the threads.

The metaphor has to do a job. A thread that moves only while an agent works tells you something, and so does one that goes flat while nobody answers. Where it was only decoration, visitors had to ask what it meant, and it went.

## Decisions worth remembering

| Decision | Why | What it costs |
|---|---|---|
| Open with lightness, then waiting, never with scale | Lightness is why Shuttle exists, and waiting is what rivals don't say | People looking for twenty parallel agents will leave. That is fine |
| Rebuild the window in the page | Trying beats reading | Two versions of the interface to keep in step. The copy covers one window and little else |
| "Claude Code and Codex, without the weight." | It says what Shuttle is and why, and the numbers back it up | The waiting moves to the line under it. "Don't lose the thread." is left to the end of the film |
| Say who it's wrong for | It earns trust and saves bad downloads | A few clicks |
| Say where Terminal beats Shuttle | A comparison that only flatters isn't believed | A less impressive chart |
| Three pages, no more | Each extra page needs upkeep | No comparison pages for search engines to find |
| Cream, although many pages use it | It is the icon's own ground | The stripes, the navy field and the gold field have to do the talking |

## The examples in the window

`assets/js/demo.js` holds all of them, so they can change without touching the window.

- **Real coding work.** The first version treated agents like a chatbot: polite prose, work folded into one line, a session about buying a router. Now the sessions are repos with a race condition, a rate limiter, an async port, a slow test suite and a time zone bug.
- **The first thing waiting is an edit.** You approve it by reading its diff, not a sentence about it.
- **The work shows.** Files read, searches, edits and commands appear one by one, with what they printed.
- **What it shows is what the app does.** Search finds words in the example sessions and opens the message. Run is on a command that works anywhere, since that session has no folder.
- **Nothing the app doesn't have.** Shuttle has no suggested prompts, so the example is typed in the message box, as a user would.

## Tried and dropped

| What | Why it went |
|---|---|
| A cloth woven from what you did on the page, with a swatch in the header | Nobody understood it. A thread means a session, and nothing else |
| Sound when you brush a thread | It put a mute button on the page that raised a question |
| A "Press 1" hint in the ribbon | It pointed at something below the fold. The hint is on the Allow button now |
| 167 threads for the performance numbers | The comparison with the other apps says it better |
| A switch between a late and a prompt day | It argued that waiting is bad, which visitors know. Now you answer the notifications, or ignore them and see the sessions stall |
| Dragging on the whole afternoon chart on phones | It trapped the scroll. Only the shuttle drags |
| A one-line headline on wide screens | It would squeeze the ribbon into an ornament |

## Header and first screen

- Every link in the header opens a page, never a part of one, so the underline for the current page always means the same thing.
- Download appears in the header once the opening's own button has scrolled away, so only one big button is in view.
- The window stands below the headline at full width. Beside it there would be about 700 points left, too few for a sidebar and a thread you can read.
- Someone who never scrolls should still see what Shuttle is and that something is waiting.
- The page can be read without scripts: text, table, steps and links are plain HTML.

## Across widths

| | Desktop, 1080 and up | Tablet, 700 to 1080 | Phone, under 700 |
|---|---|---|---|
| Live window | Sidebar, thread, Activity where there is room | Sidebar and thread. Activity slides over | One column. "Needs you" stands at the top and opens the list, so the waiting card stays in view |
| Afternoon | Time runs left to right | Same | Same, so that the Mac fits right under the threads |
| Steps | Three across | Three across | One below the other |

Nothing depends on hover.

## What to check after a change

- **Use it like an impatient visitor.** Checks that follow the intended path passed while Escape in the search field was turning down an edit.
- **Compare the window with the real app,** not with memory.
- **Look in Safari too.** It once cut slits into the ribbon's bends, which are now drawn as curves.
- **Watch the cost of weaving.** It took 15% of the main thread before it took 8%, and it takes next to nothing out of view.

Not tested yet: a real phone. On short screens the Allow button can sit below the fold, and the number keys wait until it is in view.
