# Shuttle website: wireframe

2026-12-25. Stage 2 of 3. The wireframe is one responsive page: `wireframe/home.html`. `wireframe/index.html` shows it at 1440, 834 and 390 wide.

## Navigation

```
S Shuttle                                   What's new   Setup   [ Download ]
```

- Two links and one button. Every link opens a page, so the underline for the current page always means the same thing. Parts of the home page get no link: the first is one scroll away, and the logo leads back to it.
- "What's new" and "Setup" are there for current users, who should never need to read the home page.
- The header stays at the top. Its Download button appears once the opening's own button has left the screen, so there is only one big button in view.
- On a phone the two links stay in the header, without a menu. With enlarged text they move to a second row.
- "Watch the film" stands beside the opening's Download button and opens the film over the page. Nothing of it loads before that.
- The footer repeats the three links, the license, and that Shuttle is independent of Anthropic and OpenAI.

## Home, in reading order

| Part | Size | What leads | Interaction |
|---|---|---|---|
| Opening | 1.2 screens | Headline, then the live window | The whole window works. Four small tasks under it suggest where to start |
| Something in between | 1 screen | The reason, then the comparison | Switch between memory and processor. Open all the numbers |
| Go work on something else (was: An afternoon with five sessions) | 1.3 screens, dark | The five threads across the width, and a corner of a Mac under them | Drag the shuttle, or use the arrow keys. Answer from the notification, or in Shuttle |
| It runs what you already have | Medium, quiet | Short statements | None |
| Claude Code and Codex, same window | Medium | A comparison table | None. It should read fast |
| Three steps, not for you if | Medium, colored | Commands | Copy; choose which agent |

The grey page was drawn before the second opinion on the strategy, which moved trust up and performance down. The table above is the order on the site since 2026-12-26, when Chris moved the reason for Shuttle up and dropped the cloth.

**Hierarchy.** Three parts are large: the opening, the reason with its comparison, the afternoon. The rest is smaller and quieter, so the page has a rhythm. The grey bands in the wireframe alternate evenly, which would be dull in color. The prototype groups them instead: a light opening and reason, one dark block, one light stretch, one colored end.

**First screen at 1440 by 900.** Headline, one sentence, button, requirements, and the top half of the window with "Needs you" and the start of the waiting card. Someone who never scrolls still sees what it is and that something is waiting.

## Across widths

| | Desktop, 1080 and up | Tablet, 700 to 1080 | Phone, under 700 |
|---|---|---|---|
| Live window | Sidebar, thread, Activity on request | Sidebar and thread. Activity slides over | One column. A strip at the top says what needs you and opens the list. The waiting card is in view without scrolling |
| Afternoon | Time runs left to right | Same | The same since December 28, so that the Mac fits right under the threads |
| Comparison | Table beside its heading | Same | Heading, then the same three-column table |
| Steps | Three across | Three across | One below the other |
| Main button | Download for Mac | Same | **Send to my Mac**: opens the share sheet, or copies the link |

**Touch.** Targets are at least 44 points. Nothing depends on hover. Number keys on the cards become buttons.

**The page works without scripts** for reading: text, table, steps and links are plain HTML. The window falls back to a still view.

## The two other pages

- **What's new:** newest first, grouped by day, with a filter for Claude Code or Codex. Each entry says what changed for you, in one or two sentences.
- **Setup:** Install, sign in, open. Then keys, a few answers under "Good to know", updating a CLI, and removing Shuttle.

## What looking at it settled

1. On the phone, the list pushed the waiting card out of view. The list became a strip.
2. The window goes below the headline, at full width. Beside it, there would be about 700 points left, too few for a sidebar and a thread you can read.
3. The day chart was a row of three numbers at first. It now also shows the sidebar as it would look at that moment, since that is the feature.
