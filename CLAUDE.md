# Shuttle

Shuttle is a native SwiftUI Mac app that wraps the Claude Code and Codex CLIs in one calm window: a project and session sidebar, a narrow reading thread, a message box and an Activity panel. Sessions are threads, and the app carries work between Chris and the agents. It borrows good parts of Clarc (https://github.com/ttnear/Clarc, Apache 2.0) but is a new app. Design spec: `docs/superpowers/specs/2026-12-19-shuttle-design.md`.

## Updates

- If ask for a change with an example from one agent (let's say Claude), please see if that change would be applicable to the other agent (Codex).
- When adding new features or items, make sure the check CLI script is accounting for them if necessary.
- Performance is an imperative. Make sure changes do not negatively impact the performance of the app.
- When you are investigating unrecognized message types from the app, do not just create something to ignore them. I want you to do analysis to see if there's something that the app should handle and then make a decision. Don't default to just hiding or ignoring it.
- If you need to run anything in my plan to get real data, don't hesitate to do so. I have plenty of usage. I would rather it be tested properly.
- When a change is something people using Shuttle would notice, add it to `website/next.md` in the same change. Leave small fixes out.
- Website copy follows the voice rules in `website/docs/1-content-strategy.md` ("The message", Voice): whole, natural sentences that speak to the reader, little first person, never clipped or form-like.

## Commands

- Test the packages: `cd Packages && swift test`
- Build the test app (optimized, signed): `scripts/build.sh` -> `build/Shuttle Dev.app`; `--debug` builds it unoptimized
- Update Chris's own copy, only when he asks: `scripts/install.sh` -> `/Applications/Shuttle.app` (see "Two apps")
- Test in a VM instead, when Chris wants his screen free: `scripts/vm-test.sh` (see "Testing in a VM")
- Release: `scripts/release.sh`, only when Chris asks; `--try` builds without sending anything (`docs/releasing.md`)
- Check the installed CLIs: `scripts/check-clis.sh` (free); add `--live` for the tests that use the plan

## Two apps

Chris uses `/Applications/Shuttle.app` (`com.siolon.Shuttle`). Every other build is Shuttle Dev
(`com.siolon.Shuttle.dev`), with its own settings and Application Support folder. Build, launch and test only Shuttle
Dev. Never open, quit or drive Shuttle, or change its data, unless Chris asks. Details:
`docs/notes/implementation-notes.md`, "Shuttle and Shuttle Dev".

## Testing in a VM

Optional. The default is this Mac: `swift test` and `scripts/build.sh`, as always. When Chris says to use the VM, that
thread's UI tests and computer use go there:

- `scripts/vm-test.sh` builds here at low priority and runs the suite in VMPal's VM; `--filter PATTERN` runs part of it.
- `scripts/vm-test.sh --app` opens Shuttle Dev there. Drive it with the `vmpal` tools, never this Mac's computer use,
  and run `scripts/vm-test.sh --suspend` when done.

A thread about to take over the screen for a while may offer the VM first. It skips live tests and doesn't replace
`scripts/check-clis.sh`. Details: `docs/notes/implementation-notes.md`, "Tests in a VM".

## CLI updates

Shuttle runs only Homebrew's `claude` and `codex`, never the desktop app's copy in `~/.local/bin`. When either CLI
changes, or a check fails, follow `docs/updating.md`.

A change that uses something new from a CLI (a request, a field of a reply, a message type, a flag, a file) adds its
check in the same change and its row in the coverage tables: `docs/updating.md`, "When Shuttle gains a feature".

## Layer rule

Interface and session core never mention a specific CLI; that lives in engine modules (`ClaudeEngine`, later a Codex engine).

## Rules

- Never commit unless Chris asks. Before any commit run `codex review --uncommitted -c model="gpt-6.3-astra" -c model_reasoning_effort="high"`, verify each finding against real behavior, fix the ones that hold up, then commit.
- Work on `main`.
- End every reply that changed files with a "What changed" list.
- All committed text in English.
- Keep Clarc copyright headers on any file copied from Clarc.
- No third-party dependencies. App Sandbox off, Hardened Runtime on, macOS 15+, Swift 6.
- Display settings never change what the agent sees.
- Comments: none by default; add one only when naming and structure can't make the code clear, and keep it to one
  line. Anything longer goes in `docs/notes/implementation-notes.md` under a heading, and the code may point at it in
  one line (`// See docs/notes/implementation-notes.md#stdin-ordering`). Never restate what the code does, and never
  narrate the change or the conversation. `// MARK: -` labels and the Clarc license header are fine.
