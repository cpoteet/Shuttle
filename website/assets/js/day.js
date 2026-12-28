(() => {
  const S = window.Shuttle;
  const host = document.querySelector("[data-day-chart]");
  if (!host) return;
  const find = (name) => document.querySelector(`[data-${name}]`);
  const says = find("day-says");
  const total = find("day-total");
  const hint = find("day-hint");
  const desk = find("desk");
  const { icon, symbol } = S;
  const escape = (text) => text.replace(/[&<>]/g, (sign) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;" })[sign]);

  // Minutes from 1:00 PM. An agent works, asks, and stays where it is until someone answers.
  const START = 13 * 60;
  const END = 180;
  const command = (label, run, why, says) => ({ label, run, why, says });
  const edit = (label, file, says) => ({ label, file, says });
  const day = [
    { name: "Fix logout on token refresh", folder: "storefront", agent: "Claude Code", at: 0, works: [14, 30, 22], answers: [{ at: 17 }, { at: 58 }],
      asks: [command("npm install", "npm install --save-dev msw", "Install the mock server", "The test needs a package that isn’t installed yet."), command("git push", "git push", "Push the fix to origin", "Fixed, and the failing test passes. Ready to push.")],
      reply: "Pushed. Parallel requests now wait for the same refresh, and all 14 tests pass." },
    { name: "Invoices dated a day early", folder: "web-app", agent: "Codex", at: 40, works: [18, 44, 16], answers: [{ at: 62 }],
      asks: [edit("Edit date.ts", "invoiceDate", "The date is read as midnight UTC, which is the day before in the US."), command("git push", "git push", "Allow pushing the date fix?", "The date is built from its parts now, and the tests pass. Ready to push.")],
      reply: "Pushed. Invoices show the right day in every time zone I tried." },
    { name: "Speed up the e2e suite", folder: "api", agent: "Claude Code", at: 20, works: [35, 38, 14], answers: [{ at: 74 }],
      asks: [command("docker compose up", "docker compose up -d db", "Start the test database", "Each test worker needs its own database, so I have to start Postgres."), command("git push", "git push", "Push the faster test setup", "All 214 tests pass with four workers. Ready to push.")],
      reply: "Pushed. Each worker has its own database now, and all 214 tests pass." },
    { name: "Port the importer to async", folder: "ingest", agent: "Codex", at: 5, works: [84, 30], answers: [],
      asks: [edit("Edit cli.py", "cli", "The reader is async now, so the command line has to run it that way.")],
      reply: "The importer fetches 20 files at a time. The command line takes the same arguments." },
    { name: "Prune merged branches", folder: "dotfiles", agent: "Claude Code", at: 70, works: [24, 12], answers: [],
      asks: [command("git branch -d", "git branch -d fix-login", "Delete the merged branch", "It’s merged into main, so it can go.")],
      reply: "The branch is gone. Nothing unmerged was touched." },
  ];
  day.forEach((session, thread) => { session.thread = thread; });

  let minute = 100;
  let opened = null;
  let hasAnswered = false;
  let hasRepliedInApp = false;
  let glide = 0;
  let size = { width: 0 };
  let known = new Set();

  const read = (session) => {
    const parts = [];
    let at = session.at;
    if (minute < at) return { session, parts, kind: "none" };
    for (let i = 0; i < session.works.length; i++) {
      const stop = at + session.works[i];
      parts.push({ from: at, to: Math.min(minute, stop) });
      if (minute < stop) return { session, parts, kind: "works", since: at };
      if (i === session.works.length - 1) return { session, parts, kind: "done", since: stop };
      const answer = session.answers[i];
      parts.push({ from: stop, to: answer?.at ?? minute, ask: session.asks[i] });
      if (!answer) return { session, parts, kind: "waits", since: stop, ask: session.asks[i], turn: i };
      if (answer.isNo) return { session, parts, kind: "denied", since: answer.at, ask: session.asks[i] };
      at = answer.at;
    }
  };
  const readAll = () => day.map(read);
  const of = (state, kind) => state.filter((one) => one.kind === kind).sort((a, b) => a.since - b.since);

  const clock = (value) => {
    const all = START + Math.round(value);
    return `${((Math.floor(all / 60) + 11) % 12) + 1}:${String(all % 60).padStart(2, "0")}`;
  };
  const span = (value) => {
    const whole = Math.round(value);
    return whole < 60 ? `${whole} min` : `${Math.floor(whole / 60)} h ${whole % 60 ? `${whole % 60} min` : ""}`.trim();
  };
  const ago = (value) => (value < 1 ? "now" : value < 60 ? `${Math.round(value)}m` : `${Math.floor(value / 60)}h`);
  const isTouch = matchMedia("(hover: none)").matches;

  // MARK: - The threads
  const make = (name, attributes = {}) => {
    const element = document.createElementNS("http://www.w3.org/2000/svg", name);
    Object.entries(attributes).forEach(([key, value]) => element.setAttribute(key, value));
    return element;
  };
  const svg = make("svg");
  const drawn = make("g", { "aria-hidden": "true" });
  const string = make("path", { stroke: "#fff6e6", "stroke-width": 2 });
  const handle = make("g", { class: "handle", tabindex: 0, role: "slider", "aria-label": "Time of day", "aria-valuemin": 0, "aria-valuemax": END });
  handle.innerHTML = `<g class="body">
    <path class="boat" d="M-74 0C-52 -25 -30 -27 0 -27S52 -25 74 0C52 25 30 27 0 27S-52 25 -74 0Z" fill="#f5e6c8"/>
    <g fill="none" stroke-width="3">${S.light.slice(0, 4).map((color, i) => `<path d="M-56 ${-4.5 + i * 3}H-38M38 ${-4.5 + i * 3}H56" stroke="${color}"/>`).join("")}</g>
    <text class="now" y="8"></text><rect x="-90" y="-46" width="180" height="92" fill="transparent"/></g>`;
  svg.append(drawn, string, handle);
  host.append(svg);

  const measure = () => {
    const width = host.clientWidth;
    const wrap = document.querySelector(".day .wrap");
    const side = wrap.getBoundingClientRect().left + parseFloat(getComputedStyle(wrap).paddingLeft);
    const base = { width, from: side, to: width - side };
    size = width < 700
      ? { ...base, isSmall: true, height: 348, first: 66, gap: 52, high: 8, turn: 20, thick: 5 }
      : { ...base, height: 408, first: 84, gap: 62, high: 13, turn: 34, thick: 6 };
    svg.setAttribute("viewBox", `0 0 ${width} ${size.height}`);
    svg.style.height = `${size.height}px`;
    draw();
  };
  const along = (value) => size.from + ((size.to - size.from) * value) / END;

  const wave = (from, to, middle, index) => {
    const start = along(from);
    const end = along(to);
    let path = "";
    for (let a = start; ; a = Math.min(end, a + 1.5)) {
      const edge = Math.min(1, (a - start) / 12, (end - a) / 12);
      path += `${path ? "L" : "M"}${a.toFixed(1)} ${(middle + size.high * edge * Math.sin(((a - start) / size.turn) * 2 * Math.PI + (index % 2) * Math.PI)).toFixed(1)}`;
      if (a >= end) return path;
    }
  };

  const draw = () => {
    if (!size.width) return;
    const state = readAll();
    const parts = [];
    const now = along(minute);
    for (let hour = 0; hour <= 3; hour++) parts.push(`<text x="${along(hour * 60)}" y="22" text-anchor="${hour === 0 ? "start" : hour === 3 ? "end" : "middle"}">${clock(hour * 60)}</text>`);
    state.forEach((one, index) => {
      const { session } = one;
      const middle = size.first + size.gap * index;
      const color = S.dark[session.thread];
      const last = one.parts.at(-1);
      parts.push(`<path d="M-20 ${middle}H${along(session.at)}M${last ? along(last.to) : along(session.at)} ${middle}H${size.width + 20}" stroke="${color}" stroke-width="2" stroke-opacity=".32" fill="none"/>`);
      one.parts.forEach((part) => {
        if (!part.ask) {
          parts.push(`<path d="${wave(part.from, part.to, middle, index)}" stroke="${color}" stroke-width="${size.thick}" stroke-linecap="round" stroke-linejoin="round" fill="none"/>`);
          return;
        }
        const from = along(part.from);
        const to = along(part.to);
        parts.push(`<path d="M${from} ${middle}H${to}" stroke="${color}" stroke-width="3" stroke-dasharray="1 8" stroke-linecap="round" fill="none"/><circle cx="${from}" cy="${middle}" r="${size.isSmall ? 5 : 6.5}" fill="${color}"/>`);
        const isOpen = one.kind === "waits" && part === last;
        const label = `waited ${span(part.to - part.from)}`;
        const nameEnds = size.from + session.name.length * 7.9;
        if (!isOpen && !size.isSmall && to - from > 104 && (from + to) / 2 - label.length * 3.5 > nameEnds) parts.push(`<text class="wait" x="${(from + to) / 2}" y="${middle - 11}" text-anchor="middle">${label}</text>`);
      });
      parts.push(`<text class="name" x="${size.from}" y="${middle - (size.isSmall ? 15 : 23)}">${session.name}</text>`);
      if (one.kind === "waits" && !size.isSmall && size.width - now > 230) parts.push(`<text class="ask" x="${now + 14}" y="${middle - 9}" fill="${color}">“${one.ask.label}”?</text>`);
    });
    drawn.innerHTML = parts.join("");
    string.setAttribute("d", `M${now} 36V${size.height - 36}`);
    const scale = size.isSmall ? 0.76 : 1;
    handle.querySelector(".body").setAttribute("transform", `translate(${Math.max(80 * scale, Math.min(size.width - 80 * scale, now))} ${size.height - 28}) scale(${scale})`);
    handle.querySelector(".now").textContent = clock(minute);
    handle.setAttribute("aria-valuenow", String(Math.round(minute)));
    tell(state);
    show(state);
  };

  // MARK: - The sentence
  const nextStep = (state, waits) => {
    if (opened !== null) {
      const { kind } = state[opened];
      if (kind === "waits") return hasAnswered ? "Answer it, or go back to your notes." : "Allow it, and its thread starts weaving again.";
      return `${isTouch ? "Tap" : "Click"} your notes to go back to them.`;
    }
    if (minute === END) return "Drag the shuttle back to try the afternoon again.";
    if (!waits.length) return "Drag the shuttle on and see who asks next.";
    if (hasAnswered) return "Answer the next one, or drag on and see how long it waits.";
    if (!waits.at(-1).ask.run) return `${isTouch ? "Tap" : "Click"} the notification to see the change.`;
    return isTouch ? "Tap Options on the notification, then Allow." : "Hover over the notification, then choose Options and Allow.";
  };

  const count = ["No", "One", "Two", "Three", "Four", "Five"];
  const tell = (state) => {
    const waits = of(state, "waits");
    const works = of(state, "works");
    const isOver = state.every((one) => ["done", "denied"].includes(one.kind));
    const waited = state.flatMap((one) => one.parts).reduce((sum, part) => sum + (part.ask ? part.to - part.from : 0), 0);
    let text = `At ${clock(minute)}, `;
    if (isOver) text += state.some((one) => one.kind === "denied") ? "nothing is running any more." : "everything is done.";
    else if (waits.length) text += `<b>${count[waits.length].toLowerCase()} ${waits.length === 1 ? "session needs" : "sessions need"} you</b>.`;
    else text += `nothing needs you. ${count[works.length]} ${works.length === 1 ? "session is" : "sessions are"} working.`;
    says.innerHTML = text;
    total.textContent = `Waited for answers so far: ${span(waited)}`.replace(/(\d) /g, "$1\u00a0");
    hint.textContent = nextStep(state, waits);
    handle.setAttribute("aria-valuetext", says.textContent);
  };

  // MARK: - The Mac
  const notes = [
    ["Staying signed in.", "If two tabs refreshed your session at the same moment, one of them could log you out. They now share one refresh, so that no longer happens."],
    ["Invoice dates.", "Customers in the US could see invoices dated a day early. The date on the page is now the date on the invoice, wherever you open it."],
    ["Faster imports.", "Files are fetched side by side instead of one after another. The command and its options are the same, so your scripts don’t need to change."],
    ["Thank you", "to everyone who sent logs. They made the first two easy to find."],
  ].map(([lead, rest]) => ({ lead, words: `${lead} ${rest}`.split(" "), bold: lead.split(" ").length }));
  const words = notes.reduce((sum, note) => sum + note.words.length, 0);

  desk.innerHTML = `
    <div class="desk-menu" aria-hidden="true"><b>Notes</b><span>File</span><span>Edit</span><span>View</span><time></time></div>
    <div class="desk-note" aria-hidden="true"><div class="lights"><span></span><span></span><span></span></div><h4>Release notes for 2.4</h4><div class="desk-text"></div></div>
    <div class="desk-banners"></div>
    <div class="desk-dock"><i></i><i></i><i></i><i></i><button type="button" data-dock><img src="assets/img/favicon.png" width="44" height="44" alt=""><b></b></button></div>
    <div class="window desk-shuttle" role="group" aria-label="Shuttle" hidden></div>`;
  const inDesk = (selector) => desk.querySelector(selector);
  const banners = inDesk(".desk-banners");
  const dock = inDesk("[data-dock]");
  const app = inDesk(".desk-shuttle");
  const weave = icon('<path d="M1 8c2.3-6 4.7-6 7 0s4.7 6 7 0" stroke="var(--t1)"/><path d="M1 8c2.3 6 4.7 6 7 0s4.7-6 7 0" stroke="var(--t3)"/>', 16, 2);

  const write = () => {
    let left = Math.round((words * minute) / END);
    inDesk(".desk-text").innerHTML = notes.map((note) => {
      if (left <= 0) return "";
      const part = note.words.slice(0, left);
      left -= note.words.length;
      return `<p><strong>${part.slice(0, note.bold).join(" ")}</strong> ${part.slice(note.bold).join(" ")}${left <= 0 ? '<span class="caret"></span>' : ""}</p>`;
    }).join("");
  };

  const banner = ({ one, key }, i) => {
    const { session, kind, ask } = one;
    const text = kind === "done" ? `<span>${session.agent} finished.</span>`
      : ask.run ? `<strong>${session.agent} needs your approval</strong><span>${ask.run}</span><span>${ask.why}</span>`
      : `<span>${session.agent} needs your approval.</span>`;
    return `<div class="banner${known.has(key) ? "" : " is-new"}" style="--i:${i}" ${i ? "inert" : ""}>
      <button type="button" class="banner-open" data-notice="${session.thread}"><img src="assets/img/favicon.png" width="34" height="34" alt=""><strong>${session.name}</strong><time></time>${text}</button>
      ${kind === "waits" && ask.run ? `<button type="button" class="banner-options" data-options aria-haspopup="menu" aria-expanded="false">Options ${symbol("down")}</button>
      <div class="banner-menu" role="menu" aria-label="Options" hidden><button type="button" role="menuitem" data-reply="allow" tabindex="-1">Allow</button><button type="button" role="menuitem" data-reply="deny" tabindex="-1">Deny</button></div>` : ""}</div>`;
  };
  const focusNext = () => (banners.querySelector(".banner:not([inert]) button") ?? handle).focus({ preventScroll: true });
  const openMenu = (isOpen, focuses = true) => {
    const button = inDesk("[data-options]");
    if (!button || (button.getAttribute("aria-expanded") === "true") === isOpen) return;
    button.setAttribute("aria-expanded", String(isOpen));
    inDesk(".banner-menu").hidden = !isOpen;
    if (focuses) (isOpen ? inDesk("[data-reply]") : button).focus({ preventScroll: true });
  };

  const show = (state) => {
    const waits = of(state, "waits");
    inDesk(".desk-menu time").textContent = `${clock(minute)} PM`;
    write();
    inDesk("[data-dock] b").textContent = waits.length || "";
    dock.setAttribute("aria-label", waits.length ? `Shuttle in the Dock, ${waits.length} waiting` : "Shuttle in the Dock");

    const notices = state
      .filter((one) => one.kind === "waits" || (one.kind === "done" && minute - one.since < 12 && !one.session.isSeen))
      .sort((a, b) => b.since - a.since)
      .map((one) => ({ one, key: `${one.session.thread}-${one.turn ?? "done"}` }));
    const shown = notices.slice(0, 3);
    const signature = shown.map((notice) => notice.key).join();
    if (banners.dataset.shown !== signature) {
      const hadFocus = banners.contains(document.activeElement);
      banners.dataset.shown = signature;
      banners.innerHTML = shown.map(banner).join("");
      if (hadFocus) focusNext();
    }
    banners.querySelectorAll("time").forEach((time, i) => { time.textContent = ago(minute - shown[i].one.since); });
    known = new Set(notices.map((notice) => notice.key));

    const isOpen = opened !== null;
    desk.classList.toggle("is-open", isOpen);
    banners.inert = isOpen;
    app.hidden = !isOpen;
    if (isOpen) showApp(state, waits);
  };

  const broader = (session, ask) => {
    if (session.agent === "Codex") return `Allow for this session: ${ask.file ? "edits to these files" : "this exact command"}`;
    return ask.file ? "Allow and switch to Accept edits" : `Allow for this session: <code>${ask.run}</code>`;
  };
  const showApp = (state, waits) => {
    const one = state[opened];
    const { session } = one;
    const works = of(state, "works");
    const row = (item) => `<button type="button" class="status ${item.session === session ? "is-current" : ""}" data-notice="${item.session.thread}"><span class="lead-icon">${item.kind === "waits" ? symbol("shield") : weave}</span><span class="name">${item.session.name}</span><time>${ago(minute - item.since)}</time><span class="why">${item.kind === "waits" ? "Needs approval" : "Working"} · ${item.session.folder}</span></button>`;
    const group = (name, items) => (items.length ? `<div class="group"><div class="group-head"><h4 aria-level="3">${name}</h4><span>${items.length}</span></div>${items.map(row).join("")}</div>` : "");
    const { ask } = one;
    const change = () => {
      const file = S.demo.files[ask.file];
      return `<div class="change"><p class="change-head"><strong>${file.name}</strong><span class="add">+${file.add}</span><span class="cut">−${file.cut}</span></p><pre class="lines" tabindex="0" aria-label="The change">${file.diff.map(([kind, line]) => `<code class="${{ "+": "is-add", "-": "is-cut" }[kind] ?? ""}"><span aria-hidden="true">${kind === "-" ? "−" : kind}</span>${escape(line) || " "}</code>`).join("")}</pre></div>`;
    };
    const body = {
      waits: () => `<p>${ask.says}</p><div class="card"><div class="card-head" style="--mark:var(--t1)">${symbol(ask.file ? "cardEdit" : "command")}<h4 aria-level="3">${ask.file ? "Edit" : session.agent === "Codex" ? "Command" : "Bash"}</h4></div>
        ${ask.file ? change() : `<pre>${ask.run}</pre>`}
        <div class="choices">${["Allow", broader(session, ask), "Deny"].map((label, i) => `<div class="choice${i ? "" : " is-return"}"><button type="button" data-reply="${i === 2 ? "deny" : "allow"}"><kbd>${i + 1}</kbd><span>${label}</span></button></div>`).join("")}</div></div>`,
      works: () => `<p class="desk-works">${weave} Working</p>`,
      done: () => `<p>${session.reply}</p><p class="desk-works is-done">${symbol("finished")} Finished</p>`,
      denied: () => `<p class="desk-works">You denied “${ask.label}”. The reply stopped there.</p>`,
      none: () => "",
    }[one.kind]();
    const signature = `${opened}-${one.kind}-${one.turn}-${waits.length}-${works.length}`;
    if (app.dataset.shown === signature) return;
    app.dataset.shown = signature;
    app.innerHTML = `<div class="desk-side"><div class="lights"><button type="button" data-close aria-label="Back to the notes"></button><span></span><span></span></div>${group("Needs you", waits)}${group("Working", works)}</div>
      <div class="desk-main"><header><h4 aria-level="3">${session.name}</h4><small>${session.folder} · ${session.agent}</small></header>${body}</div>`;
  };

  const open = (index) => {
    cancelAnimationFrame(glide);
    openMenu(false, false);
    opened = index;
    hasRepliedInApp = false;
    app.dataset.shown = "";
    draw();
    (app.querySelector("[data-reply]") ?? app.querySelector("[data-close]")).focus({ preventScroll: true });
  };
  const close = (takesFocus) => {
    if (opened === null) return;
    if (read(day[opened]).kind === "done") day[opened].isSeen = true;
    opened = null;
    draw();
    if (takesFocus) focusNext();
    if (takesFocus && hasRepliedInApp) goOn(Math.min(END, minute + 6));
  };
  const reply = (index, isNo) => {
    const one = read(day[index]);
    if (one.kind !== "waits") return;
    one.session.answers[one.turn] = { at: minute, isNo };
    hasAnswered = true;
    draw();
    if (opened === null) return goOn(Math.min(END, minute + 6));
    hasRepliedInApp = true;
    app.querySelector("[data-close]").focus({ preventScroll: true });
  };

  // MARK: - Time
  const setTime = (value) => {
    const next = Math.max(0, Math.min(END, value));
    if (next < minute) day.forEach((session) => { session.answers = session.answers.filter((one) => one.at <= next); session.isSeen = false; });
    minute = next;
    draw();
  };
  const goOn = (goal) => {
    if (S.still.matches) return setTime(goal);
    const from = minute;
    const began = performance.now();
    const run = (time) => {
      const t = Math.max(0, Math.min(1, (time - began) / 420));
      setTime(from + (goal - from) * (1 - (1 - t) ** 3));
      if (t < 1) glide = requestAnimationFrame(run);
    };
    glide = requestAnimationFrame(run);
  };
  const move = (value) => {
    cancelAnimationFrame(glide);
    openMenu(false, false);
    close(false);
    setTime(value);
  };

  const fromPointer = (event) => ((event.clientX - svg.getBoundingClientRect().left - size.from) / (size.to - size.from)) * END;
  let holds = null;
  host.addEventListener("pointerdown", (event) => {
    if (event.button) return;
    const isSure = event.pointerType === "mouse" || Boolean(event.target.closest(".handle"));
    holds = { id: event.pointerId, x: event.clientX, isSure };
    host.setPointerCapture(event.pointerId);
    if (!isSure) return;
    move(fromPointer(event));
    handle.focus({ preventScroll: true });
    event.preventDefault();
  });
  host.addEventListener("pointermove", (event) => {
    if (holds?.id !== event.pointerId) return;
    holds.isSure ||= Math.abs(event.clientX - holds.x) > 8;
    if (holds.isSure) move(fromPointer(event));
  });
  const drop = () => { holds = null; };
  host.addEventListener("pointerup", drop);
  host.addEventListener("pointercancel", drop);
  handle.addEventListener("keydown", (event) => {
    const by = { ArrowRight: 5, ArrowUp: 5, ArrowLeft: -5, ArrowDown: -5, PageUp: 30, PageDown: -30 }[event.key];
    const to = { Home: 0, End: END }[event.key];
    if (by === undefined && to === undefined) return;
    event.preventDefault();
    move(to ?? minute + by);
  });

  desk.addEventListener("click", (event) => {
    const on = (selector) => event.target.closest(selector);
    if (on("[data-options]")) return openMenu(on("[data-options]").getAttribute("aria-expanded") !== "true");
    if (on("[data-reply]")) return reply(opened ?? Number(on(".banner").querySelector("[data-notice]").dataset.notice), on("[data-reply]").dataset.reply === "deny");
    if (on("[data-notice]")) return open(Number(on("[data-notice]").dataset.notice));
    if (on("[data-dock]")) {
      const state = readAll();
      return open((of(state, "waits")[0] ?? of(state, "works")[0] ?? state[0]).session.thread);
    }
    if (on("[data-close]") || !on(".desk-shuttle")) close(true);
  });
  document.addEventListener("pointerdown", (event) => { if (!event.target.closest?.(".banner")) openMenu(false, false); });
  desk.addEventListener("keydown", (event) => {
    if (event.target.closest(".banner-menu")) {
      const items = [...event.target.closest(".banner-menu").querySelectorAll("button")];
      const by = { ArrowDown: 1, ArrowUp: -1 }[event.key];
      if (by) { event.preventDefault(); items[(items.indexOf(event.target) + by + items.length) % items.length].focus(); }
      if (event.key === "Escape") { event.stopPropagation(); openMenu(false); }
      if (event.key === "Tab") openMenu(false, false);
      return;
    }
    if (opened === null) return;
    if (event.key === "Escape") { event.stopPropagation(); close(true); }
    if (["1", "2", "3"].includes(event.key)) { event.stopPropagation(); reply(opened, event.key === "3"); }
  });

  new ResizeObserver(() => requestAnimationFrame(measure)).observe(host);
})();
