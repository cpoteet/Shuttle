# How the Shuttle website came to be

2026-12-25. The process, the decisions, and what I'd think about differently.

The details live elsewhere: the [content strategy](1-content-strategy.md), the [wireframe](2-wireframe.md), and the [design direction](3-direction.md). This is the story that connects them.

![The opening](images/opening-3.png)

## The brief

Chris asked for three things in order: a content strategy, a wireframe, and an interactive prototype. The site should use the design and feel of the app, be innovative and possibly interactive, and surprise people with animation without tying much of it to scrolling. He then went for a walk and left the judgment calls to me.

## The process

### 1. Learn the product before the category

I read the specs, the implementation notes, the performance notes and the git history first, and checked claims against the code. That gave me two things.

- **An idea.** Shuttle is named after the part of a loom that carries thread. Sessions are threads. The icon is five of them. The app even has a rule for them: movement that repeats means an agent is working, and nothing else.
- **A list of things I couldn't say.** The repository is private, there is no release, macOS rejects the build as unnotarized, and no price is decided. So the site never says "free", "open source" or "nothing leaves your Mac", however much a landing page wants to.

### 2. Find the gap in the market

I read twelve product pages. Most competitors sell *more agents at once*. The result of more agents is more things waiting for you, and nobody opens with that. Almost nobody lets you try the product on the page, either.

Those two gaps became the site: lead with what is waiting, and make the window work.

Fable reviewed the strategy and made it more honest. The promise shrank to sessions you run in Shuttle, trust moved up, and a flattering CPU figure got its exact condition and its less flattering neighbor.

### 3. Wireframe as a real page

The wireframe is one responsive grey page, not three drawings. That is why it caught a real problem: on a phone, the list of sessions pushed the waiting approval out of view, and the approval is the whole point.

### 4. Build the loom

Five ideas carry the design.

| Idea | What it does for a visitor |
|---|---|
| The ribbon at the size of a painted wall | You remember the page, and the threads react to what you do in the window |
| A window that works | You approve something within seconds of arriving |
| Go work on something else | You see how Shuttle reaches you in another app, and cause the waiting yourself |
| Two threads for two agents | You see at a glance what works with both, and the one thing that doesn't |
| The cloth | What you did on the page becomes something you can keep |

It is plain HTML, CSS and JavaScript with nothing to install, which follows the app's own rule about third-party code.

### 5. Let others take it apart

| Who | What they were best at |
|---|---|
| Fable | Strategy and blunt critique. "The live window reads as a screenshot" led to the "Press 1" cue |
| Impeccable's finish reviewer | Comparing the build with my own stated intentions |
| Impeccable's motion reviewer | Going frame by frame. The cloth's shuttle laid no thread until it said so |
| Impeccable's documenter | Noticing a focus ring that was too faint, which the automated check doesn't look at |
| Codex, before the commit | Using the page like an impatient visitor. It found eleven real bugs |
| Chris | The things that matter most, below |

## What Chris changed

This is the part of the process that improved the site most.

1. **"Your examples treat it more like a chatbot and less like a coding agent."** One session was about buying a router. The work was folded into one grey line. Now you approve an edit by reading its diff, and you watch searches, edits and tests arrive one by one.
2. **The title bar was wrong.** Side chat and Activity belong to the window, so they stay in the corner while the panel opens beneath them. The sidebar button was missing.
3. **Use the real icons.** I had drawn my own and then kept some of them out of caution. The real ones look better, and the legal question is his to settle.
4. **"Thread" was overworked.** A copy review raised it and Chris asked what I'd do. The word now means one thing, a session, and appears in three places on the home page: the headline, the afternoon and the cloth.

![The window, with the app's own icons and title bar](images/window-5.png)

**The next day** he went through the page as a visitor. His reason for making Shuttle was buried, so it became the second section, with numbers measured that evening. The cloth, the sound and the hint in the ribbon went, because he had to ask what each was for. And the demo stopped inventing things: Shuttle has no suggested prompts, so the page doesn't either. The list is in the [design direction](3-direction.md).

## Decisions worth remembering

| Decision | Why | What it costs |
|---|---|---|
| Lead with waiting, not with speed or scale | It is what Shuttle does and rivals don't say | People looking for twenty parallel agents will leave. That is fine |
| Rebuild the window in the page | Trying beats reading | Two versions of the interface to keep in step |
| "Don't lose the thread." | Only Shuttle can own it | On its own it could belong to a chat app, so the line under it has to do the explaining |
| Say who it's wrong for | It earns trust, and saves bad downloads | A few clicks |
| Say where Terminal beats Shuttle | A comparison that only flatters isn't believed | A less impressive chart |
| Three pages, no more | Each extra page needs upkeep | No comparison pages for search engines to find |
| Follow the Mac's light or dark setting | The app does | Every color twice, every check twice |
| Real SF Symbols | They look right | A license question before publishing |

**Suggestions I turned down:** a one-line headline on wide screens, which would have squeezed the ribbon into an ornament, and cutting the 167 threads. Both were reasonable. The second is a matter of taste, and I kept it partly because brushing the threads is fun.

## What I got wrong

- **I polished before I questioned.** I put great care into motion and color while the examples inside the window told the wrong story. None of the reviews caught it either: they looked at how the page worked, and nobody asked whether developers would recognize their day in it.
- **I trusted my memory of the app.** The title bar was right there in a screenshot I had already opened.
- **I called two things bugs that weren't.** A recording kept dying after 31 seconds, and I first said the page froze. A blank page died the same way. The test browser was at fault. I should have tried the blank page first.
- **My own checks were too kind.** All 57 passed while Codex found eleven ways to break the window, such as Escape in the search field turning down an edit. I had tested the paths I designed, not the ones people take.
- **I overloaded the Mac** by running too many test browsers at once, and then read the failures as real.
- **I wrote a claim my own notes contradicted**, that Codex reads mid-task messages "at once".

## Reflection

The site ended up the way it did because the app already knew what it was. The name, the icon and the rule about movement were there before I started, and they agree with each other. Most of my good decisions were really about noticing that and staying out of its way. The page would be much weaker for a product with a nice logo and no idea behind it.

The strongest parts are the ones where the metaphor does a job. A thread that moves only while an agent works tells you something. A dotted line that gets longer while nobody answers tells you something. The weakest moments came whenever I liked the metaphor for its own sake, which is how one word ended up with four meanings.

Honesty turned out to be a design tool. Leaving out what wasn't true removed most of the furniture of a landing page: logos, quotes, stars, a price. What was left had to be the product, so the product had to work on the page.

And the biggest lesson is about who is looking. The reviewers made the site better at being what I intended. Chris made it better at being Shuttle. Only someone who uses the thing every day could say "that isn't what this is", and next time I'd ask for that look much earlier, before the polish.

## Still open

- **A release to download**, notarized, and a way to update it.
- **Decisions only Chris can make:** price, whether the source is public, an Intel version, and who stands behind Shuttle.
- **The SF Symbols license**, and each vendor's rules for apps that drive their command line tools.
- **Real devices.** The phone layout was tested in a simulated phone, not on one.
- **Short screens.** The Allow button can sit below the fold. The number keys wait until it is in view.
- **A review of the current version.** The design reviews came before the coding examples, the new title bar and the final icons. Codex read the code of the final version, not its design.
- **Lasting tests.** 57 checks click through the page, but the scripts for them were temporary and aren't in the repository.
