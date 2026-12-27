# Shuttle beside the other apps, December 26, 2026

The numbers behind "I wanted something in between" on the website. The same small task in the Claude app, the Codex app, Terminal and Shuttle Dev, on an M5 with 16 GB and macOS 27.3, on power.

## Results

Medians of three runs. CPU is a share of one core.

| Setup | Memory, everything, waiting on a tool | Memory, the app alone | CPU, waiting on a tool | CPU, reply streaming | CPU, idle after the reply |
|---|---|---|---|---|---|
| Claude app, Claude Code | 1,245 MB | 1,087 MB | 16.6% | 43.3% | 2.7% |
| Terminal, Claude Code | 285 MB | 166 MB | 8.5% | 8.2% | 1.4% |
| Shuttle, Claude Code | 257 MB | 114 MB | 1.4% | 18.7% | 1.1% |
| Codex app, Codex | 1,943 MB | 1,521 MB | 30.1% | 42.4% | 5.5% |
| Terminal, Codex | 637 MB | 196 MB | 13.2% | 8.7% | 0.1% |
| Shuttle, Codex | 511 MB | 119 MB | 1.5% | 11.8% | 0.1% |

- **Against the desktop apps** Shuttle takes a fifth (Claude Code) to a quarter (Codex) of the memory.
- **Against Terminal** it takes about the same memory and less CPU while an agent waits, but more while a reply streams.

## How it was measured

- **The task:** run a script that sleeps for 30 seconds, then write 900 words without other tools, in a throwaway repository with one README.
- **Each run** started the app fresh, with a window of 1220 by 700 points in front. One run at a time; the order changed with every pass.
- **What counts:** once a second, `proc_pid_rusage` for the app and every process it started or is responsible for: helpers, the agent, MCP servers. "The app alone" leaves out the agent, MCP servers and shells.
- **The moments** come from the agents' own session files: waiting is from 5 seconds after the command starts to 1 second before it ends, streaming is the final reply, idle is 8 to 28 seconds after it.
- **Versions:** Claude app 20.3155.1, Codex app 26.1218.51550, Terminal 2.15, Shuttle Dev 0.1.0, Claude Code 2.1.358, Codex 0.180.0 (the Codex app has its own 0.180.0-alpha.5.1).

## What to know before quoting it

- The desktop apps do more than run a coding agent, and all of it is counted.
- Claude ran Opus 5.6 at high effort in the Claude app and Terminal, at medium in Shuttle. Codex ran GPT-6.3 Astra everywhere.
- In two of three runs the Claude app kept a second, idle agent of about 95 MB. It is left out of the memory while waiting, in the Claude app's favor.
- Codex in Terminal runs through a background server (`codex app-server daemon`), which is counted and was started fresh for each run. It had to be updated first (`codex app-server daemon update`): the one installed in September was refused with both models tried, GPT-6.3 Astra and GPT-6.2 Sol.
- Three runs on one Mac, with Chris's own settings, plugins and MCP servers.

The scripts and raw samples are in `build/perf/compare-2026-12-26` on Chris's Mac, not in the repository.
