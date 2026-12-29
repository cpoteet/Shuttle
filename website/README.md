# Shuttle website

Open `index.html` in a browser. There is no build step and nothing to install.

`.github/workflows/pages.yml` publishes the three pages and `assets` to GitHub Pages when they change on `main`. Nothing else in this folder goes on the web.

| | |
|---|---|
| `index.html`, `whats-new.html`, `setup.html` | The site. Download gets `Shuttle.zip` from the latest release on GitHub |
| `docs/1-content-strategy.md` | What the site says, to whom, and why |
| `docs/2-design-notes.md` | Why the site is the way it is, and what was tried and dropped |
| `next.md` | News waiting for the next release. `docs/releasing.md` in the repository says how it gets on the page |
| `PRODUCT.md`, `DESIGN.md` | Product facts and design system, in Impeccable's format |

Scripts: `ribbon.js` the opening's threads, `app.js` the working window, `demo.js` its made-up repos, sessions and runs, `symbols.js` its icons (written by `scripts/export-symbols.swift`), `day.js` the afternoon and the Mac beside it, `weigh.js` the comparison with other apps, `core.js` and `site.js` what the pages share.

Fonts: Tilt Warp and Figtree for the page. Inter and IBM Plex Mono stand in for Apple's fonts in the window on computers without them. All four are under the SIL Open Font License, in `assets/fonts`.

## Icons

Every icon on the site is one of Apple's SF Symbols, inside the window at the app's own sizes and weights. `swift scripts/export-symbols.swift` writes them to `assets/js/symbols.js` and needs poppler (`brew install poppler`). SwiftUI draws each symbol into a PDF, where it stays vector, and what lies behind another shape is cut away as geometry. The S marks, the weaves and the dashed circle of a step that hasn't started are Shuttle's own drawings, as in the app.
