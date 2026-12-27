# Shuttle promo: "Four of them are waiting"

Date: 2026-12-25
Status: built 2026-12-25, after Chris's "just run with it. I want lots of personality and a cool soundtrack". After
watching it: "The more I watch it, the more I like it".
Updated 2026-12-27: the middle now shows how to move between sessions, and the ending says where to download.

## Intent

A video of under 50 seconds for social media that makes people who run several coding agents want Shuttle. It has to work
without sound, and be better with it. Rivals sell more agents at once; this shows what that costs and who fixes it.

## The idea

The icon's five threads are five agents, and they are characters: two eyes each. They weave while they work. One by one
they stop and look at you, because they need an answer, and nobody notices. Shuttle appears, one keypress answers each,
and they run on.

**The soundtrack tells the same story.** Each thread is an instrument in one band. When a thread stops, its part drops
out. When you answer it, the part comes back. Red is the drums, orange the bass, gold the clavinet, teal the electric
piano. Navy never stops: it is the loom's tick, and for an hour it's all that is left.

## Storyboard

112 beats a minute, 88 beats, 47.1 seconds. `promo/timeline.mjs` holds every time.

| Beats | Picture | Words |
|---|---|---|
| 0–8 | Five threads race along | Five coding agents. All working. |
| 8–20 | Four stop, one after another, look at you and say what they want | One needs you. Two, three, four need you. |
| 20–28 | Night. A clock runs from 2:40 to 3:52. One asks again, one sleeps, navy whistles | You were in another tab. |
| 28–32 | Shuttle rises, and the four look over its edge at "Needs you 4" | Now you know. |
| 32–43 | The pointer clicks a waiting session in the sidebar. Its card opens, 1 allows the edit, and the session drops to Working | Click a thread. Read it. Allow it. Back to work. |
| 43–50 | The next one, quicker: a question | Pick one. |
| 50–62 | A force push. Tab, then the key shows each letter of "It's Friday." and Return sends it | Or say no. And why. |
| 62–69 | The last one. Needs you is gone and five are working | Last one. Nobody's waiting. |
| 69–76 | The whole window, all five running around it | Claude Code and Codex. One window. |
| 76–88 | The threads draw the S, and it winks | Shuttle. Don't lose the thread. Download today, shuttle.siolon.com |

## Decisions

- **The window is the real app**, built from this repository with staged agents, not the website's copy. The staged
  build is a copy under `build/promo` with its own bundle id, so Shuttle, Shuttle Dev and their data stay out of it.
- **The threads, words and end card are drawn frame by frame in a browser**, so every cut lands on its beat.
- **The music is written for this and synthesized from code.** Nothing is licensed or sampled.
- **Two shapes:** 1080 × 1350 for phone feeds and 1920 × 1080.
- **The sidebar is in the picture for every answer.** Chris missed how to move between sessions in the first version,
  which cut from card to card. The first round is slow and teaches it, so the others can be quicker.
- **The key on screen is always the key being pressed.** The first version showed Return while the note was typed.
- **The end card says "Download today" and shuttle.siolon.com** (Chris, 2026-12-27). Post it only once the site is up
  and the download works.
- Never said: free, open source, user counts, or anything the content strategy rules out.

## Approaches

1. **Threads as characters, then the real app (chosen).** The problem is clear in five seconds and only Shuttle could
   make it.
2. **One close-up take of the app.** Simplest, but someone scrolling past wouldn't see the problem.
3. **"Built in a week by the agents it runs."** A good second post. It is about Chris more than about Shuttle.
