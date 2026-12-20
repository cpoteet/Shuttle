# Spike: how the Claude Code terminal UI shows its prompts (Plan 4)

CLI: `claude` 2.1.352 at `/opt/homebrew/bin/claude`. Date: 2026-12-19. Every screen below comes from a real
interactive run of `claude --model haiku` (with `--permission-mode default` or `plan`) in a pseudo-terminal of
120x40, driven by a throwaway Python harness (`.superpowers/spikes/tui.py`) that sends key bytes and turns the output
into screen text. Each run used a fresh scratch folder under `.superpowers/spikes/runs/p4-tui-<n>`, with every
`CLAUDE*`, `ANTHROPIC*` and `MCP_*` variable unset and `TERM=xterm-256color`. Chris's user settings, plugins and hooks
were loaded, so his `defaultMode: auto` and his status line shape some of what is shown. Full screen dumps are in
`.superpowers/spikes/out/p4-tui-{1,2,3,4}.screens.txt`. Home paths are written as `/Users/me`.

Colors and the pet drawn beside the prompt are left out. Where a label is only known from the CLI binary and was not
seen on screen, it says so.

No trust dialog appeared. The scratch folders sit inside the Shuttle git repo, which is already trusted.

## Summary

| Prompt | Choices seen on screen | Keys |
|--------|------------------------|------|
| Bash | Yes / Yes, and don't ask again for: `<prefix> *` (or "always allow access to `<dir>` from this project") / Yes, and switch to auto mode / No | number, arrows + Enter, Tab to add a note, Esc |
| Write / Edit | Yes / Yes, and switch to accept edits … (shift+tab) / No | number, Shift+Tab for choice 2, Tab, Esc |
| MCP tool | Yes / Yes, and don't ask again for this tool in this project / No | as Bash |
| WebFetch (from a subagent) | Yes / Yes, and don't ask again for example.com / No, and tell Claude what to do differently | arrows + Enter, Esc |
| AskUserQuestion | One tab per question plus Submit. Numbered options with descriptions, then "Type something else" | number, arrows, ←/→, Space, typing, Enter, Esc |
| Plan approval | Yes, and use auto mode / Yes, manually approve edits / Tell Claude what to change | number, typing, Enter, Shift+Tab, Esc |

Two rules hold across every prompt:

- **A bare "No" and Esc end the turn.** The tool gets a rejection telling Claude to stop and wait, and the thread shows
  `Interrupted · What should Claude do instead?`. A "No" with a note does not end the turn. Claude reads the note and
  carries on.
- **The "don't ask again" rules that were pressed wrote to the git root.** The Bash prefix rule and the MCP tool rule
  both went to `.claude/settings.local.json` at the git root (the Shuttle repo root), not the session folder. The
  WebFetch domain rule was not pressed, so where it lands is unknown. The folder-access rule and every "switch mode"
  choice wrote no file.

---

## 1. Bash permission prompt

Run 1, `--permission-mode default`. Prompt: "Run the Bash command `touch one.txt` exactly once."

```
⏺ Creating an empty file named one.txt
  ⎿  $ touch one.txt

────────────────────────────────────────────────────────────────────────────────────────────────────────
 Bash command
 Create an empty file named one.txt

╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌
 touch one.txt
╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌

 Do you want to proceed?
 ❯ 1. Yes
   2. Yes, and always allow access to /Users/me/Documents/Claude/Shuttle/.superpowers/spikes/runs/p4-tui-1 from this
      project
   3. Yes, and switch to auto mode · auto mode handles these prompts for you
   4. No

 tab to amend · ctrl+x r to report unwanted prompt · esc to cancel
```

The card has a title ("Bash command"), the tool's own `description`, the command between dashed rules, a question,
and numbered choices. Choice 1 is selected by default. The footer changes with the selection: "tab to amend" shows
only while choice 1 or the last "No" is selected.

Choice 2 depends on the command:

- `touch one.txt` (writes a path): **"Yes, and always allow access to `<folder>` from this project"**.
- `python3 -c 'print(6*7)'`: **"Yes, and don’t ask again for: python3 \*"** (with a typographic apostrophe).
- `perl -e 'print 5'`: **"Yes, and don’t ask again for: perl \*"**.

### Adding a note with Tab

With choice 1 or "No" selected, Tab turns the row into a text field. The row label changes to a placeholder, and
what you type replaces it inline:

```
 ❯ 1. Yes, and tell Claude what to do next          (Tab on "Yes", before typing)
 ❯ 4. No, and tell Claude what to do differently    (Tab on "No", before typing)
 ❯ 4. No, use two.txt instead                       (after typing "use two.txt instead")
```

The arrows still move between rows while a note is typed, and the note stays on its row. Enter sends the selected
row. The footer drops "tab to amend" while editing.

### What each choice does

| Choice | Keys | What happens next |
|--------|------|-------------------|
| 1. Yes | `1`, or Enter on row 1 | Runs once. No rule saved. |
| 1. Yes + note | Tab on row 1, type, Enter | Runs. The note is added to the same user message as the tool result, as a plain text block after it. Seen on a Write prompt (run 4): note "then reply with just DONE", Claude replied "DONE". |
| 2. Don't ask again for `python3 *` | `2` | Runs. Writes `{"permissions":{"allow":["Bash(python3 *)"]}}` to `.claude/settings.local.json` at the **git root** (here the Shuttle repo root), not the working folder. The file and the `.claude` folder were created fresh. |
| 2. Always allow access to `<folder>` from this project | `2` | Runs. Claude is told "Additional working directories added: `<folder>`". No settings file was written: none in the scratch folder, none at the repo root, none in `~/.claude/settings.json` or `~/.claude.json`. It looks session-only. |
| 3. Yes, and switch to auto mode | `3` | Runs, and the session's mode becomes auto (`⏵⏵ auto mode on`). No file written. |
| 4. No | `4`, or Enter on row 4 | Not run. The turn ends. Thread: `Did not run 1 call` / `⎿ Interrupted · What should Claude do instead?`. Claude gets: "The user doesn't want to proceed with this tool use. … STOP what you are doing and wait for the user to tell you how to proceed." plus a `[Request interrupted by user for tool use]` user line. |
| 4. No + note | Down to row 4, Tab, type, Enter | Not run. The turn goes on. Thread: `⎿ 1 action not run · rejected`. Claude gets the same rejection text ending in "To tell you how to proceed, the user said:\n`<note>`" and acted on it straight away (it ran `touch three.txt`). |
| Esc | `Esc` | Same as a bare "No": not run, turn ends, `Interrupted · What should Claude do instead?`. Esc with a note field open also cancelled the whole prompt and dropped the typed note. |

The digit keys act at once. They do not just move the highlight.

## 2. File Write and Edit prompts

Run 1, still `default` mode.

```
⏺ Write(notes.md)

────────────────────────────────────────────────────────────────────────────────────────────────────────
 Create file
 notes.md

╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌
  1 hi
╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌

 Do you want to create notes.md?
 ❯ 1. Yes
   2. Yes, and switch to accept edits (auto-approve file edits and common file commands) for this session (shift+tab)
   3. No

 tab to amend · ctrl+x r to report unwanted prompt · esc to cancel
```

The Edit prompt is the same card with title "Edit file", a numbered diff, and the question "Do you want to make this
edit to notes.md?":

```
 Edit file
 notes.md
 1 -hi
 1 +hello
 Do you want to make this edit to notes.md?
```

| Choice | Keys | What happens next |
|--------|------|-------------------|
| 1. Yes | `1` | Writes once. |
| 1. Yes + note | Tab on row 1, type, Enter | Writes. The note reaches Claude as text after the tool result (run 4). |
| 2. Yes, and switch to accept edits … for this session | **Shift+Tab** (the digit `2` was not pressed here) | Writes, and the mode becomes `⏵⏵ accept edits on (shift+tab to cycle)`. Session only. No settings file was written. |
| 3. No + note | Down to row 3, Tab, type, Enter | Not written. The thread shows `⎿ Rejected write to a.md` and the turn goes on. Claude gets the rejection text ending "the user said:\n`name it b.md`" and wrote `b.md` next (run 4). The row reads `No, and tell Claude what to do differently` after Tab, then `No, name it b.md`. |
| 3. No, bare | `3` | Not pressed on a file prompt. Expected to match a bare Bash "No". |
| Esc | `Esc` | Not pressed on a file prompt. Expected to match a bare Bash "No". |

There is no "switch to auto mode" or "don't ask again" choice on file prompts.

### The mode cycle

Shift+Tab in an empty message box cycles the mode, and the line under the box shows it:

```
⏸ manual mode on
⏵⏵ accept edits on (shift+tab to cycle)
⏸ plan mode on (shift+tab to cycle)
⏵⏵ auto mode on (shift+tab to cycle)
```

The order is manual → accept edits → plan → auto → manual. "Manual" is what the CLI now calls `default`. Auto is in
the cycle, probably because Chris's settings allow auto mode.

## 3. MCP and WebFetch prompts

### MCP tool

Run 1. Prompt: call `mcp__context7__resolve-library-id`.

```
 Tool use
 context7 — Resolve-Library-Id Tool: (MCP)
╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌
 libraryName: "SwiftUI"
 query: "views"
╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌
 About the context7 — Resolve-Library-Id Tool:
 │ Call this first for a question about a library, SDK, API, or CLI tool, unless the user pasted its docs. Returns
 │ library IDs.…
 (ctrl+o to expand description)

 │ This tool: context7 — Resolve-Library-Id
 Do you want to proceed?
 ❯ 1. Yes
   2. Yes, and don't ask again for this tool in this project
   3. No

 tab to amend · ctrl+x r to report unwanted prompt · esc to cancel
```

The card shows each argument as `name: value`, then the tool's description cut to two lines. `3` (No) ended the turn
like a bare Bash "No" (`Did not run 1 call` / `Interrupted · What should Claude do instead?`).

Choice 2 was pressed in run 4. The call ran, and the CLI created `.claude/settings.local.json` at the git root (the
Shuttle repo root) holding `{"permissions":{"allow":["mcp__context7__resolve-library-id"]}}`. The rule is the exact
tool name. `~/.claude/settings.json` (checksum unchanged) and the project's `allowedTools` in `~/.claude.json` (still
`[]`) were not touched. The file was removed afterwards.

### WebFetch

The main agent in this session had no WebFetch tool, so Claude used the `web-fetch` subagent. The prompt came from
that subagent. A WebFetch prompt from the main agent was not seen:

```
 Fetch · from the web-fetch agent                                                    ctrl+x r to report unwanted prompt
 Claude wants to fetch content from example.com

╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌
 url: https://example.com/
 │ prompt: Return the exact text content of the <title> element in the page's <head>, verbatim, with nothing else.
╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌

 Do you want to allow Claude to fetch this content?
 ❯ 1. Yes
   2. Yes, and don't ask again for example.com
   3. No, and tell Claude what to do differently

 enter to confirm · esc to cancel
```

The card names its source in the title ("from the web-fetch agent"). The "don't ask again" scope is the bare domain.
The No row reads "No, and tell Claude what to do differently" from the start, but typing did nothing on it and there
is no "tab to amend". These differences may come from the prompt being a subagent's, not from WebFetch. Enter on row 3
denied the fetch with no note. The main turn did not end: the main agent saw "Not fetched" and replied in the same
turn. Choice 2 and the digit keys were not pressed, so where the domain rule lands is unknown.

## 4. AskUserQuestion

Run 2. Prompt: "Use the AskUserQuestion tool to ask me two questions in one call: one single-choice question with 3
options, one multi-select question with 3 options."

Claude sent:

```json
{"questions":[
 {"question":"Which season do you like best?","header":"Season","multiSelect":false,
  "options":[{"label":"Spring","description":"Mild weather, things growing again."},
             {"label":"Summer","description":"Long days and warm evenings."},
             {"label":"Autumn","description":"Cool air, changing leaves."}]},
 {"question":"Which of these do you enjoy on a weekend?","header":"Weekend","multiSelect":true,
  "options":[{"label":"Reading","description":"Books, articles, or long essays."},
             {"label":"Cooking","description":"Trying new recipes at home."},
             {"label":"Walking","description":"Long walks with no set route."}]}]}
```

### Layout

The first screen, a single-choice question:

```
────────────────────────────────────────────────────────────────────────────────────────────────────────
  Ask  Season   Weekend   Submit

  Which season do you like best?
  ❯ 1. Spring
       Mild weather, things growing again.
    2. Summer
       Long days and warm evenings.
    3. Autumn
       Cool air, changing leaves.
    4. Type something else

  ↑/↓ to navigate · ←/→ to switch · enter to select · esc to cancel
```

- A tab row: a bold "Ask" label, one tab per question named by its `header`, then "Submit". The current tab is drawn
  in reverse video (` Season `). A tab gets a ✔ once answered (`Season ✔`).
- The full question, then numbered options with their description on the next line, dimmed.
- An extra last option, "Type something else", for a written answer.
- With a single question there is no tab row or Submit step. The header reads `Ask · <header>` (`Ask · Break`,
  `Ask · Choice`) and Enter on an option answers at once (run 4).

The multi-select question:

```
  Ask  Season ✔   Weekend   Submit

  Which of these do you enjoy on a weekend?
  ❯ 1. [ ] Reading
           Books, articles, or long essays.
    2. [ ] Cooking
           Trying new recipes at home.
    3. [ ] Walking
           Long walks with no set route.
    4. [ ] Type something else
       Next

  ↑/↓ to navigate · ←/→ to switch · space to toggle · esc to cancel
```

The review step (the Submit tab):

```
  Ask  Season ✔   Weekend ✔   Submit

  Season:   Winter
  Weekend:  Reading, Walking, Board games

  ❯ 1. Submit answers
    2. Cancel

  ↑/↓ to navigate · ←/→ to switch · enter to select · esc to cancel
```

### Keys

| Where | Key | Effect |
|-------|-----|--------|
| Single-choice | digit, or Enter on a row | Picks it and moves to the next tab. The pick shows as `2. Summer ✔` if you come back. |
| Single-choice | Down to "Type something else", then type | The row becomes a text field: the typed text replaces the label (`4. Winter`). The footer becomes `↑/↓ to navigate · enter to submit · ctrl+g to edit in Vim · esc to cancel`. Enter takes the text and moves on. |
| Multi-select | digit, or Space on a row | Toggles `[ ]` / `[✔]`. Stays on the question. |
| Multi-select | type on "Type something else" | Ticks the row and replaces its label (`4. [✔] Board games`). |
| Multi-select | Down to "Next", Enter | Moves to the next tab. |
| Any tab | ← / → | Moves between tabs. Answers are kept. |
| Submit tab | `1` or Enter on "Submit answers" | Sends all answers. |
| Anywhere | Esc | Declines. The turn ends. |

### What Claude gets

After Submit, the thread shows:

```
⏺ Answered Claude's questions:
  ⎿  · Which season do you like best? → Winter
     · Which of these do you enjoy on a weekend? → Reading, Walking, Board games
```

The tool result text is:

```
The user answered: "Which season do you like best?"="Winter", "Which of these do you enjoy on a weekend?"="Reading, Walking, Board games". Read the answers carefully — they may request clarification, changes, or that you not proceed — and follow what they actually say.
```

For one question (run 4) the wording was different:

```
Your questions have been answered: "Which option do you prefer?"="Option B". You can now continue with these answers in mind.
```

Multi-select answers are joined with ", ". Written answers are sent as plain text, with no marker. Claude spotted
"Winter" and "Board games" as write-ins only because they were not among the labels. The saved `toolUseResult` also
holds `answers` (question → answer string) and an empty `annotations`.

After Esc the thread shows `Declined to answer Claude's questions:` with each question and its options in brackets,
`(Short walk / Cup of tea)`. Claude gets the standard rejection ("The user doesn't want to proceed with this tool use.
… STOP …") and the turn ends. The "Cancel" row on the Submit tab was not pressed. From the binary (not seen on screen):
the CLI also logs `user_skipped_questions` and has text for "the user asked for another round of questions".

## 5. Plan approval (ExitPlanMode)

Run 3, `--permission-mode plan`. Prompt: "Plan creating hello.txt with one line. Keep the plan tiny, then present it
for approval with ExitPlanMode."

Claude first wrote the plan to `~/.claude/plans/<slug>.md`, then called ExitPlanMode. The screen was cleared for the
prompt:

```
  ⎿  /plan to preview
▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔
   Ready to code?
   Here is Claude's plan:

  ╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌
   Plan: create hello.txt

   Context

   Chris wants a minimal hello.txt containing one line.

   Steps

   1. Create hello.txt in the working directory
      (/Users/me/Documents/Claude/Shuttle/.superpowers/spikes/runs/p4-tui-3) with the single line Hello, world.

   Verification

   - cat hello.txt prints exactly one line.
   - No commit (per CLAUDE.md, only on request).
  ╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌

  ────────────────────────────────────────────────────────────────────────────────────────────────────
   Would you like to proceed?

   ❯ 1. Yes, and use auto mode
     2. Yes, manually approve edits
     3. Tell Claude what to change
        shift+tab to approve with this feedback

   ctrl+g to edit in Vim · …ello-txt-with-ticklish-axolotl-of-4bb2a293-….md · esc to cancel
```

The plan is rendered as Markdown (headings and lists, without the `#` marks). The footer shows the plan file's name
(cut from the left) and offers ctrl+g to edit the plan in an external editor. "Vim" in that hint probably follows the
user's editor setting.

### What each choice does

| Choice | Keys | Mode afterwards | What Claude gets |
|--------|------|-----------------|------------------|
| 1. Yes, and use auto mode | `1`, or Enter on row 1 | `auto` (`⏵⏵ auto mode on`) | "User has approved your plan. You can now start coding. …" then "Your plan has been saved to: `<path>`" and "## Approved Plan:" with the plan text. The same turn goes on and does the work. |
| 2. Yes, manually approve edits | `2` | `default` (`⏸ manual mode on`). The next Write asked for permission as usual. | Same approval text. |
| 3. Tell Claude what to change | Down to row 3, type, Enter | Stays `plan` | Rejection with the note: "… To tell you how to proceed, the user said:\n`<note>`". Claude revised the plan file and called ExitPlanMode again in the same turn. |
| 3 + Shift+Tab | Down to row 3, type, **Shift+Tab** | `auto` | Approval text, then the note arrives as a separate user message (it shows as `❯ Use the line: goodbye` in the thread). Claude did the work with the note applied. |
| Esc | `Esc` | Stays `plan` | Standard rejection, `[Request interrupted by user for tool use]`. The thread shows `⎿ Rejected Claude's plan:` and the plan in a box. The turn ends. |

Typing on row 3 works like the Bash note: the text replaces the label inline (`❯ 3. Make the line say: hi there`).
There is no separate "No" choice. Row 3 with no text was not tried.

Each approval also renamed the session after the plan (`create-hello-txt`, then `create-bye-txt`, shown on the rule
above the message box).

### Labels only found in the binary

The choices depend on settings. Chris's settings allow auto mode, which is why "Yes, and use auto mode" came first.
The binary also holds these plan-approval strings, not seen on screen:

- "Yes, auto-accept edits"
- "Yes, clear context" (next to a "% used" fragment, with ids `yes-auto-clear-context` and `plan-keep-context`)
- "No, keep planning"
- "Tell Claude what to change and auto-accept edits" (likely the Shift+Tab hint when auto mode is not offered)
- "Approved Plan (edited by user)" and a bypass-permissions variant

The Bash prompt's binary strings also include "Yes, and don't ask again for any …", `yes-prefix-edited` (the prefix can
be edited) and `yes-enable-auto-mode`. The rule's destination is labelled "project local settings".

## What Shuttle should copy

1. **One card shape for every permission prompt:** a title (Bash command, Create file, Edit file, Tool use, Fetch), the
   tool's description, the command, diff or arguments in a framed block, one question, and numbered choices with the
   first selected.
2. **Digits act at once.** `1`…`4` answer without Enter. Arrows plus Enter do the same. Esc means "No, and stop".
3. **The "don't ask again" row comes from the CLI.** Show its scope text as given (`python3 *`, `example.com`, "this
   tool in this project", "access to `<folder>` from this project"). Tell Chris where it lands: the git root's
   `.claude/settings.local.json`, not the session folder (seen for Bash and MCP).
4. **A note on Yes or No, typed into the row itself.** Show "tell Claude what to do next" or "tell Claude what to do
   differently" as a placeholder. Make clear that No with a note keeps the turn going, and a bare No ends it.
5. **"Switch mode" rows change the mode shown in Shuttle at once:** accept edits from a file prompt (Shift+Tab), auto
   from a Bash prompt.
6. **Questions as tabs.** One tab per `header`, a ✔ when answered, a Submit tab with a summary for more than one
   question, and no Submit step for one. Option descriptions under labels. A last "Type something else" row that
   becomes a text field. Checkboxes and a Next row for multi-select. ←/→ between tabs.
7. **Plan card:** the plan as rendered Markdown, then "Yes, and use auto mode", "Yes, manually approve edits", and a
   "Tell Claude what to change" field with a second action, "approve with this feedback". Show the mode change after
   approval. Rejecting keeps plan mode.
8. **Name the source** when a prompt comes from a subagent ("from the web-fetch agent"), and do not end the main turn
   when it is refused.
