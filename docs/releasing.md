# Releasing Shuttle

A release can be small. When you've used a change yourself and the tests pass, it can go out, even if it's one fix.

## Numbers

`2026.12.3` is the third release of December 2026. The number says when a release came out, not how big it is, so there
is nothing to decide. `scripts/release.sh` picks it from the releases GitHub has. No file in the repository holds it: a
build gets it on the command line, and any other build says 0.1.0.

## News

`website/next.md` is the list of what people will notice in the next release. An entry goes in with the change it is
about, one or two sentences, so there is nothing to write on the day of a release. Fixes too small to notice stay out.
An entry with `Announcement` on a line of its own becomes a gold card at the top of the day of the release.

The release moves the list to `website/whats-new.html`, each entry under the day its heading was committed to `next.md`.
An entry that goes in later than its change gets the later day, and so does one whose heading is rewritten. With an
empty list the page stays as it is, and someone who comes from the notice reads that the update has small fixes only.
The release on GitHub always says the same thing: a link to that page.

## Making a release

1. Commit everything on `main`. The usual review comes before that commit, not here.
2. Run `scripts/release.sh`. It runs the tests, builds, signs, has Apple notarize the app, checks what someone would
   download, commits and pushes the news, leaves a draft on GitHub, and puts the notarized app in `/Applications`. It
   never quits an open Shuttle: if yours is open, quit it and run `scripts/install.sh --release`.
3. Publish the draft on GitHub, with **Set as the latest release** on. Shuttle tells people within about six hours of
   use.

Running the script is the go-ahead for its commit, which holds only `whats-new.html` and `next.md`, and for the push.
The script waits until the website shows the news before it says to publish, so the notice doesn't lead to an old page.
It stops when a file or commit changes here while it works, since the app would no longer match its commit.

To see whether it would build, run `scripts/release.sh --try`. It sends, commits and publishes nothing, and
leaves its app in `build/trial`, apart from the notarized one.

## What it needs

- The Developer ID certificate, and a notarytool login in the keychain. It uses the one named `quill-notary`, or the
  name in `SHUTTLE_NOTARY_PROFILE`.
- `gh`, signed in.
- The file on GitHub to be called `Shuttle.zip`: the app's Download link gets the latest release's file by that name.

## When something goes wrong

- **Before "Putting it on GitHub"** nothing has left the Mac but the copy Apple checked. Fix it and run the script
  again.
- **The website doesn't show the news.** The draft is there, but wait with publishing it. The Actions page on GitHub
  says what went wrong; once the page is right, publish the draft.
- **The draft isn't good.** Delete it on GitHub, fix the problem and run the script again. It uses the same number.
  News that was already moved stays on the page.
- **A published release is broken.** Fix it and release again. That is what the last digit is for.
