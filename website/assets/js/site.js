(() => {
  const S = window.Shuttle;
  const { symbol } = S;
  const all = (selector) => [...document.querySelectorAll(selector)];

  // MARK: - Header
  const bar = document.querySelector("[data-bar]");
  const main = document.querySelector("[data-main-download]");
  if (main) new IntersectionObserver(([entry]) => bar.classList.toggle("is-past", !entry.isIntersecting && entry.boundingClientRect.top < 80), { rootMargin: "-64px 0px 0px" }).observe(main);

  // MARK: - A phone can't install a Mac app, so it sends the link
  const isPhone = /iPhone|iPad|Android/.test(navigator.userAgent) || (navigator.maxTouchPoints > 1 && matchMedia("(pointer: coarse)").matches);
  if (isPhone) all("[data-download]").forEach((link) => {
    const label = link.querySelector("span");
    label.textContent = "Send to my Mac";
    link.addEventListener("click", async (event) => {
      event.preventDefault();
      const url = new URL("setup.html", location.href).href;
      if (navigator.share) { try { await navigator.share({ title: "Shuttle for Mac", url }); } catch {} return; }
      label.textContent = (await S.copyText(url)) ? "Link copied" : "Copy didn’t work";
      setTimeout(() => { label.textContent = "Send to my Mac"; }, 2200);
    });
  });

  // MARK: - The download starts on the setup page, once
  if (location.search === "?download") {
    history.replaceState(null, "", "setup.html#download");
    if (!isPhone) {
      const top = document.querySelector("#download");
      top.classList.add("is-arriving");
      location.assign(top.querySelector(".on-arrival a").href);
    }
  }

  // MARK: - The film, loaded only when asked for
  const filmBox = document.querySelector("[data-film-box]");
  if (filmBox) {
    const film = filmBox.querySelector("video");
    const close = filmBox.querySelector("[data-film-close]");
    close.innerHTML = symbol("close");
    document.querySelector("[data-film]").addEventListener("click", (event) => {
      event.preventDefault();
      const shape = matchMedia("(max-width: 699px)").matches ? "tall" : "wide";
      film.poster = `assets/film/shuttle-${shape}.jpg`;
      film.src = `assets/film/shuttle-${shape}.mp4`;
      filmBox.showModal();
      if (!S.still.matches) film.play().catch(() => {});
    });
    close.addEventListener("click", () => filmBox.close());
    filmBox.addEventListener("click", (event) => { if (event.target === filmBox) filmBox.close(); });
    filmBox.addEventListener("keydown", (event) => event.stopPropagation());
    filmBox.addEventListener("close", () => { film.pause(); film.removeAttribute("src"); film.load(); });
  }

  // MARK: - Commands to copy
  const commands = {
    install: { both: "brew install --cask claude-code@latest codex", claude: "brew install --cask claude-code@latest", codex: "brew install --cask codex" },
    login: { both: "claude auth login && codex login", claude: "claude auth login", codex: "codex login" },
    update: { both: "brew upgrade --cask claude-code@latest codex", claude: "brew upgrade --cask claude-code@latest", codex: "brew upgrade --cask codex" },
  };
  const boxes = all("[data-command]");
  // Breaks only between words; the text to copy stays as it is.
  const write = (box, command) => { box.querySelector("code").innerHTML = command.split(" ").map((word) => `<span>${word.replaceAll("&", "&amp;")}</span>`).join(" "); };
  boxes.forEach((box) => {
    write(box, box.querySelector("code").textContent);
    const button = document.createElement("button");
    button.type = "button";
    button.className = "icon-button";
    button.setAttribute("aria-label", "Copy the command");
    button.innerHTML = symbol("copy");
    box.append(button);
    button.addEventListener("click", async () => {
      const done = await S.copyText(box.querySelector("code").textContent);
      button.innerHTML = symbol(done ? "copied" : "notCopied");
      button.setAttribute("aria-label", done ? "Copied" : "Copy didn’t work");
      setTimeout(() => { button.innerHTML = symbol("copy"); button.setAttribute("aria-label", "Copy the command"); }, 1600);
    });
  });
  const pick = document.querySelector("[data-agent-pick]");
  if (pick) S.segmented(pick, (agent) => {
    boxes.forEach((box) => write(box, commands[box.dataset.command][agent]));
    all("[data-picked]").forEach((part) => { part.hidden = !part.dataset.picked.split(" ").includes(agent); });
  });

  // MARK: - What's new since the version you have
  const have = location.hash.match(/^#from=(\d+)\.(\d+)\.(\d+)$/)?.slice(1).map(Number);
  const isNew = (entry) => {
    const release = entry.dataset.release?.split(".").map(Number);
    const place = release?.findIndex((part, i) => part !== have[i]) ?? -1;
    return place >= 0 && release[place] > have[place];
  };
  const line = document.createElement("p");
  line.className = "have-it";
  const placeLine = () => {
    line.remove();
    const entries = all(".dates article"), shown = entries.filter((entry) => !entry.hidden);
    const old = shown[shown.findLastIndex(isNew) + 1];
    if (!old) return;
    line.textContent = entries.some(isNew) ? "You already have everything below."
      : "This update has small fixes only. You already have everything below.";
    const day = old.closest("[data-date]");
    if (old === day.querySelector("article:not([hidden])")) day.before(line); else old.before(line);
  };
  if (have) placeLine();

  // MARK: - What's new, for the agent you use
  const newsPick = document.querySelector("[data-news-pick]");
  if (newsPick) S.segmented(newsPick, (agent) => {
    all("[data-for]").forEach((entry) => { entry.hidden = agent !== "both" && entry.dataset.for !== "both" && entry.dataset.for !== agent; });
    all("[data-date]").forEach((date) => { date.hidden = !date.querySelector("[data-for]:not([hidden])"); });
    if (have) placeLine();
  });
})();
