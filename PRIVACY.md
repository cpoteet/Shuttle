# Privacy

Last updated: December 29, 2026

Shuttle has no account, no analytics and no server of its own. Nothing you type or open in it is sent to its developer.

Shuttle does run Claude Code and Codex, which talk to Anthropic and OpenAI, and it makes a few small requests itself.
This page covers both, along with what Shuttle keeps on your Mac.

## What the agents send

Shuttle runs the `claude` and `codex` commands installed on your Mac, with your own sign-in. Your messages, your
attachments and whatever the agents read while they work go from those commands to Anthropic or OpenAI, just as they do
in a terminal. The agents can also use the web and any MCP servers you've connected.

Shuttle also asks the agent for a short title when you start a session, so the beginning of the conversation is used for
that too. And it starts the agents in the background to read your models, commands and MCP servers and how much of your
plan is left, so they can contact Anthropic or OpenAI before you've sent anything.

What happens to that data depends on your plan and settings with each company:

- [Anthropic's privacy policy](https://www.anthropic.com/legal/privacy)
- [OpenAI's privacy policy](https://openai.com/policies/privacy-policy/)

## What Shuttle requests itself

| Request | When | What it includes |
|---|---|---|
| Homebrew (`formulae.brew.sh`), for the newest version of Claude Code and Codex | At most every six hours, when you switch to Shuttle | The name of the package |
| GitHub (`api.github.com`), for the newest version of Shuttle | At most every six hours, when you switch to Shuttle | Nothing beyond the request itself |
| Icons for your MCP servers, from the address a server gives for its icon or from its own website. Claude's Artifacts and the ChatGPT apps use `claude.ai` and `chatgpt.com` | When a list of servers or a sign-in card is on screen. Icons are kept for 30 days | Nothing beyond the request for the page or the picture |

If a site is down or you're offline, Shuttle checks for updates again the next time you switch to it.

These requests carry no cookies and nothing about you or your sessions. As with any request on the internet, the site
sees your IP address.

Some things open in your browser, which then makes its own requests: links you click, sign-in pages for MCP servers, and
drawings an agent made. A drawing can load an icon font from `cdn.jsdelivr.net`, and anything else the agent put in it.

## What Shuttle keeps on your Mac

Shuttle keeps its own files in `~/Library/Application Support/Shuttle`:

- your list of projects, and the names and settings of your sessions, including the names of sessions in the Claude app
- a search index with the text of your conversations
- messages you haven't sent yet
- copies of pictures you paste or attach, which are removed the next time Shuttle opens unless an unsent message uses them
- copies of pictures that a reply shows from a temporary folder, so they're still there after a restart. They're removed
  when you delete the session in Shuttle, or once you haven't opened it for 180 days
- background tasks, plan usage, and the models and MCP servers your agents offer
- the output of commands you run from a reply, which is removed when you quit
- when it last checked for updates, and what it found
- which folders you said to trust, or not to, when Shuttle asked about their own settings for Claude Code
- the names of any messages from the agents that Shuttle didn't recognize, without their content

Files made in a session without a folder can be there too, in `No Folder`. Pictures and drawings from your sessions are
also written to macOS's temporary folder, and preferences like the theme are in macOS's own settings for the app. While
a Codex session runs, a copy of your project's files as git stores them is in the temporary folder too, so Shuttle can
show what a command changed. It's removed when the session ends.

None of this is encrypted by Shuttle, so it's as private as your Mac account.

The sessions themselves belong to Claude Code and Codex, which keep them in `~/.claude` and `~/.codex`. Shuttle reads
them from there, along with which folders you've trusted in Claude Code (`~/.claude.json`), and changes them only when you ask: deleting a session moves Claude Code's files for it to the Trash
or archives the Codex thread, and a new name is saved by the agent.

Two of your own settings files can change, and only when you ask. Turning Claude's connectors on removes
`disableClaudeAiConnectors` from `~/.claude/settings.json` if it's there, and Shuttle tells you before it does. If you
choose to keep the connectors out of Terminal, Shuttle adds one line to your `~/.zshrc`.

## Deleting your data

Drag Shuttle to the Trash, then delete `~/Library/Application Support/Shuttle`. If you used sessions without a folder,
look in its `No Folder` first for anything you want to keep.

To remove the preferences too, run this in Terminal:

```bash
defaults delete com.siolon.Shuttle
```

Your sessions aren't touched, and they still open in the terminal.

## The download and the website

Shuttle's downloads, issues and website are hosted by GitHub, which handles visitors' data under
[its own privacy statement](https://docs.github.com/en/site-policy/privacy-policies/github-general-privacy-statement).

## Changes and questions

If Shuttle starts requesting or keeping something new, this page will say so, and its history is in the repository. For
questions, [open an issue](https://github.com/cpoteet/Shuttle/issues).
