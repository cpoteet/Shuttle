# The Shuttle promo

A 47 second film for social media and the website.

| Command | What it does |
|---|---|
| `promo/record-app.sh` | Builds the app from the files as they are, with staged agents, and records its window. The window shows for about 40 seconds |
| `promo/make.sh` | Writes the soundtrack and renders both films into `promo/films/`, never over an earlier one |
| `promo/make.sh feed` or `wide` | The same for one shape: 1080 × 1350 or 1920 × 1080 |
| `node promo/render.mjs feed --at 19,46` | Single beats as pictures, in `build/promo/look/` |
| `promo/share.sh` | Draws the picture a shared link shows, `website/assets/img/share.jpg`, from `share.html`. Needs only Chrome |

Needs Xcode, Node, `ffmpeg` and Google Chrome. The first run gets `playwright-core` from npm into `build/promo`. Run
`record-app.sh` once before `make.sh`.

- **Change the ending:** `words` at the top of `film.mjs`.
- **Change the words on the share image:** `share.html`, then `promo/share.sh`. The `og:image:alt` of the website's three pages repeats them.
- **Change the timing or the words on the way:** `timeline.mjs`. The picture and the music both follow it.
- **The pointer is drawn** by `film.mjs`, on the rows in the recording (`rows`). The rest of the sidebar's movement is the app's own.
- **The website's copies** are smaller, in `website/assets/film`. After a new render, `promo/web.sh` makes them again from the newest films.
- **The app in the film is the real one.** `app/PromoEngine.swift` plays five made-up sessions in place of the agents.
  The build is a copy in `build/promo/src`, with an identifier of its own, and leaves only its settings behind
  (`com.siolon.Shuttle.promo`). It records its own window, which needs no permission. macOS shows a recording badge in place of the window's
  three buttons, so `film.mjs` draws those back.
- **The music is synthesized** by `music.mjs`. `node promo/music.mjs build/promo/audio --stems` writes each part by itself.
