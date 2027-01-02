# CLI tools

Scripts for checking and recording the real `claude` and `codex`. They use only Python's standard library. Run them
with `python3 -I`, and always name the CLI by path: the shell's `claude` is the Claude desktop app's copy, not the
one Shuttle runs.

| Script | What it does | Uses the plan |
|---|---|---|
| `claude_startup.py` | Starts Claude as Shuttle does for a new session in a folder and checks sign-in, models, and skill and command discovery | No |
| `codex_schema.py` | Lists the methods and item types in the installed Codex schema and what changed since the committed summary | No |
| `record_claude.py` | Records one situation with Claude | Yes, except `initialize` and `questions` |
| `record_codex.py` | Records one situation with Codex | Yes, except `initialize` and `questions` |
| `sign_in_server.py` | A tool server over HTTP that wants a sign-in, which it approves at once; the no-cost tests start it | No |
| `question_server.py` | A tool server that asks a form, a confirmation and a link; the recorders and the no-cost tests start it | No |
| `shape_diff.py` | Compares the structure of two recordings, ignoring values | No |
| `private_check.py` | Refuses a recording that holds something private | No |
| `test_tools.py` | Tests for the three tools above and the scrubber | No |

`scripts/check-clis.sh` runs the first two. What a session without a folder gets is checked by Shuttle's own code there
instead (`RealClaudeTests`, `RealCodexTests`). The routine for a CLI update is in `docs/updating.md`.

## Recording

```bash
python3 -I scripts/cli/record_claude.py --claude /opt/homebrew/bin/claude --scenario approval --out build/recordings
```

```bash
python3 -I scripts/cli/record_codex.py --codex /opt/homebrew/bin/codex --scenario approval --out build/recordings
```

Scenarios: `initialize`, `edit`, `approval`, `interrupt`, `resume`, `questions`, for Claude `background-task` and
`send-now` (on sonnet, since haiku writes no progress updates) and for Codex `review-denied` and
`computer-use` (reads Calculator; needs the ChatGPT app). `questions` uses `question_server.py`, a small tool server that asks, and no plan. Each runs in a
scratch folder of its own with the session's `CLAUDE*`, `ANTHROPIC*`, `MCP_*`, `CODEX_*` and `OPENAI_*` variables
unset, on the smallest model (haiku; `gpt-6-luna` at low effort). A Codex thread picks its sandbox before the first
message and is archived at the end. Claude leaves the scratch session in `~/.claude/projects`, as any session does.
A recorder approves only what its scenario expects (Claude's write of `note.txt` in the scratch folder, Codex's
`touch a1.txt` there and its reading of Calculator) and refuses anything else the model asks for. Whatever a run started is stopped, and its
Codex thread archived, even when the scenario fails partway.

A recording is scrubbed (`scrub.py`) and then checked; if the check finds anything, nothing is written. The scrubber
replaces the home folder, the user name, email addresses, tokens and the scratch folder's path in all text, and the
Mac's name and installation id where Codex reports them. Blocks
about the account or your own setup (Claude's `initialize` answer, `system/init`, hook lines, Codex's account
notifications) keep an approved list of fields and lose everything else, so a field a CLI adds to one of those
blocks stays out until someone approves it in `scrub.py`. A block the scrubber doesn't know gets only the text
replacements, so read a recording of a new kind of message before making it a fixture.

To add a scenario, write a function beside the others that drives one `Session` or `Server` and add it to
`SCENARIOS`.

## After a CLI change

See what the new version sends that no fixture has:

```bash
python3 -I scripts/cli/shape_diff.py --added-only Packages/Tests/ClaudeEngineTests/Fixtures build/recordings/claude-approval.ndjson
```

`+ shape …` is a new kind of line; `+ name: path` is a new field on a known one. Without `--added-only` it also
lists what the recording lacks, which is only meaningful against a fixture of the same situation.

To make a recording a fixture, copy it into the engine's `Fixtures` folder under a name that says what it shows and
which CLI version it came from in the commit message. Keep the old fixtures: sessions saved by older versions still
have to open. Then run `swift test`; `everyFixtureLineIsClassified` fails until each new name is listed as handled
or ignored.
