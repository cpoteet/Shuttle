# Shuttle website (prototype)

Open `index.html` in a browser. There is no build step and nothing to install.

| | |
|---|---|
| `index.html`, `whats-new.html`, `setup.html` | The prototype |
| `docs/1-content-strategy.md` | What the site says, to whom, and why |
| `docs/2-wireframe.md`, `wireframe/index.html` | Layout at three widths |
| `docs/3-direction.md` | Look, motion, references, what the critiques changed |
| `docs/4-process.md` | How the site came to be, the decisions, and a reflection |
| `PRODUCT.md`, `DESIGN.md` | Product facts and design system, in Impeccable's format |

Scripts: `ribbon.js` the opening's threads, `app.js` the working window, `demo.js` its made-up repos, sessions and runs, `symbols.js` its icons (written by `scripts/export-symbols.swift`), `day.js` the afternoon, `field.js` the 167 threads, `cloth.js` the cloth and the header's swatch, `core.js` and `site.js` what the pages share.

To start with an empty cloth again: `localStorage.removeItem("shuttle-cloth")` in the browser's console.

Fonts: Tilt Warp and Figtree, both under the SIL Open Font License, in `assets/fonts`.
