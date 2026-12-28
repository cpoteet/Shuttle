# Run a command from a reply

Date: 2026-12-28. Status: approved by Chris on 2026-12-28.

**(my call)**: decided by the agent, not confirmed by Chris.

## Why

An agent often ends with a command for Chris to run. Copying it, switching to Terminal, changing folder and pasting it
is work the desktop apps have taken away with a Run button. Long commands also ran out of view in the code block.

## Goals

1. One click runs a command an agent gave, in the session's folder, without leaving the thread.
2. Its output, live, and whether it worked, in the right panel.
3. The whole command is in view before it is run.
4. The same for Claude Code and Codex.

## Non-goals

- A built-in terminal. The first design rules it out and this keeps to that: a command gets no input, and there is no
  prompt to type at. "Open in Terminal" is there for the ones that need it.
- Showing the output to the agent. Chris can copy it into a message.
- Running several lines at once, or blocks in languages other than the shell's.

## Anti-goals: it fails, even if it works, if...

- It runs something other than what the block shows, or something the block hides.
- It runs half a command, because the reply was still being written or was stopped.
- A command goes on unseen after Shuttle quits.

## Approaches

1. **In Shuttle, output in the right panel (chosen).** Stays in the thread and reuses the panel for task output.
   Commands that ask for something can't be answered.
2. **In the Terminal app.** Everything works, but every click leaves Shuttle.
3. **A terminal in Shuttle.** Closest to the desktop apps, but much more work, and ruled out by the first design.

## Which blocks get Run

- The label is `bash`, `sh`, `zsh` or `shell`, the fence is closed, and the code is one line.
- The line has only visible characters: the rule notifications already use. **(my call)**
- It doesn't start with `$ ` or `% ` (a pasted prompt) and isn't only a comment. **(my call)**
- In the thread and in a side chat. Not in thinking, a plan card or a subagent's transcript. **(my call)**

Every closed block of one line wraps instead of scrolling sideways, whatever its label. **(my call)**

## The block

- Header: **Run**, then Copy. While it runs, "Running" takes the place of Run, and a click shows the output.
- After it ran, "Output" stands before Run and opens the last output again. **(my call)**
- What ran belongs to the session and the command's text, so it is still there after switching sessions, but not after
  a relaunch. **(my call)**

## The panel

- The command as the title; under it "Running · 0:04", "Completed · 0:04", "Failed · 0:04 · exit code 1" or "Stopped · 0:04".
- **Stop** while it runs, and **Open in Terminal**, which opens the folder there with the command on the clipboard.
- Activity lists the session's running commands under "Your commands", each with Stop. **(my call)**
- "No output yet." and "No output." for a command that prints nothing, as `open` does.

## How it runs

- `/bin/zsh` as an interactive login shell, like Shuttle's other shell reads, so PATH and aliases are Chris's own.
- In the session's folder; in the home folder when the session has none.
- Stop hangs up the command's process group, as closing a Terminal window does, and kills what ignores that.
- Quitting counts running commands in its question and stops them. Deleting a session stops its commands.

## Telling the agents

Both get one more instruction beside the one about files: a command for the user goes on one line in its own block
labeled `bash`, steps that need each other share a line, and other text doesn't get that label. Claude keeps a conversation's first instructions, so sessions
that exist already may go on without labels.

## Build order

1. `AgentCommand` (which code can run) and `isClosed` on code blocks. Tests: labels, lines, prompts, hidden characters, a
   fence still open.
2. `CommandRun` and `CommandRuns` in `ShuttleCore`. Tests: output, exit code, syntax error, folder, no input, startup
   noise, stop, quit, a folder that is gone, sessions kept apart.
3. The block's header and wrapping, the panel's detail, and the app's wiring.
4. The instruction, with a live check of both agents.
5. Implementation notes, all tests, and a look at Shuttle Dev.
