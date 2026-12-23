# Performance, December 22, 2026

What a night of measuring and fixing changed. "Before" is the app as it was built and used every day: commit `024454f`
from `scripts/build.sh`, which made an unoptimized build. "Now" is this commit from the same script, which makes an
optimized one. The reasons behind each fix are in `implementation-notes.md`, under the headings named below.

## Before and after

Medians of three runs, alternating between the two builds, on an M5 with 16 GB and macOS 27.3.

| What the app is doing | | Before | Now |
|---|---|---|---|
| Launch, with a project of 89 long Claude sessions | memory peak | 1,099 MB | 69 MB |
| | memory once it settles | 253 MB | 69 MB |
| | processor work | 28.5 bn instructions | 8.5 bn |
| Agent working, nothing to show (waiting on a tool) | CPU, Shuttle | 15.0% | 0.6% |
| | CPU, WindowServer | 38% | 10% |
| Background task running | CPU, Shuttle | 12.7% | 0.6% |
| One reply streaming (9 KB) | CPU | 33.7% | 20.2% |
| | memory | 401 MB | 183 MB |
| Reply streaming into a long thread (26 turns) | CPU | 35.1% | 27.6% |
| | processor work | 43.3 bn instructions | 15.6 bn |
| | memory | 423 MB | 216 MB |
| Four sessions streaming at once | CPU | 36.8% | 19.0% |
| | memory | 328 MB | 149 MB |
| 40 tool calls in a row | CPU | 32.0% | 18.8% |
| Opening a 75 MB session | processor work | 24.3 bn instructions | 7.2 bn |
| Idle | CPU | 0.1% | 0.1% |
| Scrolling a long thread | CPU | 36.5% | 37.6% |

CPU is a share of one core. It understates what was saved: a lighter load runs at a lower clock, so the same work takes
longer. Instructions don't have that problem.

With Chris's own sidebar instead of the heavy project (measured once, both optimized builds): 147 MB idle before, 52 MB
now; 213 MB at the peak of a launch before, 53 MB now.

Single operations, optimized builds of both:

| | Before | Now |
|---|---|---|
| First listing of 402 sessions, which the sidebar waits for | 954–1,356 ms | 110 ms |
| Listing the sidebar again, every 2 s while any Claude session on the Mac writes | 69.8 ms | 6.7 ms |
| Reading a 75 MB session | 496 ms | 191 ms |
| Highlighting a 25 KB code block | 46 ms, at every redraw | 12 ms, once |
| First reply after a closed session is continued (real Claude, one run each) | 2.5 s | 0.7 s when it was typed for 3 s |

## What was changed

1. **The working animations** (`Animations that run while an agent works`). The pulse and the spinners redrew the window
   on every frame. They are Core Animation layers now, at 15 and 20 frames a second.
2. **Listing sessions** (`Reading the CLI's session history`). Reading hundreds of files piled up to 1 GB of memory, and
   four fifths of each later listing went into sorting folder names. "No folder" has no history folder of its own, so
   Shuttle watches all of them, and this ran every 2 s while any Claude session on the Mac was at work.
3. **Streaming** (`What a streamed word costs`, `Streaming markdown`). Only the paragraph that grows is parsed and laid
   out, in one pass at the pace the text was redrawn at before. Finished tables are not measured again.
4. **Reading a session.** Lines are split and decoded with fewer passes over each.
5. **Processes** (`Opening while the user types`, `Idle shutdown`, `CLI in use`). A saved Claude session opens at the
   first typed character. A process that never got a message closes after 5 minutes instead of 20, about 100 MB each. A
   finished Claude reply no longer starts a Codex server, and `--version` runs once per installed file instead of three
   times whenever Shuttle comes to the front.
6. **The build.** `scripts/build.sh` builds optimized; `--debug` gives the old one. Alone that saves about 8% while
   streaming: most of the work is SwiftUI's own.

## Tokens

Checked against the real CLI with Haiku:

- **Closing an idle session is free.** A resumed session reads its whole conversation from the prompt cache.
- **Context readings are free.** Eight in a row didn't change a message's cost.
- **One waste found and fixed** (`The first message waits for the tools`). In a session with fast mode picked, a message
  sent right after a resume went out before the MCP servers were connected, and Claude Code listed their tools twice:
  1,500 to 5,000 extra tokens. In other sessions it was 0 to 260. Now it is about 80 in both.

Nothing else to save was found on Shuttle's side: what a message costs is decided by Claude Code and Codex, the
`CLAUDE.md` files, and the skills, plugins and MCP servers that are turned on (about 50,000 tokens in the first message
of a Haiku session here). Codex was not checked for tokens.

## What didn't get better

- **Scrolling and switching threads.** Nearly all of it is SwiftUI laying out text. Threads of up to 200 rows are laid
  out whole on purpose, so that they scroll without jumping.
- **Typing.** 75 keys took 2.2 bn instructions before and 2.5 bn now, since the first one also opens the session.
- **Streaming still takes a fifth of a core.** What is left is mostly SwiftUI moving a long thread, and checking what is
  under the pointer.
- **The CLIs themselves.** An idle `claude` takes about 77 MB plus about 20 MB for its MCP servers, `codex` 29 MB.
  Shuttle can only run fewer of them.

## How it was measured

Copies of both versions with a driver that opens sessions and sends messages by itself, their own storage, and a
stand-in for the Claude CLI that streams a fixed text at a fixed pace, so every run does the same work and none uses the
plan. CPU, instructions, wakeups and memory come from `proc_pid_rusage`, WindowServer's CPU from `ps`. The window was
visible in every run. The token figures and the reply after a resume come from the real CLI. The driver isn't in the
repository.