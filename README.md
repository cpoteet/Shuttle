# Shuttle

**Claude Code and Codex, without the weight.** Shuttle is a small, native Mac app that runs both agents in one window.
When a session needs you, it moves to the top of the list, and you can approve it with a single keypress.

**[Download for Mac](https://github.com/cpoteet/Shuttle/releases/latest)** · Apple silicon, macOS 26 or later

![Shuttle with four sessions waiting for an answer and one working. The open session asks to edit a file and shows the diff, with Allow and Deny below it.](docs/images/shuttle.png)

## Why Shuttle

The Claude Code and Codex desktop apps are a pleasure to use, but they're big and they do far more than coding. The
terminal is light, but it's not much fun to work in all day. Shuttle sits in between. Doing the same task, it used
[about a sixth to a quarter of the memory of the desktop apps](docs/notes/performance-2026-12-29.md).

- **See what needs you.** The sidebar sorts the sessions you run in Shuttle into Needs you, Working and Finished.
- **Answer quickly.** Approval cards show the exact command or diff, and you can answer with a key or deny with a note.
  Short commands can be answered right from the notification.
- **Use both agents in one window.** The cards, keys and panels work the same for Claude Code and Codex.
- **Follow the work.** Longer jobs get a checklist that the agent ticks off. You also see the files that changed with
  their diffs, the tasks running in the background, and how much of your plan is left.
- **Find what was said.** Search looks through your conversations, not only their titles, and opens the message.
- **Pick up anywhere.** Fork a session, edit an earlier message, or run a command straight from a reply.
- **Ask on the side.** A side chat answers questions about a session without adding to it.
- **Keep your setup.** Your sign-in, past sessions, skills, plugins, MCP servers, `CLAUDE.md` and `AGENTS.md` all come
  along, because Shuttle runs the same agents you use in the terminal. Connectors from your Claude account start
  switched off, and you can turn them on for a session or for every new one.

## Get started

1. **Install Claude Code, Codex or both from Homebrew.** Shuttle only uses the Homebrew versions. If you installed yours
   another way, add the Homebrew one too, and both copies will share your sign-in and sessions.

   You don't need a terminal for this, because Homebrew has a Mac app. Open the `.pkg` from
   [its latest release](https://github.com/Homebrew/BrewUI/releases/latest), which also sets up Homebrew if you don't
   have it. Then search for `claude-code@latest` and `codex` under Discover, and click Install. Codex shows up twice, and
   you want the one that "runs in your terminal".

   `claude-code@latest` gets each new version as it comes out. If you already have `claude-code`, the stable one, keep it
   and skip this one: Shuttle runs either. If you'd rather use a terminal, this command does the same:

   ```bash
   brew install --cask claude-code@latest codex
   ```

2. **Open Shuttle and sign in.** [Download it](https://github.com/cpoteet/Shuttle/releases/latest), drag it to
   Applications and open it. Click Sign in, and your browser does the rest. If you're already signed in to Claude Code or
   Codex, Shuttle skips this step. One agent is enough to get started, and you can set up the other one in Settings.

3. **Choose a folder.** Pick a project and give the agent a task. Sessions you've already had there show up in the
   sidebar.

## Good to know

- Shuttle only tracks the status of sessions it runs. Sessions from a terminal show up in their project's list, without
  a status.
- Closing the window leaves the agents working. Quitting stops them, but Shuttle asks first if any are busy.
- There's no built-in editor or terminal, and Shuttle doesn't create worktrees, though it follows a session into one.
- Claude Code plugin mods aren't supported, since they're made for Claude Code's own interface. Sessions that start other
  sessions are Claude Code only.
- Shuttle tells you when there's a newer version, at the bottom of the sidebar. It never updates itself.
- Claude Code and Codex change often. Settings shows which versions you have and whether Shuttle was tested with them.

## Privacy

Shuttle has no account and no analytics. It checks Homebrew and GitHub for newer versions of the agents and of
Shuttle and fetches icons for your MCP servers, and the agents talk to Anthropic and OpenAI as they always have. [PRIVACY.md](PRIVACY.md) has the details,
including what Shuttle keeps on your Mac.

## Build it yourself

You'll need Xcode with Swift 6.2 or later. There are no third-party dependencies. This builds the app without a
developer certificate:

```bash
xcodebuild build -project Shuttle.xcodeproj -scheme Shuttle -configuration Release -derivedDataPath build/DD CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM=
```

You'll find it at `build/DD/Build/Products/Release/Shuttle Dev.app`. It's called Shuttle Dev and keeps its own settings,
so you can use it beside the released app. (`scripts/build.sh` makes the same app, signed with the project's own
certificate.)

Run the tests with:

```bash
swift test --package-path Packages
```

They don't need either agent, and the ones that would use your plan are skipped.

| Folder | What's in it |
|---|---|
| `Shuttle/` | The app itself: its window, notifications and settings |
| `Packages/` | Everything else: the core, the interface, and one engine each for Claude Code and Codex |
| `docs/` | [Implementation notes](docs/notes/implementation-notes.md), and [how Shuttle keeps up with new agent versions](docs/updating.md) |
| `scripts/` | Building, measuring, checking the installed agents, and [making a release](docs/releasing.md) |
| `website/`, `promo/` | The website and the film |

Found a bug or have an idea? [Open an issue](https://github.com/cpoteet/Shuttle/issues).

## License and credits

Shuttle is available under the [Apache License 2.0](LICENSE). It began with code from
[Clarc](https://github.com/ttnear/Clarc), which uses the same license. [NOTICE](NOTICE) has the details.

Shuttle is an independent app, not made by or affiliated with Anthropic or OpenAI. Claude Code is Anthropic's, and Codex
is OpenAI's.
