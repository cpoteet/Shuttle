# Shuttle

Shuttle is a native SwiftUI Mac app that wraps the Claude Code and Codex CLIs in one calm window: a project and session sidebar, a narrow reading thread, a message box and an Activity panel. Sessions are threads, and the app carries work between Chris and the agents. It borrows good parts of Clarc (https://github.com/ttnear/Clarc, Apache 2.0) but is a new app. Design spec: `docs/superpowers/specs/2026-12-19-shuttle-design.md`.

## Commands

- Test the packages: `cd Packages && swift test`
- Build the app (Debug, signed): `scripts/build.sh` -> `build/Shuttle.app`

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
