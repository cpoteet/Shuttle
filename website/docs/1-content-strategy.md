# Shuttle website: content strategy

2026-12-25, updated 2026-12-29.

## The short version

- **Open with why it exists:** Shuttle runs Claude Code and Codex without the weight of their desktop apps. In plain words, with measured numbers.
- **Then say what it does for you:** it puts the session that is waiting for you at the top, and you answer it with one key.
- **Prove it by letting people use it.** The opening is a working copy of the app, not a screenshot.
- **One main page, two small ones:** Home, What's new, Setup.
- **One action:** Download for Mac. On a phone it becomes "Send to my Mac", since nobody can install a Mac app there.
- **Some things must become true before launch.** They are listed at the end.

## Who comes, and what they ask

| Visitor | Arrives thinking | Needs, in this order | Leaves when |
|---|---|---|---|
| **New: runs several sessions** (the one we write for) | "Two of these were waiting on me for an hour." | What is it, does it work with what I have, can I trust it with approvals, what does it cost me in setup | It looks like another dashboard for running 20 agents |
| **New: uses one agent, casually** | "The terminal is fine, mostly." | A reason to switch, no lock-in, my old sessions still there | It asks for an account or a migration |
| **Comparing** | "How is this different from the Claude or Codex app, Conductor, T3 Code?" | A straight answer, including what it doesn't do | It dodges |
| **Current user** | "What changed? Is it safe to update Claude Code? How do I…?" | What's new, setup and keys, in one click from anywhere | It has to scroll past the pitch |

A current user should never have to read the home page. That is the case for the two extra pages.

## What the market says

I read twelve product pages and searched for comparisons on 2026-12-25; the nine closest are below. Vendor pages describe themselves, so features are self-reported.

| Product | Its opening line | Leads with | Can you try it on the page? |
|---|---|---|---|
| [Conductor](https://conductor.build) | "Run parallel coding agents on your Mac." | Isolated parallel workspaces | No |
| [Nimbalyst](https://nimbalyst.com) | "Manage your coding agents" | Side by side sessions, phone steering | No, screenshots |
| [T3 Code](https://t3.codes) | "The best way to manage your agents." | Any agent, any computer, your subscription | No, screenshots |
| [cmux](https://cmux.com) | "The open-source multiplexer for agentic work." | Terminals, notifications | **Yes, a tour** |
| [Clarc](https://github.com/ttnear/Clarc) (where Shuttle began) | "a native macOS workspace for Claude Code and OpenAI Codex" | Switching agents mid-conversation | No |
| [Claude Code](https://claude.com/product/claude-code) | "Hand Claude a bug fix, test, or multi-day migration." | Delegation, every surface | No |
| [Codex](https://openai.com/codex/) | "Build anything with Codex" | Teams, cloud, multi-agent | No |
| [Zed](https://zed.dev/agentic) | "AI coding at native speed" | Speed, agentic editing | No, video |
| [Warp](https://www.warp.dev) | "The software factory infrastructure platform" | Factories, governance | A diagram to drag |

What to take from it:

1. **"Parallel" is taken.** Most rivals sell *more agents at once*. The result of more agents is more things waiting for you, and nobody opens with that. Shuttle says it right under the headline, and the window below shows it.
2. **Almost nobody lets you touch the product.** Only cmux embeds a tour. Shuttle's interface is small and calm enough to rebuild in a page, so we do that.
3. **Requirements are buried**, usually in an FAQ. Shuttle needs a CLI, a Mac and a recent macOS. Saying so beside the button costs a few clicks and saves bad downloads.
4. **Proof is logos and quotes.** Shuttle has neither, and must not imply them. It has something rarer: measured numbers with a written method.
5. **Things to skip:** star counts, "trusted by", newsletter boxes, a pricing page with one price.

The strongest rivals are the vendors' own apps, which are free with the plan. Shuttle's answer is both agents in one window, and a small native app that does less and takes far less of the Mac. The page praises their interfaces and compares only what was measured.

## The message

**Position.** Shuttle is a Mac app for people who already use Claude Code or Codex and lose track of which session is waiting. One window sorts the sessions you run in it into Needs you, Working and Finished. Sessions running in a terminal or in the vendors' apps aren't watched, and the page says so.

**Headline.** *Claude Code and Codex, without the weight.* It names what Shuttle runs and gives the reason it exists, and the measured numbers back it up. The sentence under it adds the number and the waiting: *Shuttle is a small, native Mac app that runs both agents in one window, using about a sixth to a quarter of the memory of their desktop apps. When a session needs you, it moves to the top of the list, and you can approve it with a single keypress.*

Until 2026-12-29 the headline was "Don't lose the thread." It didn't say what Shuttle is, so it now closes the film, where the viewer has just seen what it means. Other headlines considered: "Claude Code and Codex. No bloat." (worn, and it can sound like a dig at the agents themselves), "Know which one needs you" (clear, less memorable; used lower down), "One calm window for Claude Code and Codex" (any rival could say it).

**Voice.** Plain and exact, written the way you'd explain Shuttle to a friend who codes. Calm and a little dry, never clipped. It names limits. No "supercharge", no "10x", no exclamation marks.

How that plays out on the page (updated 2026-12-28, after a pass that found the copy too rigid):

- **Write whole sentences.** Give a sentence a subject and a verb: "You only sign in once, in your browser", not "Once, in your browser." One short line for emphasis is fine; a run of them reads like a spec sheet.
- **Join ideas that belong together.** Use "and", "so", "because" and the odd parenthesis. Mix short and long sentences instead of stacking claims of the same length.
- **Use the words people use.** Contractions are welcome ("there's", "you'll"). Say "hover over", not "point at"; "CPU", not "processor"; "lets you know", not "gets hold of you"; "the Homebrew version", not "Homebrew's copy and no other".
- **Talk to the reader.** "You can answer short commands from the notification" reads better than a bare imperative or a sentence about the feature.
- **Say each limit once, where it matters,** and phrase it as information ("One caveat: …"), not as a disclaimer repeated in every section.
- **Keep first person rare.** The site speaks as Shuttle and to "you". Don't write "I" or "we" unless Chris asks for it.
- **Headings say what changed or what you get,** in plain words: "Codex asks before using an app", not "Apps that Codex wants to use ask first".
- **Make the changelog match itself.** Keep tenses consistent within an entry ("used to take 15%. Now it takes 0.6%").
- **Read it aloud.** If a line sounds like a form or a translation, rewrite it. Facts stay exact: soften the wording, never the claim.

## Which features lead

Ranked by how much each does for the reader day to day, not by how hard it was to build. Lightness is ranked as a feature here, but it is also the reason Shuttle exists, so it has the headline and its own section near the top.

| Rank | Feature | What we say | Where |
|---|---|---|---|
| 1 | Status area, "needs you" pill | You can see what's waiting without opening each session | Opening, then its own section |
| 2 | Approval cards with keys and notes | Answer with one keypress. Deny with a note | Opening demo |
| 3 | Both agents in one window | Same window, same keys, with the differences stated | Its own section |
| 4 | Changed files and diffs | See what a reply changed | Opening demo |
| 5 | Background tasks and plan usage | What is still running, and how much plan is left | Opening demo |
| 6 | Mac notifications, answers from them, and the Dock count | You can work on something else, and Shuttle gets hold of you | "Go work on something else" |
| 7 | Light on the Mac | A sixth to a quarter of the memory of the desktop apps, about a fifth to a quarter less than Terminal, and more processor than Terminal while a reply streams | "Something in between", second on the page |
| 8 | Search through conversations, and Run beside a command | Find what was said, and use what an agent gives you without a trip to the terminal | Opening demo, then the table of both agents |
| 9 | MCP servers per session | Yours are there, and connectors take no room until you want them. No numbers until they are measured on a released version | "It runs what you already have" |
| 10 | Fork and edit, side chat, sub-sessions | For people who are already interested | The table of both agents, and What's new |

Left off the home page: slash command tabs, folder order, title generation, drawings, model refresh, sessions without a folder, themes, unsent messages, worktrees, scheduled tasks and Artifacts. They are good, and they belong in What's new.

## How the page makes the case

Each part answers the next question a new visitor has.

| # | Part | Question it answers | Evidence |
|---|---|---|---|
| 1 | **Opening** with the live window | What is it? | The app, working, with something waiting for your answer |
| 2 | **Something in between** | Why does this exist, and what does it cost my machine? | The reason, then the same task in the Claude app, the Codex app, Terminal and Shuttle, with the case where Shuttle isn't lightest |
| 3 | **Go work on something else** | Do I have to watch it? | Drag a shuttle through an afternoon. When a session stops, a notification appears over your notes. Answer it there, or let Shuttle open, or ignore it and see the wait grow |
| 4 | **It runs what you already have** | Can I trust it, and can I leave? | The CLIs' own sign-in, history, settings and tools. No account, no analytics. What it does ask the network for |
| 5 | **Claude Code and Codex, same window** | Does it work with mine? | A short table with the gap left in |
| 6 | **Three steps, and not for you if** | What do I do? Is this the wrong tool? | Commands to copy, limits in plain words |

**Getting the download**
- The button is in the opening, in the header once the opening has scrolled away, and in the steps. Same words every time.
- Requirements sit beside it: Apple silicon, macOS 26 or later, and Claude Code or Codex **from Homebrew**. Shuttle doesn't use a copy installed another way, and that surprises people.
- The install step leads with [Homebrew's own Mac app](https://github.com/Homebrew/BrewUI), because Shuttle is for people who'd rather not work in a terminal. The command comes second. Signing in happens in Shuttle, so no step needs a terminal.
- No email field, no account, no pop-up.
- Most drop-off will come *after* the click, when someone has no CLI installed. So the button leads to Setup (`setup.html?download`), which starts the download of the latest release and says what to do meanwhile.

## One page or several?

| Page | For | Why it's separate |
|---|---|---|
| **Home** | New visitors | One argument in one scroll |
| **What's new** | Current users, and new ones checking for a pulse | Changes often so far, and can be linked from the app |
| **Setup** | Both | The step after Download, and the page to link from support: install, sign in, choose a folder, keys, a few answers, updating a CLI, removing Shuttle |

Not now: Pricing, Blog, Docs site, Compare pages, About. Each needs upkeep, and none answers a question the three pages don't. Privacy is a link to `PRIVACY.md` in the repository, so there is one text to keep right.

No user guide either. Visitors know the agents already, and the window explains itself. Setup has a short "Good to know" for what still surprises people. An answer that needs more than two sentences is a reason to fix the app.

## What we don't say, and why

| Tempting | Why not |
|---|---|
| "Free" or "open source" | The code is Apache 2.0, but the repository is private and no price is decided |
| "Nothing leaves your Mac" | The CLIs talk to their vendors, Shuttle asks Homebrew and GitHub for new versions at most every six hours and fetches the icons of MCP servers, and one view loads an icon font from the web. "No account, no analytics" is what the code supports |
| "Works the same with both" | Sub-sessions are Claude Code only |
| Quotes, user counts, logos | There are none |

The page also says Shuttle is independent of Anthropic and OpenAI, and uses their product names only as names.

## Must be true before launch

1. **A release to download**, notarized. macOS rejects today's build as unnotarized.
2. **A decision on price and source**, so the page can say one or the other.
3. **An Intel answer.** The current build is Apple silicon only.
4. **A support address.** The update notice and the privacy statement are done.
5. Worth checking: each vendor's terms and brand rules for an app that drives its CLI with a customer's plan.

## How we'd know it works

Without analytics on the page by default: downloads per release, and how many issues are about setup. If simple counting is added later: how many visitors answer the approval in the demo, and how many of those download.

## Second opinion

Fable read this and the product docs. What changed because of it:

- The promise covers only sessions run in Shuttle, and says so.
- The sentence under the headline is about answering, not about watching a dashboard.
- Trust moved up to third. Performance shrank to a band, and its number got its exact condition ("while an agent waits on a tool") with the streaming figure beside it.
- "Send now" is no longer a gap for Codex, which gets such messages at once.
- The Homebrew requirement sits beside the button. The vendors' own apps get a direct answer.

Not taken: softening "macOS rejects today's build". `spctl` said so on 2026-12-25: "rejected, source=Unnotarized Developer ID".

Still open, and only Chris can answer: who stands behind Shuttle, and whether it will be maintained. A skeptic will ask.
