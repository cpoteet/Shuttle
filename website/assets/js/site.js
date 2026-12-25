(() => {
  const S = window.Shuttle;
  const { symbol } = S;
  const all = (selector) => [...document.querySelectorAll(selector)];

  // MARK: - Header
  const bar = document.querySelector("[data-bar]");
  all("[data-theme-toggle]").forEach((button) => {
    button.innerHTML = symbol("theme");
    button.addEventListener("click", () => {
      S.setTheme(S.isDark() ? "light" : "dark");
      S.weave(4, "back", S.isDark() ? "You turned the lights off" : "You turned the lights on");
    });
  });
  all("[data-sound]").forEach((button) => {
    button.innerHTML = `<span class="off">${symbol("soundOff")}</span><span class="on">${symbol("soundOn")}</span>`;
    button.addEventListener("click", () => {
      S.sound.isOn = !S.sound.isOn;
      button.setAttribute("aria-pressed", String(S.sound.isOn));
      [4, 3, 2, 1, 0].forEach((thread, i) => setTimeout(() => { S.pluck(thread, 0.9); if (S.sound.isOn) S.emit("nudge", { thread, force: 4 }); }, i * 90));
    });
  });
  const menu = document.querySelector("[data-menu]");
  if (menu) {
    menu.innerHTML = symbol("menu");
    const close = () => { bar.classList.remove("is-open"); menu.setAttribute("aria-expanded", "false"); };
    menu.addEventListener("click", () => menu.setAttribute("aria-expanded", String(bar.classList.toggle("is-open"))));
    document.getElementById("menu").addEventListener("click", close);
    document.addEventListener("keydown", (event) => { if (event.key === "Escape" && bar.classList.contains("is-open")) { close(); menu.focus(); } });
  }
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
      if (done) S.weave(2, "plain", "You copied a command");
      setTimeout(() => { button.innerHTML = symbol("copy"); button.setAttribute("aria-label", "Copy the command"); }, 1600);
    });
  });
  const pick = document.querySelector("[data-agent-pick]");
  if (pick) S.segmented(pick, (agent) => boxes.forEach((box) => write(box, commands[box.dataset.command][agent])));

  // MARK: - What's new, for the agent you use
  const newsPick = document.querySelector("[data-news-pick]");
  if (newsPick) S.segmented(newsPick, (agent) => {
    all("[data-for]").forEach((entry) => { entry.hidden = agent !== "both" && entry.dataset.for !== "both" && entry.dataset.for !== agent; });
    all("[data-date]").forEach((date) => { date.hidden = !date.querySelector("[data-for]:not([hidden])"); });
  });

  // MARK: - Reading weaves too
  const labels = { yours: [4, "You read what it runs"], agents: [3, "You compared both agents"], start: [2, "You read the three steps"], changes: [1, "You read what’s new"], setup: [0, "You read the setup"] };
  const reader = new IntersectionObserver((entries) => entries.forEach((entry) => {
    if (!entry.isIntersecting) return;
    const found = labels[entry.target.dataset.weave];
    if (found) S.weave(found[0], "plain", found[1], true);
    reader.unobserve(entry.target);
  }), { rootMargin: "-45% 0px -45%" });
  all("[data-weave]").forEach((section) => reader.observe(section));
})();
