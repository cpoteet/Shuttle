# Performance, December 29, 2026

The pass before the public release, and the measurements behind "Something in between" on the website. "Before" is commit
`5eb696b`. All of it on an M5 with 16 GB and macOS 27.3, on power, with nobody at the Mac.

## Before and after

`scripts/perf.sh run`, medians of three runs, the two builds taking turns (`implementation-notes.md`, "Measuring").
`minstr` is million instructions, a long frame one over 16.7 ms.

| Scene | minstr before | now | | Also |
|---|---|---|---|---|
| Reply streaming into a new session (`stream_new`) | 3,770 | 3,079 | -18% | CPU 17.0% to 12.7% |
| Reply streaming into 200 rows (`stream_200`) | 19,638 | 11,354 | -42% | CPU 31.5% to 26.6% |
| Sending into 200 rows (`send_200`) | 14,992 | 8,755 | -42% | |
| Scrolling 200 rows (`scroll_200`) | 117,730 | 85,894 | -27% | long frames in 10 s: 100 to 24 |
| A new session's first message (`start_send`) | 1,138 | 1,061 | -7% | |
| Idle, waiting on a tool (`idle`, `working`) | 2, 42 | 3, 42 | same | CPU 0.03%, 0.5% |
| Panel beside 200 rows (`panel_200`) | 37,630 | 40,109 | +7% | |
| Switching to and from 200 rows (`switch`) | 43,335 | 45,668 | +5% | longest hold 385 to 404 ms |

**The longest hold of `stream_200` looks worse and isn't.** `main_max_ms` was 105 before and 277 now in that run. Six more of
each gave either 85 to 103 or 228 to 276 with both builds, the high ones 2 times in 6 before and 4 in 6 now: frames of the
send that follow each other without a pause count as one. Copies of both that asked the main thread for an answer again
and again, five runs each, waited 78 ms at the longest before and 70 now (medians), with 34 waits over 17 ms before and 31
now, and 14 and 17 over 50 ms.

Everything Shuttle starts, over the first 14 s after opening it, medians of three:

| | Before | Now |
|---|---|---|
| Processor time | 3.8 s | 2.0 s |
| Memory at the end | 234 MB | 185 MB |

## What was changed

1. **Following a reply** moves AppKit's clip view instead of SwiftUI's scroll position, whose every change built the thread
   again (`Following the thread`).
2. **Rows far out of view** are no longer asked whether the pointer is over them (`Rows out of reach`). It was 42% of
   scrolling. The panel and switching pay a little for it, and 200 rows take 7 MB more.
3. **Plan usage.** Each reading made Claude Code go through a week of transcripts, after every reply and at every open:
   1.5 s of processor time here, now 0.02 s (`Plan usage from the CLI`).
4. **Codex's helper server** ran for a minute after each listing, beside Claude's sessions too. Now it is 5 s, about 40 MB
   less while an agent works (`Codex engine`).
5. **The desktop app's session records** (354 MB) are read again at a launch only where they changed (`Session records of
   the desktop app`).
6. **The sidebar.** A listing that finds nothing new no longer rebuilds the open thread, subagents' own files no longer
   start one, and the window's title has a view of its own (`Refreshing the sidebar`).
7. **Smaller things.** Threads nobody looks at are let go of after the idle check; `catalog.json` is written off the main
   thread and `workspace.json` only when it changed; `--version` runs once per CLI at a launch; subagent transcripts are
   searched several times faster; Codex leaves out the notifications Shuttle never reads, and its lines are parsed without
   failed attempts.

Tried and left out: holding the end of the thread with a bottom anchor (a taller message box left the thread short), and
chunks of finished paragraphs (5%). Not done: Codex's `useStateDbOnly`, which could miss threads Codex hasn't indexed, and
reading the catalog from the start page's own `claude` at a launch, which saves about 0.2 s of processor time.

## Beside the other apps

The same task and method as on December 26 (`performance-comparison-2026-12-26.md`): a script that sleeps for 30 seconds, then
900 words. Medians of three runs. CPU is a share of one core.

| Setup | Memory, everything, waiting on a tool | Memory, the app alone | CPU, waiting on a tool | CPU, reply streaming | CPU, idle after the reply |
|---|---|---|---|---|---|
| Claude app, Claude Code (December 26) | 1,245 MB | 1,087 MB | 16.6% | 43.3% | 2.7% |
| Terminal, Claude Code | 284 MB | 163 MB | 8.7% | 8.0% | 1.3% |
| Shuttle, Claude Code | 212 MB | 115 MB | 1.6% | 12.8% | 0.7% |
| Codex app, Codex | 1,941 MB | 1,525 MB | 30.3% | 42.6% | 2.7% |
| Terminal, Codex | 624 MB | 164 MB | 13.7% | 8.8% | 0.2% |
| Shuttle, Codex | 499 MB | 133 MB | 1.5% | 9.5% | 0.1% |

- **Against the desktop apps** Shuttle takes a sixth (Claude Code) to a quarter (Codex) of the memory.
- **Against Terminal** it takes 25% (Claude Code) and 20% (Codex) less memory, and about a fifth to a ninth of the CPU while
  an agent waits. While a reply streams it still takes more: 12.8% against 8.0%, and 9.5% against 8.8%.
- **Against itself on December 26:** 257 to 212 MB and 511 to 499 MB; while streaming 18.7% to 12.8% and 11.8% to 9.5%.

What to know before quoting it, besides what the December 26 note says:

- **The Claude app was not measured again.** It has to be closed for that, and this ran inside it. Its row is from December 26,
  on the same version, 20.3155.1.
- **Versions:** Codex app 26.1218.102019, Terminal 2.15, Shuttle Dev 0.1.0, Claude Code 2.1.358, Codex 0.180.0.
- Claude ran Opus 5.6 at high effort in Terminal and at medium in Shuttle, as before. Codex ran GPT-6.3 Astra at medium in
  both.
- A first set of 15 runs earlier that night, before "Rows out of reach", gave 216 and 471 MB, and 12.5% and 9.7% while streaming.
- How much memory Codex itself takes varies from run to run: 213 to 307 MB in these three.

The tools and raw samples are in `build/perf/compare-2026-12-29` on Chris's Mac, not in the repository. `claude-app.sh`
there measures the Claude app and writes the page's numbers; start it from Shuttle.
