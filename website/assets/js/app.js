(() => {
  const S = window.Shuttle;
  const host = document.querySelector("[data-window]");
  if (!host) return;

  const { symbol } = S;
  const escape = (text) => text.replace(/[&<>"]/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" })[c]);
  const mark = (thread) => `<svg class="mark" viewBox="0 0 14 14" width="14" height="14" style="color:var(--t${thread})" aria-hidden="true"><path d="M1.5 11.2H8.2a2.5 2.5 0 0 0 0-5H5.6a1.9 1.9 0 0 1 0-3.8h6.9" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round"/></svg>`;
  // The app draws these two itself.
  const notStarted = '<svg viewBox="0 0 12 12" width="12" height="12" fill="none" stroke="currentColor" stroke-width="1.2" stroke-dasharray="2.4 1.84" aria-hidden="true"><circle cx="6" cy="6" r="5.4"/></svg>';
  const stalled = '<svg viewBox="0 0 12 12" width="12" height="12" fill="none" stroke="currentColor" stroke-width="1.4" aria-hidden="true"><circle cx="6" cy="6" r="5.3"/></svg>';
  const wavePath = (period, amplitude, shift, width) => {
    let path = "";
    for (let x = -period; x <= width + period; x += 2) path += `${path ? "L" : "M"}${x} ${(9 + amplitude * Math.sin((x / period + shift) * 2 * Math.PI)).toFixed(2)}`;
    return path;
  };
  // Every weave runs in step with the others, so one that is drawn again goes on where it was.
  const inStep = (i) => `animation-delay:-${Math.round(performance.now() % (i % 2 ? 3200 : 2600))}ms`;
  const weave = () => `<svg class="weave" viewBox="0 0 38 18" width="38" height="18" aria-hidden="true">${[0, 1, 2, 3, 4].map((i) => `<path class="${i % 2 ? "ltr" : "rtl"}" style="stroke:var(--t${i});${inStep(i)}" d="${wavePath(24, 5.5, i / 5, 38)}"/>`).join("")}</svg>`;
  const smallWeave = () => `<svg class="weave small" viewBox="0 2 14 14" width="14" height="14" aria-hidden="true"><path class="rtl" style="stroke:var(--t1);${inStep(0)}" d="${wavePath(14, 4, 0, 14)}"/><path class="ltr" style="stroke:var(--t3);${inStep(1)}" d="${wavePath(14, 4, 0.5, 14)}"/></svg>`;
  const flat = `<svg class="weave" viewBox="0 0 38 18" width="38" height="18" aria-hidden="true">${[0, 1, 2, 3, 4].map((i) => `<path style="stroke:var(--t${i})" d="M0 ${3 + i * 3}H38"/>`).join("")}</svg>`;

  const { folders, files, sessions, runs, sideAnswers, example, lookup } = S.demo;
  const agents = {
    claude: { name: "Claude Code", models: ["Opus 5.6", "Sonnet 5.6", "Haiku 5.5"] },
    codex: { name: "Codex", models: ["GPT-6.3 Astra", "GPT-6.2 Sol", "GPT-6 Luna"] },
  };

  const now = () => Date.now();
  const EASE = "cubic-bezier(.2,.8,.2,1)";

  const cards = {
    edit: {
      kind: "approval", thread: 1, symbol: "cardEdit", title: "Edit", file: "session",
      choices: [
        { label: "Allow", run: (s) => allowEdit(s, false) },
        { label: "Allow and switch to Accept edits", run: (s) => allowEdit(s, true) },
        { label: "Deny", isDeny: true, run: (s, note) => deny(s, note) },
      ],
    },
    limit: {
      kind: "question", thread: 3, symbol: "cardQuestion", title: "Limit by", detail: "Whose requests should count together?",
      choices: [
        { label: "API key", run: (s) => answerLimit(s, "API key") },
        { label: "IP address", run: (s) => answerLimit(s, "IP address") },
        { label: "API key, or IP address without one", run: (s) => answerLimit(s, "API key, or by IP address where there is none") },
      ],
    },
  };

  let current = sessions[0];
  let panel = null;
  let made = 0;
  const byId = (id) => sessions.find((session) => session.id === id);
  const folderOf = (session) => folders.find((folder) => folder.id === session.folder);
  const tries = new Set();
  const isTouch = matchMedia("(pointer: coarse)").matches;

  // MARK: - Frame
  host.innerHTML = `
    <div class="side">
      <div class="side-top">
        <button class="row" data-do="new">${symbol("plus")}<span>New session</span></button>
        <button class="row" data-do="search" aria-label="Search" title="Search">${symbol("search")}</button>
      </div>
      <div class="side-list" data-side></div>
    </div>
    <div class="scrim" data-do="side"></div>
    <div class="main">
      <div class="title">
        <button class="chip-button side-button" data-do="side" aria-label="Sessions" aria-expanded="false">${symbol("sidebar")}<b data-needs hidden></b></button>
        <div class="title-text"><strong data-title></strong><span data-folder></span></div>
      </div>
      <div class="waiting-strip" data-strip></div>
      <div class="stage">
        <button class="pill-notice" data-do="next" hidden></button>
        <div class="threads" data-threads></div>
        <div class="deck" data-deck></div>
        <form class="composer" data-composer>
          <div class="box"><textarea rows="1" placeholder="Ask for a change" aria-label="Message" data-input></textarea><span class="hint" aria-hidden="true">Press Return</span><button class="send" type="submit" aria-label="Send">${symbol("send")}</button></div>
          <div class="under"><span>${symbol("folder")}<span data-chip></span></span><span>${symbol("shield")}<span data-mode>Manual</span></span><button type="button" class="model" data-do="model" aria-haspopup="menu" aria-expanded="false"><span data-model></span>${symbol("down")}</button></div>
          <div class="menu" role="menu" data-menu-panel hidden></div>
        </form>
      </div>
    </div>
    <aside class="panel" data-panel aria-label="Panel" inert></aside>
    <div class="window-start"><span class="lights" aria-hidden="true"><span></span><span></span><span></span></span><button class="chip-button" data-do="fold" aria-label="Hide sidebar" aria-expanded="true" title="Hide sidebar">${symbol("sidebar")}</button></div>
    <div class="window-end">
      <button class="chip-button" data-do="chat" aria-label="Side chat" aria-expanded="false">${symbol("chat")}<span>Side chat</span></button>
      <button class="chip-button" data-do="activity" aria-label="Activity" aria-expanded="false">${symbol("activity")}<span>Activity</span><b data-count hidden></b></button>
    </div>
    <div class="search" data-search hidden>
      <div class="search-window" role="dialog" aria-label="Search">
        <label class="search-field">${symbol("searchField")}<input type="text" placeholder="Search titles and conversations" aria-label="Search titles and conversations" autocomplete="off" spellcheck="false" data-search-input></label>
        <div class="search-results" data-search-results></div>
        <p class="search-foot"><span data-search-count aria-live="polite"></span><span aria-hidden="true">↑↓ choose</span><span aria-hidden="true">↩ open</span><span aria-hidden="true">esc close</span></p>
      </div>
    </div>
    <p class="sr" aria-live="polite" data-live></p>`;

  const $ = (selector) => host.querySelector(selector);
  const side = $("[data-side]");
  const threads = $("[data-threads]");
  const deck = $("[data-deck]");
  const input = $("[data-input]");
  const panelBox = $("[data-panel]");
  const menu = $("[data-menu-panel]");
  const closeMenu = () => { menu.hidden = true; $(".model").setAttribute("aria-expanded", "false"); };
  const say = (text) => { $("[data-live]").textContent = text; };

  // MARK: - Times
  const ago = (time) => {
    const passed = Math.floor((now() - time) / 60_000);
    return passed < 1 ? "now" : passed < 60 ? `${passed}m` : `${Math.floor(passed / 60)}h`;
  };
  const span = (ms) => {
    const seconds = Math.max(0, Math.floor(ms / 1000));
    return seconds < 60 ? `${seconds}s` : `${Math.floor(seconds / 60)}m ${String(seconds % 60).padStart(2, "0")}s`;
  };
  const wait = (ms) => new Promise((done) => setTimeout(done, ms));

  // MARK: - Sidebar
  const looks = {
    approval: { icon: symbol("shield"), word: "Approve", reason: "Needs approval", needs: true },
    question: { icon: symbol("question"), word: "Question", reason: "Has a question", needs: true },
    working: { get icon() { return smallWeave(); }, word: "Working", reason: "Working" },
    finished: { icon: symbol("finished"), word: "Finished", reason: "Finished" },
  };
  const statusRow = (session) => {
    const look = looks[session.state];
    const detail = session.state === "working" && session.step ? session.step : look.reason;
    return `<button class="status ${session.state} ${session === current ? "is-current" : ""} ${isLit && look.needs ? "is-lit" : ""}" data-open="${session.id}" data-key="top-${session.id}"><span class="lead-icon">${look.icon}</span><span class="name">${escape(session.title)}</span><time>${ago(session.since)}</time><span class="why">${escape(detail)} · ${folderOf(session).name}</span></button>`;
  };
  const group = (name, list, extra = "") => (list.length ? `<div class="group"><div class="group-head"><h4 aria-level="2">${name}</h4>${extra}<span>${list.length}</span></div>${list.map(statusRow).join("")}</div>` : "");
  const order = { approval: 0, question: 1 };
  const waiting = () => sessions.filter((s) => looks[s.state]?.needs).sort((a, b) => order[a.state] - order[b.state] || a.since - b.since);
  let isLit = true;

  const renderSide = () => {
    const focused = document.activeElement?.dataset?.key;
    const needs = waiting();
    const working = sessions.filter((s) => s.state === "working").sort((a, b) => a.since - b.since);
    const finished = sessions.filter((s) => s.state === "finished").sort((a, b) => b.since - a.since);
    const area = group("Needs you", needs) + group("Working", working)
      + group("Finished", finished, '<button class="clear" data-do="clear" data-key="clear">Clear</button>');
    const list = folders.map((folder) => {
      const inside = sessions.filter((session) => session.folder === folder.id);
      const needing = inside.filter((session) => looks[session.state]?.needs).length;
      return `<div class="folder"><button class="folder-name" data-fold="${folder.id}" data-key="fold-${folder.id}" aria-expanded="${!folder.isClosed}">${mark(folder.thread)}<span class="name">${folder.name}</span>${symbol("right")}${folder.isClosed && needing ? `<small>${needing === 1 ? "1 needs you" : `${needing} need you`}</small>` : ""}</button>${folder.isClosed ? "" : inside.map((session) => {
        const look = looks[session.state];
        return `<button class="session ${session === current ? "is-current" : ""} ${session.state}" ${session === current ? 'aria-current="true"' : ""} data-open="${session.id}" data-key="${session.id}"><span class="lead-icon">${look?.icon ?? ""}</span><span class="name">${escape(session.title)}</span><time>${look?.word ?? ago(session.since)}</time></button>`;
      }).join("")}</div>`;
    }).join("");
    side.innerHTML = (area ? `<div class="area">${area}</div>` : "") + list;
    if (focused) side.querySelector(`[data-key="${focused}"]`)?.focus({ preventScroll: true });

    const others = needs.filter((session) => session !== current);
    $("[data-strip]").innerHTML = group("Needs you", others).replaceAll('data-key="top-', 'data-key="strip-');
    const notice = $(".pill-notice");
    const [next] = others;
    notice.hidden = !next || Boolean(current.card) || current.isBlank === true;
    if (next && notice.dataset.for !== `${next.id}${notice.hidden}`) {
      notice.dataset.for = `${next.id}${notice.hidden}`;
      notice.innerHTML = `${looks[next.state].icon}<strong>${escape(next.title)}</strong><span>${next.state === "approval" ? "needs approval" : "has a question"}</span>`;
    }
    if (host.classList.contains("has-notice") === notice.hidden) glide(() => { host.classList.toggle("has-notice", !notice.hidden); toEnd(current); });
    const badge = $("[data-needs]");
    badge.hidden = !needs.length;
    badge.textContent = needs.length;
    $(".side-button").setAttribute("aria-label", needs.length ? `${needs.length} waiting. Sessions` : "Sessions");

    S.emit("working", working.map((session) => folderOf(session).thread));
  };

  // MARK: - Thread rows
  // `code` in backticks, as in the app's replies.
  const rich = (text) => text.split("`").map((part, i) => (i % 2 ? `<code>${escape(part)}</code>` : escape(part))).join("");
  const kinds = { search: "find", read: "read", edit: "edit", command: "command" };
  const stepRow = (step) => {
    const row = document.createElement("li");
    const out = step.out?.split("\n").map((line) => `<span class="${line.startsWith("✕") ? "cut" : line.startsWith("✓") ? "add" : ""}">${escape(line)}</span>`).join("\n");
    row.innerHTML = `<div class="step">${symbol(kinds[step.kind])}<code>${escape(step.text)}</code>${step.kind === "edit" ? `<span class="add">+${step.add}</span>${step.cut ? `<span class="cut">−${step.cut}</span>` : ""}` : ""}</div>${out ? `<pre class="output">${out}</pre>` : ""}`;
    return row;
  };
  const diffLines = (key) => files[key].diff.map(([kind, line]) => `<code class="${{ "+": "is-add", "-": "is-cut" }[kind] ?? ""}"><span aria-hidden="true">${kind === "-" ? "−" : kind}</span>${escape(line) || " "}</code>`).join("");
  // The app's own order: time, edits, reads, commands, searches.
  const headline = (time, rows) => {
    const of = (kind) => rows.filter((row) => row.kind === kind);
    const count = (number, one, many = `${one}s`) => `${number} ${number === 1 ? one : many}`;
    const [edits, reads, commands, searches] = ["edit", "read", "command", "search"].map(of);
    const sum = (key) => edits.reduce((all, row) => all + row[key], 0);
    return [`Worked ${time}`, edits.length && `Edited ${count(edits.length, "file")} +${sum("add")} −${sum("cut")}`, reads.length && `Read ${count(reads.length, "file")}`,
      commands.length && count(commands.length, "command"), searches.length && count(searches.length, "search", "searches")].filter(Boolean).join(" · ");
  };
  const rowFor = (item) => {
    const row = document.createElement("div");
    item.row = row;
    if (item.user) {
      row.className = "bubble";
      row.textContent = item.user;
    } else if (item.rows) {
      row.className = `work${item.isOpen ? " is-open" : ""}${item.isLive ? " is-live" : ""}`;
      row.innerHTML = `<button aria-expanded="${Boolean(item.isOpen)}"><span>${item.time ? headline(item.time, item.rows) : ""}</span>${symbol("right")}</button><div class="fold"><ul></ul></div>`;
      row.querySelector("ul").append(...item.rows.map(stepRow));
      row.querySelector(".fold").inert = !item.isOpen;
      row.querySelector("button").onclick = (event) => {
        const isOpen = row.classList.toggle("is-open");
        event.currentTarget.setAttribute("aria-expanded", String(isOpen));
        row.querySelector(".fold").inert = !isOpen;
      };
    } else if (item.code) {
      row.className = "snippet";
      row.innerHTML = `<div class="snippet-head"><span>${item.language}</span><span class="snippet-run"></span><button data-copy>${symbol("copyCode")}Copy</button></div><pre><code>${escape(item.code)}</code></pre>`;
      const copy = row.querySelector("[data-copy]");
      copy.onclick = async () => {
        copy.innerHTML = (await S.copyText(item.code)) ? `${symbol("codeCopied")}Copied` : `${symbol("close")}Not copied`;
        setTimeout(() => { copy.innerHTML = `${symbol("copyCode")}Copy`; }, 1600);
      };
      row.querySelector(".snippet-run").onclick = (event) => {
        const button = event.target.closest("button");
        if (!button) return;
        returnTo = copy;
        "run" in button.dataset ? runCommand(item) : openPanel("command", item);
      };
      showRun(item);
    } else if (item.reply) {
      row.className = "reply";
      row.innerHTML = rich(item.reply);
    } else if (item.files) {
      row.className = "files";
      const total = item.files.map((key) => files[key]);
      row.innerHTML = `<div class="files-head"><span>${total.length === 1 ? "1 file changed" : `${total.length} files changed`}</span></div>${item.files.map((key) => `<button class="file" data-file="${key}">${symbol("doc")}<span class="file-name">${escape(files[key].name)}</span><span class="add">+${files[key].add}</span><span class="cut">−${files[key].cut}</span></button>`).join("")}`;
    }
    return row;
  };

  // MARK: - Run
  const showRun = (item) => {
    item.row.querySelector(".snippet-run").innerHTML = item.isRunning ? `<button class="add">${symbol("running")}Running</button>`
      : `${item.took ? `<button>${symbol("output")}Output</button>` : ""}<button data-run>${symbol("run")}Run</button>`;
  };
  const runCommand = async (item) => {
    item.isRunning = true;
    showRun(item);
    openPanel("command", item);
    await wait(1100);
    item.isRunning = false;
    item.took = "1s";
    showRun(item);
    if (panel?.key === item) openPanel("command", item);
    say("The command completed");
  };

  const elementOf = (session) => {
    if (session.element) return session.element;
    const element = document.createElement("div");
    element.className = "thread";
    element.tabIndex = 0;
    element.setAttribute("role", "log");
    element.setAttribute("aria-label", session.title);
    const column = document.createElement("div");
    column.className = "column";
    element.append(column);
    session.element = element;
    session.column = column;
    session.items.forEach((item) => column.append(rowFor(item)));
    if (session.state === "working") startPill(session, session.steps);
    if (session.card) waitPill(session);
    return element;
  };
  const toEnd = (session) => { const box = session.element; if (box) box.scrollTop = box.scrollHeight; };
  const add = (session, item, isNew = true) => {
    session.items.push(item);
    const row = rowFor(item);
    if (isNew) row.classList.add("arrives");
    session.pill ? session.pill.before(row) : session.column.append(row);
    toEnd(session);
    return row;
  };

  // MARK: - The working pill
  // What stays on screen glides to its new place.
  const glide = (change) => {
    const column = current.column;
    const before = column?.isConnected ? column.getBoundingClientRect().top : null;
    change();
    const by = before === null ? 0 : before - column.getBoundingClientRect().top;
    if (by && !S.still.matches) column.animate([{ transform: `translateY(${by}px)` }, { transform: "none" }], { duration: 320, easing: EASE });
  };
  const makePill = (session) => {
    session.pill?.remove();
    const pill = document.createElement("div");
    pill.className = "pill-row";
    pill.innerHTML = '<div class="pill"><span class="pill-art"></span><span class="pill-text"></span></div><time></time>';
    session.column.append(pill);
    session.pill = pill;
    return pill;
  };
  const pillText = (session, text) => {
    session.step = text;
    const label = session.pill.querySelector(".pill-text");
    label.innerHTML = text.split(" ").map((word, i) => `<span style="animation-delay:${Math.min(i, 6) * 55}ms">${escape(word)}</span>`).join(" ");
    renderSide();
  };
  const startPill = (session, steps) => {
    const pill = makePill(session);
    pill.querySelector(".pill-art").innerHTML = weave();
    let index = 0;
    const next = () => { if (session.pill === pill) { pillText(session, steps[index++ % steps.length]); } };
    session.pillStart ??= session.since;
    pill.querySelector("time").textContent = span(now() - session.pillStart);
    queueMicrotask(next);
    if (steps.length > 1) session.stepper = setInterval(next, 4200);
  };
  const waitPill = (session) => {
    const pill = makePill(session);
    pill.querySelector(".pill-art").innerHTML = flat;
    pill.querySelector(".pill-text").textContent = "Waiting for you";
    session.step = null;
  };
  const endPill = (session) => {
    clearInterval(session.stepper);
    session.pill?.remove();
    session.pill = null;
    session.pillStart = null;
    session.step = null;
  };

  const type = async (session, text) => {
    const item = { reply: " " };
    const row = add(session, item);
    item.reply = text;
    row.textContent = "";
    for (const [i, part] of text.split("`").entries()) {
      const home = i % 2 ? row.appendChild(document.createElement("code")) : row;
      for (const word of part.split(/(?<= )/)) {
        const piece = document.createElement("span");
        piece.className = "word";
        piece.textContent = word;
        home.append(piece);
        toEnd(session);
        if (!S.still.matches) await wait(26);
      }
    }
    say(text.replaceAll("`", ""));
  };

  const finish = async (session, { time, rows, isOpen, reply, files: changed, completes }) => {
    endPill(session);
    if (rows) add(session, { time, rows, isOpen });
    if (reply) await type(session, reply);
    if (changed) {
      add(session, { files: changed });
      session.stats.add = changed.reduce((sum, key) => sum + files[key].add, 0);
      session.stats.cut = changed.reduce((sum, key) => sum + files[key].cut, 0);
    }
    if (session.task) session.task.isDone = true;
    if (completes && session.checklist) session.done = session.checklist.length;
    session.since = now();
    session.state = session === current ? "idle" : "finished";
    renderSide();
    renderBar();
    refreshActivity();
    readQueued(session);
  };

  const go = (session, state) => {
    session.state = state;
    session.since = now();
    session.pillStart = now();
  };

  // Each step names itself in the pill, then leaves its row in the thread, with what it printed.
  const perform = async (session, run) => {
    go(session, "working");
    if (run.checklist) Object.assign(session, { checklist: run.checklist, done: 0 });
    startPill(session, [run.steps[0].pill]);
    refreshActivity();
    const live = add(session, { rows: [], isOpen: true, isLive: true });
    for (const [i, step] of run.steps.entries()) {
      if (i) pillText(session, step.pill);
      if (step.done) { session.done = step.done; refreshActivity(); }
      await wait(step.ms);
      const row = stepRow(step.row);
      row.classList.add("arrives");
      live.querySelector("ul").append(row);
      toEnd(session);
    }
    live.classList.remove("is-live");
    live.querySelector("button span").textContent = headline(run.time, run.steps.map((step) => step.row));
    if (run.stats) Object.assign(session.stats, run.stats, { active: run.time });
    await finish(session, { reply: run.reply, files: run.files, completes: true });
  };

  // MARK: - What the cards lead to
  const allowEdit = (session, always) => {
    if (always) session.mode = "Accept edits";
    renderBar();
    perform(session, runs.allowEdit);
  };
  const deny = async (session, note) => {
    if (!note) {
      endPill(session);
      go(session, "idle");
      add(session, { reply: "Stopped. `src/auth/session.ts` is unchanged." });
      renderSide();
      refreshActivity();
      readQueued(session);
      return;
    }
    go(session, "working");
    startPill(session, ["Reading your note"]);
    await wait(1700);
    finish(session, { reply: `You denied the edit and wrote “${note.replaceAll("`", "")}”. In the app, Claude Code reads that and tries again. This copy can’t, so it stops here.` });
  };
  const answerLimit = (session, answer) => {
    perform(session, runs.limit(answer));
  };

  // MARK: - Cards
  const renderDeck = (isNew) => {
    const session = current;
    const card = session.card && cards[session.card];
    deck.innerHTML = "";
    host.classList.toggle("has-card", Boolean(card));
    if (!card) return;
    const box = document.createElement("div");
    box.className = `card${isNew ? " rises" : ""}`;
    box.setAttribute("role", "group");
    box.setAttribute("aria-label", card.kind === "approval" ? "Claude Code asks for approval" : "Claude Code has a question");
    box.innerHTML = `
      <div class="card-head" style="--mark:var(--t${card.thread})">${symbol(card.symbol)}<h4 aria-level="2">${card.title}</h4></div>
      ${card.file ? `<div class="change"><p class="change-head"><strong>${escape(files[card.file].name)}</strong><span class="add">+${files[card.file].add}</span><span class="cut">−${files[card.file].cut}</span></p><pre class="lines" tabindex="0" aria-label="The change">${diffLines(card.file)}</pre></div>` : `<p>${card.detail}</p>`}
      <div class="choices">${card.choices.map((choice, i) => `<div class="choice${i === 0 && card.kind === "approval" ? " is-return" : ""}"><button data-choice="${i}"><kbd>${i + 1}</kbd><span>${choice.label}</span>${session.card === "edit" && i === 0 ? `<span class="hint" aria-hidden="true">This window works. ${isTouch ? "Tap it" : "Press 1"}</span>` : ""}</button>${choice.isDeny ? `<button class="note-button" data-note aria-expanded="false" aria-label="Add a note">${symbol("note")}</button>` : ""}</div>${choice.isDeny ? '<div class="note" hidden><input type="text" placeholder="Tell Claude Code what to do differently" aria-label="Tell Claude Code what to do differently" maxlength="120"><button class="chip-button" data-note-send>Send</button></div>' : ""}`).join("")}</div>`;
    deck.append(box);
  };
  let hasAnswered = false;
  const choose = async (index, note = "") => {
    const session = current;
    const card = session.card && cards[session.card];
    const choice = card?.choices[index];
    const box = deck.firstElementChild;
    if (!choice || box.classList.contains("sinks")) return;
    const hadFocus = deck.contains(document.activeElement);
    box.querySelectorAll(".choice")[index].classList.add("is-picked");
    const isEdit = session.card === "edit";
    session.card = null;
    host.classList.remove("has-card");
    if (hadFocus) input.focus({ preventScroll: true });
    if (isEdit) {
      finishTry("answer");
      hasAnswered = true;
    }
    S.emit("nudge", { thread: folderOf(session).thread, force: 5.5 });
    glide(() => { box.classList.add("sinks"); toEnd(session); });
    setTimeout(() => { if (box.isConnected) box.remove(); }, 200);
    choice.run(session, note.trim());
    renderSide();
  };
  const toggleNote = () => {
    const note = deck.querySelector(".note");
    if (!note) return;
    note.hidden = !note.hidden;
    deck.querySelector("[data-note]").setAttribute("aria-expanded", String(!note.hidden));
    if (!note.hidden) note.querySelector("input").focus();
  };
  deck.addEventListener("click", (event) => {
    const button = event.target.closest("button");
    if (!button) return;
    if ("choice" in button.dataset) choose(Number(button.dataset.choice), "");
    else if ("note" in button.dataset) toggleNote();
    else if ("noteSend" in button.dataset) sendNote();
  });
  const denyIndex = () => cards[current.card].choices.findIndex((choice) => choice.isDeny);
  const sendNote = () => {
    const note = deck.querySelector(".note input").value;
    if (note.trim()) choose(denyIndex(), note);
  };

  // MARK: - Panel
  const stat = (label, value) => `<div class="stat"><dt>${label}</dt><dd>${value}</dd></div>`;
  const usage = {
    claude: [["5-hour limit", 38, "Resets at 5:00 PM"], ["Weekly · all models", 21, "Resets Jan 1, 7:00 AM"]],
    codex: [["5-hour limit", 12, "Resets at 6:20 PM"], ["Weekly limit", 9, "Resets Dec 30, 9:00 AM"]],
  };
  const activity = () => {
    const { task, stats, agent } = current;
    const running = task && !task.isDone;
    const { checklist } = current;
    const done = current.done;
    const isBusy = current.state === "working" || Boolean(current.card);
    const open = checklist ? checklist.length - done : 0;
    const stepMark = (i) => (i < done ? symbol("done") : i > done ? notStarted : isBusy ? '<span class="ring" aria-hidden="true"></span>' : stalled);
    const list = checklist ? `<section><h5 aria-level="3">Checklist <span>${done} of ${checklist.length}</span></h5><ul class="checks">${checklist.map((text, i) => `<li class="${i < done ? "is-done" : i === done ? "is-now" : ""}">${stepMark(i)}${text}</li>`).join("")}</ul>${isBusy || !open ? "" : `<p class="quiet">${open} ${open === 1 ? "step" : "steps"} not updated</p>`}</section>` : "";
    return `${list}<section><h5 aria-level="3">Background tasks</h5>${running
      ? `<div class="task"><span class="ring" aria-hidden="true"></span><div><strong>${task.title}</strong><small>Command</small></div><time data-task-time>${span(now() - task.startedAt)}</time><p data-task-line>${task.done} of ${task.total} ${task.unit}</p></div>`
      : "<p class=\"quiet\">Nothing running right now.</p>"}</section>
      <section><h5 aria-level="3">Usage</h5><p class="quiet">Plan usage limits</p>${usage[agent].map(([name, percent, reset]) => `<div class="limit"><span>${name}</span><span>${percent}%</span><span class="meter"><span style="width:${percent}%"></span></span><small>${reset}</small></div>`).join("")}</section>
      <section><p class="quiet">This session</p><dl>${stat("Tokens", stats.tokens)}${stat("Cache hit", stats.cache)}${stat("Active", stats.active)}${stat("Lines", `<span class="add">+${stats.add}</span> <span class="cut">−${stats.cut}</span>`)}</dl></section>`;
  };
  const sideAnswer = () => sideAnswers[current.id] ?? ["What is this session about?", "It’s one you started on this page, so there isn’t much to tell yet."];
  const chatPanel = () => {
    const asked = current.asked ?? [];
    const draft = current.sideDraft ?? sideAnswer()[0];
    return `<section class="chat">${asked.length
      ? asked.map(([question, answer]) => `<div class="bubble">${escape(question)}</div><p class="chat-answer">${escape(answer)}</p>`).join("")
      : '<p><strong>Ask about this conversation</strong></p><p class="quiet">Nothing is added to the main conversation.</p>'}</section>
      <form class="side-box${draft.trim() ? " can-send" : ""}" data-side><textarea rows="2" placeholder="Ask a side question" aria-label="Side question">${escape(draft)}</textarea><button class="send" type="submit" aria-label="Ask">${symbol("send")}</button></form>`;
  };
  const commandPanel = (item) => `<section class="ran"><p class="quiet">${item.isRunning ? "Running" : `Completed · ${item.took}`}</p>${item.isRunning ? "" : `<pre class="output">${escape(item.out)}</pre>`}</section>`;
  const diffPanel = (key) => `<section class="diff"><p class="path">${escape(files[key].name)}</p><pre class="lines">${diffLines(key)}</pre></section>`;
  // Text wraps once; what moves is the finished layout.
  const shiftStage = (change) => {
    const middle = () => { const box = $(".box").getBoundingClientRect(); return box.left + box.width / 2; };
    const before = middle();
    change();
    fit();
    const by = before - middle();
    if (by && !S.still.matches) $(".stage").animate([{ transform: `translateX(${by}px)` }, { transform: "none" }], { duration: 320, easing: EASE });
  };
  const isDetail = (kind) => kind === "diff" || kind === "command";
  const openPanel = (kind, key) => {
    const isOpen = panel !== null;
    const from = isDetail(panel?.kind) ? panel.from : panel?.kind;
    panel = { kind, key, from: isDetail(kind) ? from : undefined };
    const titles = { activity: "Activity", chat: "Side chat", diff: "Changes", command: `<code>${escape(key?.code ?? "")}</code>` };
    panelBox.innerHTML = `<div class="panel-head">${panel.from ? `<button class="chip-button" data-do="back" aria-label="Back">${symbol("back")}</button>` : ""}<h4 aria-level="2">${titles[kind]}</h4><button class="chip-button" data-do="close" aria-label="Close">${symbol("close")}</button></div><div class="panel-body">${kind === "activity" ? activity() : kind === "chat" ? chatPanel() : kind === "command" ? commandPanel(key) : diffPanel(key)}</div>`;
    panelBox.inert = false;
    shiftStage(() => {
      host.classList.add("has-panel");
      host.classList.toggle("has-wide-panel", isDetail(kind));
    });
    if (!isOpen) requestAnimationFrame(() => toEnd(current));
    if (kind === "activity" && current.task && !current.task.isDone) finishTry("watch");
    renderBar();
  };
  const refreshActivity = () => { if (panel?.kind === "activity") panelBox.querySelector(".panel-body").innerHTML = activity(); };
  let returnTo = null;
  const closePanel = () => {
    if (!panel) return;
    const hadFocus = panelBox.contains(document.activeElement);
    panel = null;
    panelBox.inert = true;
    shiftStage(() => host.classList.remove("has-panel", "has-wide-panel"));
    renderBar();
    if (hadFocus) (returnTo?.isConnected ? returnTo : input).focus({ preventScroll: true });
  };
  let wasDismissed = false;
  const dismiss = () => {
    if (panel?.kind === "activity") wasDismissed = true;
    closePanel();
  };
  const goBack = () => (panel?.from ? openPanel(panel.from) : dismiss());
  const focusSide = () => { if (!isTouch) panelBox.querySelector("[data-side] textarea").focus({ preventScroll: true }); };
  panelBox.addEventListener("input", (event) => {
    const form = event.target.closest("[data-side]");
    if (!form) return;
    current.sideDraft = event.target.value;
    form.classList.toggle("can-send", Boolean(event.target.value.trim()));
  });
  panelBox.addEventListener("keydown", (event) => {
    if (event.key !== "Enter" || event.shiftKey || !event.target.matches("[data-side] textarea")) return;
    event.preventDefault();
    event.target.form.requestSubmit();
  });
  panelBox.addEventListener("submit", (event) => {
    event.preventDefault();
    const text = event.target.querySelector("textarea").value.trim();
    if (!text) return;
    const [question, answer] = sideAnswer();
    (current.asked ??= []).push([text, text === question ? answer : `This is a copy of Shuttle on a web page, so nothing was asked. In the app, ${agents[current.agent].name} would answer here, and the session would stay as it is.`]);
    current.sideDraft = "";
    openPanel("chat");
    focusSide();
    const body = panelBox.querySelector(".panel-body");
    body.scrollTop = body.scrollHeight;
  });

  // MARK: - Bar, menu and switching
  const renderBar = () => {
    const folder = folderOf(current);
    $("[data-title]").textContent = current.title;
    $("[data-folder]").textContent = folder.name;
    $("[data-chip]").textContent = folder.name;
    $("[data-mode]").textContent = current.mode ?? (current.agent === "codex" ? "Ask for approval" : "Manual");
    $("[data-model]").textContent = `${current.model ?? agents[current.agent].models[0]} · Medium`;
    const count = $("[data-count]");
    const running = current.task && !current.task.isDone ? 1 : 0;
    count.hidden = !running;
    count.textContent = running;
    $('[data-do="activity"]').setAttribute("aria-label", running ? `Activity ${running}` : "Activity");
    $('[data-do="activity"]').setAttribute("aria-expanded", String(panel?.kind === "activity"));
    $('[data-do="chat"]').setAttribute("aria-expanded", String(panel?.kind === "chat"));
  };
  const closeSide = () => { host.classList.remove("has-side"); $(".side-button").setAttribute("aria-expanded", "false"); };
  const open = (session, isFirst = false) => {
    if (session.state === "finished") session.state = "idle";
    current.draft = input.value;
    current = session;
    input.value = session.draft ?? "";
    fit();
    closeSide();
    closeMenu();
    const element = elementOf(session);
    threads.replaceChildren(element);
    if (!isFirst) element.animate?.([{ opacity: 0 }, { opacity: 1 }], { duration: 200, easing: "ease-out" });
    toEnd(session);
    renderSide();
    renderBar();
    renderDeck(!isFirst);
    toEnd(session);
    if (panel) isDetail(panel.kind) ? closePanel() : openPanel(panel.kind);
  };
  const hasRoom = matchMedia("(min-width: 1080px)");
  const pick = (session) => {
    open(session);
    if (session.state === "working" && hasRoom.matches && !panel && !wasDismissed) openPanel("activity");
  };
  const newSession = () => {
    const blank = sessions.find((session) => session.isBlank);
    const session = blank ?? { id: `new-${++made}`, folder: current.folder, agent: current.agent, title: "New session", draft: example, state: "idle", since: now(), items: [], isBlank: true, stats: { tokens: "0", cache: "—", active: "0s", add: 0, cut: 0 } };
    if (!blank) sessions.push(session);
    if (!session.element) {
      elementOf(session);
      const folder = folderOf(session);
      const start = document.createElement("div");
      start.className = "greeting";
      start.innerHTML = `<svg class="stripes" viewBox="-300 -345 600 690" aria-hidden="true">${document.querySelector(".brand .stripes").innerHTML}</svg><h4 aria-level="2">${folder.id === "none" ? "What do you want to work on?" : `What should we do in ${folder.name}?`}</h4><p>${folder.id === "none" ? `No folder. ${agents[session.agent].name} asks where before it saves a file.` : `~/Projects/${folder.name}`}</p>`;
      session.column.append(start);
    }
    open(session);
    input.focus({ preventScroll: true });
  };

  const openMenu = () => {
    const button = $(".model");
    if (!menu.hidden) return closeMenu();
    const isNew = current.isBlank;
    menu.innerHTML = Object.entries(agents).filter(([id]) => isNew || id === current.agent).map(([id, agent]) => `<h5 aria-level="3">${agent.name}</h5>${agent.models.map((model) => {
      const isOn = id === current.agent && model === (current.model ?? agents[current.agent].models[0]);
      return `<button role="menuitemradio" aria-checked="${isOn}" data-agent="${id}" data-model-name="${model}">${model}${isOn ? symbol("tick") : ""}</button>`;
    }).join("")}`).join("") + (isNew ? "" : `<p>A session stays with its agent. Start a new one to pick ${current.agent === "claude" ? "Codex" : "Claude Code"}.</p>`);
    menu.hidden = false;
    button.setAttribute("aria-expanded", "true");
    menu.querySelector('[aria-checked="true"]')?.focus({ preventScroll: true });
  };
  menu.addEventListener("click", (event) => {
    const item = event.target.closest("button");
    if (!item) return;
    current.agent = item.dataset.agent;
    current.model = item.dataset.modelName;
    closeMenu();
    renderBar();
    $(".model").focus({ preventScroll: true });
  });
  menu.addEventListener("keydown", (event) => {
    const items = [...menu.querySelectorAll("button")];
    const stepBy = { ArrowDown: 1, ArrowUp: -1 }[event.key];
    if (!stepBy) return;
    event.preventDefault();
    items[(items.indexOf(document.activeElement) + stepBy + items.length) % items.length].focus();
  });

  // MARK: - Sending
  // A copy flies above the message box; the bubble itself waits where it lands.
  const fly = (row, from) => {
    if (S.still.matches) return;
    row.parentElement.getAnimations().forEach((move) => move.cancel());
    const frame = host.getBoundingClientRect();
    const to = row.getBoundingClientRect();
    const copy = row.cloneNode(true);
    copy.classList.add("flies");
    copy.setAttribute("aria-hidden", "true");
    copy.style.cssText = `left:${to.left - frame.left}px;top:${to.top - frame.top}px;width:${to.width}px`;
    host.append(copy);
    row.style.visibility = "hidden";
    host.classList.add("is-sending");
    const land = () => { copy.remove(); row.style.visibility = ""; host.classList.remove("is-sending"); };
    copy.animate([
      { transform: `translate(${from.left - 15 - to.left}px, ${from.top - 5 - to.top}px)`, backgroundColor: "transparent" },
      { transform: "none" },
    ], { duration: 420, easing: EASE }).finished.then(land, land);
  };
  const send = async (text) => {
    const session = current;
    const from = input.getBoundingClientRect();
    if (session.isBlank) {
      session.isBlank = false;
      session.column.querySelector(".greeting").remove();
      const words = text.split(/\s+/);
      session.title = words.slice(0, 5).join(" ").slice(0, 34) + (words.length > 5 ? "…" : "");
      session.element.setAttribute("aria-label", session.title);
      renderBar();
    }
    const row = add(session, { user: text }, false);
    finishTry("send");
    S.emit("nudge", { thread: folderOf(session).thread, force: 6 });
    if (session.state === "working" || session.card) {
      const label = document.createElement("small");
      label.className = "queued";
      label.textContent = "Queued";
      row.after(label);
      toEnd(session);
      (session.queue ??= []).push({ text, label });
      return fly(row, from);
    }
    if (text === example) {
      perform(session, runs.example);
      return fly(row, from);
    }
    readMessage(session);
    fly(row, from);
  };
  const readQueued = (session) => {
    const next = session.queue?.shift();
    if (!next) return;
    next.label.remove();
    readMessage(session);
  };
  const readMessage = async (session) => {
    go(session, "working");
    startPill(session, ["Reading your message"]);
    renderSide();
    await wait(1900);
    finish(session, { reply: `Nothing ran: this is a copy of Shuttle on a web page. In the app, ${agents[session.agent].name} would be reading \`${folderOf(session).name}\` by now. To see a whole run here, start a session and send the task that’s typed for you.` });
  };
  const fit = () => {
    host.classList.toggle("can-send", Boolean(input.value.trim()));
    host.classList.toggle("is-example", input.value === example);
    input.style.height = "auto";
    input.style.height = `${Math.min(input.scrollHeight, 110)}px`;
  };
  input.addEventListener("input", fit);
  $("[data-composer]").addEventListener("submit", (event) => {
    event.preventDefault();
    const text = input.value.trim();
    if (!text) return;
    input.value = "";
    fit();
    send(text);
  });

  // MARK: - Search
  const searchBox = $("[data-search]");
  const searchInput = $("[data-search-input]");
  let found = [];
  let chosen = 0;
  const snippet = (text, query) => {
    const at = text.toLowerCase().indexOf(query);
    const from = at < 44 ? 0 : text.indexOf(" ", at - 40) + 1;
    return `${from ? "…" : ""}${escape(text.slice(from, at))}<mark>${escape(text.slice(at, at + query.length))}</mark>${escape(text.slice(at + query.length))}`;
  };
  const wordsOf = (item) => (item.user ?? item.reply ?? item.code ?? "").replaceAll("`", "");
  const lookFor = (query) => sessions.filter((session) => !session.isBlank).map((session) => {
    const said = query && session.items.find((item) => wordsOf(item).toLowerCase().includes(query));
    return { session, said, isTitle: session.title.toLowerCase().includes(query) };
  }).filter(({ said, isTitle }) => said || isTitle).sort((a, b) => b.isTitle - a.isTitle || b.session.since - a.session.since);
  const showFound = () => {
    const query = searchInput.value.trim().toLowerCase();
    found = lookFor(query);
    chosen = 0;
    $("[data-search-results]").innerHTML = (query ? "" : '<h5 aria-level="3">Recent</h5>') + (found.map(({ session, said, isTitle }, i) => `<button class="result" data-result="${i}"><span class="name">${query && isTitle ? snippet(session.title, query) : escape(session.title)}</span><time>${ago(session.since)}</time><small>${folderOf(session).name} · ${agents[session.agent].name}</small>${said ? `<span class="said"><span>${said.user ? "You" : agents[session.agent].name}:</span> ${snippet(wordsOf(said), query)}</span>` : ""}</button>`).join("")
      || `<p class="none">No session mentions “${escape(searchInput.value.trim())}”</p>`);
    $("[data-search-count]").textContent = !query ? "" : found.length === 1 ? "1 session" : `${found.length} sessions`;
    showChosen();
  };
  const showChosen = () => searchBox.querySelectorAll(".result").forEach((row, i) => {
    row.classList.toggle("is-chosen", i === chosen);
    if (i === chosen) row.scrollIntoView({ block: "nearest" });
  });
  const openSearch = (text = "") => {
    closeSide();
    closeMenu();
    searchBox.hidden = false;
    searchInput.value = text;
    showFound();
    searchInput.focus({ preventScroll: true });
  };
  const closeSearch = () => { searchBox.hidden = true; };
  const leaveSearch = () => {
    closeSearch();
    const button = $('[data-do="search"]');
    (button.offsetParent && !phone.matches ? button : $(".side-button")).focus({ preventScroll: true });
  };
  const openFound = (index) => {
    const result = found[index];
    if (!result) return;
    const { session, said } = result;
    closeSearch();
    if (!hasRoom.matches) closePanel();
    open(session);
    session.element.focus({ preventScroll: true });
    if (said?.row) {
      const box = session.element;
      box.scrollTop += said.row.getBoundingClientRect().top - box.getBoundingClientRect().top - box.clientHeight / 3;
      said.row.classList.add("is-found");
      setTimeout(() => said.row.classList.remove("is-found"), 2000);
      finishTry("search");
    }
  };
  searchInput.addEventListener("input", showFound);
  searchBox.addEventListener("mousedown", (event) => { if (event.target !== searchInput) event.preventDefault(); });
  searchBox.addEventListener("click", (event) => {
    if (event.target === searchBox) return leaveSearch();
    const row = event.target.closest("[data-result]");
    if (row) openFound(Number(row.dataset.result));
  });
  searchBox.addEventListener("keydown", (event) => {
    event.stopPropagation();
    if (event.key === "Escape") return leaveSearch();
    const by = { ArrowDown: 1, ArrowUp: -1 }[event.key];
    if (by && found.length) { event.preventDefault(); searchInput.focus(); chosen = Math.max(0, Math.min(found.length - 1, chosen + by)); showChosen(); }
    if (event.key === "Enter" && event.target === searchInput) { event.preventDefault(); openFound(chosen); }
  });
  searchBox.addEventListener("focusout", (event) => { if (event.relatedTarget && !searchBox.contains(event.relatedTarget)) closeSearch(); });

  // MARK: - Clicks and keys
  host.addEventListener("click", (event) => {
    const button = event.target.closest("button, [data-do]");
    if (!menu.hidden && !event.target.closest("[data-menu-panel], .model")) closeMenu();
    if (!button) return;
    if (button.dataset.open) return pick(byId(button.dataset.open));
    if (button.dataset.fold) {
      const folder = folders.find(({ id }) => id === button.dataset.fold);
      folder.isClosed = !folder.isClosed;
      return renderSide();
    }
    if (button.dataset.file) { returnTo = button; return openPanel("diff", button.dataset.file); }
    const actions = {
      new: newSession,
      search: () => openSearch(),
      fold: () => {
        let isHidden;
        shiftStage(() => { isHidden = host.classList.toggle("no-side"); });
        side.parentElement.inert = isHidden;
        button.setAttribute("aria-expanded", String(!isHidden));
        button.setAttribute("aria-label", isHidden ? "Show sidebar" : "Hide sidebar");
        button.title = isHidden ? "Show sidebar" : "Hide sidebar";
      },
      side: () => { const isOpen = host.classList.toggle("has-side"); $(".side-button").setAttribute("aria-expanded", String(isOpen)); },
      next: () => open(waiting().find((session) => session !== current)),
      clear: () => { sessions.forEach((s) => { if (s.state === "finished") s.state = "idle"; }); renderSide(); },
      activity: () => { returnTo = button; panel?.kind === "activity" ? dismiss() : openPanel("activity"); },
      chat: () => { returnTo = button; if (panel?.kind === "chat") return closePanel(); openPanel("chat"); focusSide(); },
      close: dismiss,
      back: goBack,
      model: openMenu,
    };
    actions[button.dataset.do]?.();
  });

  let isOver = false;
  let isSeen = true;
  host.addEventListener("pointerenter", () => { isOver = true; });
  host.addEventListener("pointerleave", () => { isOver = false; });
  const canSeeChoice = (index) => {
    const box = deck.querySelector(`[data-choice="${index}"]`)?.getBoundingClientRect();
    return Boolean(box) && box.top >= 64 && box.bottom <= innerHeight;
  };
  document.addEventListener("keydown", (event) => {
    const active = document.activeElement;
    const isInside = host.contains(active);
    const isFree = active === document.body || !active;
    const isNumber = /^[1-9]$/.test(event.key);
    const isMeant = isOver || (isNumber && !hasAnswered);
    if (!isInside && !(isFree && isMeant)) return;
    if (event.metaKey || event.ctrlKey || event.altKey || event.repeat) return;
    if (!searchBox.hidden) { if (event.key === "Escape") leaveSearch(); return; }
    const isNote = Boolean(active.closest?.(".note"));
    if (event.key === "Enter" && isNote && active.tagName === "INPUT") { event.preventDefault(); return sendNote(); }
    if (event.key === "Escape") {
      if (!menu.hidden) { closeMenu(); return $(".model").focus({ preventScroll: true }); }
      if (host.classList.contains("has-side")) return closeSide();
      if (panel) return goBack();
      if (current.card && isInside) choose(denyIndex());
      return;
    }
    if (event.key === "Enter" && active === input && !event.shiftKey) {
      event.preventDefault();
      if (!input.value.trim() && current.card === "edit") return choose(0);
      return $("[data-composer]").requestSubmit();
    }
    const isTyping = active.matches?.("input, textarea") && (active !== input || input.value);
    if (current.card && !isTyping && isNumber && menu.hidden && canSeeChoice(Number(event.key) - 1)) { event.preventDefault(); choose(Number(event.key) - 1); }
  });

  const phone = matchMedia("(max-width: 699px)");
  phone.addEventListener("change", () => { side.parentElement.inert = !phone.matches && host.classList.contains("no-side"); });

  // MARK: - Things to try
  const tryBox = document.querySelector("[data-tries]");
  const tryList = [
    { id: "answer", text: "Allow the edit", hint: isTouch ? "Read the diff and tap Allow, or deny it with a note" : "Read the diff and press 1, or deny it with a note", go: () => { open(byId("refresh")); current.element.focus({ preventScroll: true }); } },
    { id: "watch", text: "Watch tests run", hint: "Open the e2e session and its Activity panel", go: () => { open(byId("e2e")); openPanel("activity"); } },
    { id: "search", text: "Find what was said", hint: `Search every session for “${lookup}”, then open the message`, go: () => openSearch(lookup) },
    { id: "send", text: "Hand it a task", hint: `A session opens with a task typed in. ${isTouch ? "Tap Send" : "Press Return"}`, go: () => newSession() },
  ];
  const renderTries = () => {
    tryBox.innerHTML = `<h2>Go on, it works <span>${tries.size} of ${tryList.length}</span></h2>${tryList.map((item) => `<button data-try="${item.id}" class="${tries.has(item.id) ? "is-done" : ""}"><span class="mark-open">${symbol("tryOpen")}</span><span class="mark-done">${symbol("tryDone")}</span><span><strong>${item.text}</strong><small>${tries.has(item.id) ? "Done" : item.hint}</small></span></button>`).join("")}`;
  };
  const finishTry = (id) => {
    if (tries.has(id)) return;
    tries.add(id);
    const focused = document.activeElement?.dataset?.try;
    renderTries();
    if (focused) tryBox.querySelector(`[data-try="${focused}"]`).focus({ preventScroll: true });
  };
  tryBox.addEventListener("click", (event) => {
    const button = event.target.closest("[data-try]");
    if (!button) return;
    if (matchMedia("(max-width: 1079px)").matches) closePanel();
    tryList.find((item) => item.id === button.dataset.try).go();
    const box = host.getBoundingClientRect();
    if (box.top < 60 || box.bottom > innerHeight + 200) host.scrollIntoView({ block: "center", behavior: S.still.matches ? "auto" : "smooth" });
  });

  // MARK: - Work that goes on by itself while the page is in view
  let seen = 0;
  new IntersectionObserver(([entry]) => { isSeen = entry.isIntersecting; host.classList.toggle("is-away", !isSeen); }).observe(host);
  setInterval(() => {
    if (!isSeen || document.hidden) return;
    seen += 1;
    sessions.forEach((session) => {
      if (session.state === "working" && session.pill) session.pill.querySelector("time").textContent = span(now() - session.pillStart);
      if (session.task && session === current) session.task.isWatched = true;
      if (session.task?.isWatched && !session.task.isDone) session.task.done = Math.min(session.task.total, session.task.done + 2);
      if (session.endsIn && (session.task ? session.task.done >= session.task.total : seen >= session.endsIn) && session.state === "working") {
        session.endsIn = 0;
        elementOf(session);
        finish(session, { ...session.end, completes: true });
      }
    });
    if (panel?.kind === "activity") {
      const task = current.task;
      const line = panelBox.querySelector("[data-task-line]");
      if (line && task) { line.textContent = `${task.done} of ${task.total} ${task.unit}`; panelBox.querySelector("[data-task-time]").textContent = span(now() - task.startedAt); if (task.isDone) openPanel("activity"); }
    }
    if (seen === 11) isLit = false;
    if (seen % 20 === 0) renderSide();
  }, 1000);

  renderTries();
  open(current, true);
  sessions.forEach((session) => { if (session.state === "working") elementOf(session); });
  renderSide();
})();
