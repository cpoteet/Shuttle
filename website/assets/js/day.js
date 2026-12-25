(() => {
  const S = window.Shuttle;
  const host = document.querySelector("[data-day-chart]");
  if (!host) return;
  const says = document.querySelector("[data-day-says]");
  const list = document.querySelector("[data-day-list]");

  // Minutes from 1:00 PM; work and waiting take turns, starting with work.
  const START = 13 * 60;
  const END = 180;
  const SOON = 2;
  const day = [
    { name: "Fix logout on token refresh", folder: "storefront", asks: ["npm install", "git push"], thread: 0, at: 0, parts: [14, 47, 22, 31, 12] },
    { name: "Invoices dated a day early", folder: "web-app", asks: ["Edit date.ts", "git push"], thread: 1, at: 40, parts: [18, 52, 15, 24, 20] },
    { name: "Speed up the e2e suite", folder: "api", asks: ["docker compose up"], thread: 2, at: 20, parts: [35, 64, 28] },
    { name: "Port the importer to async", folder: "ingest", asks: ["pip install httpx"], thread: 3, at: 5, parts: [62, 26, 40] },
    { name: "Prune merged branches", folder: "No folder", asks: ["git branch -d"], thread: 4, at: 70, parts: [9, 71, 11] },
  ];

  let mode = "late";
  let share = 0;
  let minute = 100;
  let size = { long: 0, wide: 0, isDown: false };
  let slide = 0;

  const partsAt = (session) => session.parts.map((length, i) => (i % 2 ? length + (SOON - length) * share : length));
  const segments = (session) => {
    let at = session.at;
    return partsAt(session).map((length, i) => { const part = { from: at, to: at + length, isWait: i % 2 === 1 }; at += length; return part; });
  };
  const clock = (value) => {
    const all = START + Math.round(value);
    return `${((Math.floor(all / 60) + 11) % 12) + 1}:${String(all % 60).padStart(2, "0")}`;
  };
  const totalWait = () => day.reduce((sum, session) => sum + segments(session).filter((part) => part.isWait).reduce((all, part) => all + part.to - part.from, 0), 0);
  const allDone = () => Math.max(...day.map((session) => segments(session).at(-1).to));
  const span = (value) => {
    const whole = Math.round(value);
    return whole < 60 ? `${whole} min` : `${Math.floor(whole / 60)} h ${whole % 60 ? `${whole % 60} min` : ""}`.trim();
  };

  const svg = document.createElementNS("http://www.w3.org/2000/svg", "svg");
  host.append(svg);

  const measure = () => {
    const width = host.clientWidth;
    const isDown = width < 700;
    const wrap = document.querySelector(".day .wrap");
    const style = getComputedStyle(wrap);
    const side = wrap.getBoundingClientRect().left + parseFloat(style.paddingLeft);
    size = isDown
      ? { isDown, width, height: 660, from: 74, to: 636, first: side + 74, gap: (width - 2 * side - 74 - 14) / 4 }
      : { isDown, width, height: 418, from: side, to: width - side, first: 92, gap: 66 };
    svg.setAttribute("viewBox", `0 0 ${size.width} ${size.height}`);
    svg.style.height = `${size.height}px`;
    draw();
  };
  const along = (value) => size.from + ((size.to - size.from) * value) / END;
  const across = (index) => size.first + size.gap * index;
  const at = (a, b) => (size.isDown ? `${b.toFixed(1)} ${a.toFixed(1)}` : `${a.toFixed(1)} ${b.toFixed(1)}`);

  // Working weaves, waiting lies flat, as in the app.
  const wave = (from, to, middle, index) => {
    const start = along(from);
    const end = along(to);
    const high = size.isDown ? 9 : 13;
    let path = "";
    for (let a = start; ; a = Math.min(end, a + 1.5)) {
      const edge = Math.min(1, (a - start) / 12, (end - a) / 12);
      path += `${path ? "L" : "M"}${at(a, middle + high * edge * Math.sin((a / 34) * 2 * Math.PI + (index % 2 ? slide : -slide)))}`;
      if (a >= end) return path;
    }
  };

  const draw = () => {
    if (!size.width) return;
    const { isDown } = size;
    const colors = S.dark;
    const parts = [];
    for (let hour = 0; hour <= 3; hour++) {
      const a = along(hour * 60);
      parts.push(isDown ? `<text x="${size.first - 74}" y="${a + 5}">${clock(hour * 60)}</text>` : `<text x="${a}" y="30" text-anchor="${hour === 0 ? "start" : hour === 3 ? "end" : "middle"}">${clock(hour * 60)}</text>`);
    }
    day.forEach((session, index) => {
      const middle = across(index);
      const list = segments(session);
      const done = list.at(-1).to;
      const color = colors[session.thread];
      const before = isDown ? 0 : -20;
      const after = isDown ? size.height : size.width + 20;
      parts.push(`<path d="M${at(before, middle)}L${at(along(session.at), middle)}M${at(along(done), middle)}L${at(after, middle)}" stroke="${color}" stroke-width="2" stroke-opacity=".32" fill="none"/>`);
      list.forEach((part, i) => {
        if (part.isWait) {
          parts.push(`<path d="M${at(along(part.from), middle)}L${at(along(part.to), middle)}" stroke="${color}" stroke-width="3" stroke-dasharray="1 8" stroke-linecap="round" fill="none"/>`);
          const long = along(part.to) - along(part.from);
          const ask = `“${session.asks[(i - 1) / 2]}” waited ${span(part.to - part.from)}`;
          const label = long > ask.length * 7 + 34 ? ask : `waited ${span(part.to - part.from)}`;
          const middleOfWait = along(part.from) + long / 2;
          const half = label.length * 3.5;
          const nameEnds = size.from + session.name.length * 7.9;
          if (!isDown && long > 104 && middleOfWait - half > nameEnds) parts.push(`<text class="wait" opacity="${Math.min(1, (long - 104) / 40).toFixed(2)}" x="${middleOfWait}" y="${middle - 12}" text-anchor="middle">${label}</text>`);
          parts.push(`<circle cx="${isDown ? middle : along(part.from)}" cy="${isDown ? along(part.from) : middle}" r="6.500" fill="${color}"/>`);
        } else parts.push(`<path d="${wave(part.from, part.to, middle, index)}" stroke="${color}" stroke-width="6" stroke-linecap="round" stroke-linejoin="round" fill="none"/>`);
      });
      parts.push(isDown ? `<text class="name" transform="translate(${middle - 28} ${size.from - 8}) rotate(90)">${session.name}</text>` : `<text class="name" x="${size.from}" y="${middle - 25}">${session.name}</text>`);
    });
    svg.querySelector("g.drawn")?.remove();
    const group = document.createElementNS("http://www.w3.org/2000/svg", "g");
    group.setAttribute("class", "drawn");
    group.setAttribute("aria-hidden", "true");
    group.innerHTML = parts.join("");
    svg.insertBefore(group, handle);
    placeHandle();
    tell();
  };

  // MARK: - The shuttle
  const handle = document.createElementNS("http://www.w3.org/2000/svg", "g");
  handle.setAttribute("class", "handle");
  handle.setAttribute("tabindex", "0");
  handle.setAttribute("role", "slider");
  handle.setAttribute("aria-label", "Time of day");
  handle.setAttribute("aria-valuemin", "0");
  handle.setAttribute("aria-valuemax", String(END));
  handle.innerHTML = `<g class="body">
    <path class="boat" d="M-74 0C-52 -25 -30 -27 0 -27S52 -25 74 0C52 25 30 27 0 27S-52 25 -74 0Z" fill="#f5e6c8"/>
    <g fill="none" stroke-width="3">${S.dark.slice(0, 4).map((color, i) => `<path d="M-56 ${-4.500 + i * 3}H-38M38 ${-4.500 + i * 3}H56" stroke="${["#d9263e", "#f46036", "#f9b233", "#2a9d8f"][i]}"/>`).join("")}</g>
    <text class="now" y="8"></text><rect x="-90" y="-46" width="180" height="92" fill="transparent"/></g>`;
  const string = document.createElementNS("http://www.w3.org/2000/svg", "path");
  string.setAttribute("stroke", "#fff6e6");
  string.setAttribute("stroke-width", "2");
  svg.append(string, handle);
  const placeHandle = () => {
    const a = along(minute);
    const body = handle.querySelector(".body");
    if (size.isDown) {
      string.setAttribute("d", `M90 ${a}H${size.width}`);
      body.setAttribute("transform", `translate(52 ${a}) scale(.64)`);
    } else {
      string.setAttribute("d", `M${a} 44V${size.height - 40}`);
      body.setAttribute("transform", `translate(${Math.max(84, Math.min(size.width - 84, a))} ${size.height - 28})`);
    }
    handle.querySelector(".now").textContent = clock(minute);
    handle.setAttribute("aria-valuenow", String(Math.round(minute)));
  };

  const { icon, symbol } = S;
  const tell = () => {
    const state = day.map((session) => {
      const all = segments(session);
      const part = all.find((one) => minute >= one.from && minute < one.to);
      if (minute < session.at) return { session, kind: "none" };
      if (!part) return { session, kind: "done", since: minute - all.at(-1).to };
      return { session, kind: part.isWait ? "waits" : "works", since: minute - part.from };
    });
    const of = (kind) => state.filter((one) => one.kind === kind).sort((a, b) => b.since - a.since);
    const needs = of("waits");
    const works = of("works");
    const done = of("done");
    const line = (one, art, word) => `<div class="line ${one.kind}">${art}<span>${one.session.name}</span><time>${one.since < 1 ? "now" : `${Math.round(one.since)}m`}</time><small>${word} · ${one.session.folder}<i style="background:${S.dark[one.session.thread]}"></i></small></div>`;
    const group = (name, items, art, word) => (items.length ? `<div class="group-head"><h4 aria-level="3">${name}</h4><span>${items.length}</span></div>${items.map((one) => line(one, art, word)).join("")}` : "");
    const weave = icon('<path d="M1 8c2.300-6 4.700-6 7 0s4.700 6 7 0" stroke="#ff7a45"/><path d="M1 8c2.300 6 4.700 6 7 0s4.700-6 7 0" stroke="#3dbfae"/>', 16, 2);
    list.innerHTML = group("Needs you", needs, symbol("shield"), "Needs approval") + group("Working", works, weave, "Working") + group("Finished", done, symbol("finished"), "Finished");

    const time = clock(minute);
    const longest = needs[0];
    const count = ["No", "One", "Two", "Three", "Four", "Five"];
    let text;
    if (minute >= allDone()) text = `At ${time}, everything is done. In all, agents waited <b>${span(totalWait())}</b> for an answer. The last one finished at ${clock(allDone())}.`;
    else if (!needs.length) text = `At ${time}, nothing needs you. ${count[works.length]} ${works.length === 1 ? "session is" : "sessions are"} working.`;
    else text = `At ${time}, <b>${count[needs.length].toLowerCase()} ${needs.length === 1 ? "session needs" : "sessions need"} you</b>. ${needs.length > 1 ? "The first has" : "It has"} been waiting ${Math.round(longest.since) < 1 ? "less than a minute" : span(longest.since)}.`;
    says.innerHTML = `<span>${text}</span>`;
    handle.setAttribute("aria-valuetext", says.textContent);
  };

  let used = false;
  const move = (value) => {
    const next = Math.max(0, Math.min(END, value));
    slide += (next - minute) * 0.16;
    minute = next;
    draw();
    if (!used) { used = true; S.weave(3, "twill", "You dragged an afternoon", true); }
  };
  const fromPointer = (event) => {
    const box = svg.getBoundingClientRect();
    const spot = size.isDown ? event.clientY - box.top : event.clientX - box.left;
    return ((spot - size.from) / (size.to - size.from)) * END;
  };
  let holds = null;
  // On a phone the chart runs down the page, so only the shuttle drags; elsewhere a tap moves it and a swipe scrolls.
  host.addEventListener("click", (event) => { if (size.isDown && !event.target.closest(".handle")) move(fromPointer(event)); });
  host.addEventListener("pointerdown", (event) => {
    if (event.button || (event.pointerType !== "mouse" && !event.target.closest(".handle"))) return;
    holds = event.pointerId;
    host.setPointerCapture(holds);
    move(fromPointer(event));
    handle.focus({ preventScroll: true });
    event.preventDefault();
  });
  host.addEventListener("pointermove", (event) => { if (holds === event.pointerId) move(fromPointer(event)); });
  handle.addEventListener("touchstart", (event) => event.preventDefault(), { passive: false });
  const drop = () => { holds = null; };
  host.addEventListener("pointerup", drop);
  host.addEventListener("pointercancel", drop);
  handle.addEventListener("keydown", (event) => {
    const by = { ArrowRight: 5, ArrowUp: size.isDown ? -5 : 5, ArrowLeft: -5, ArrowDown: size.isDown ? 5 : -5, PageUp: 30, PageDown: -30 }[event.key];
    const to = { Home: 0, End: END }[event.key];
    if (by === undefined && to === undefined) return;
    event.preventDefault();
    move(to ?? minute + by);
  });

  S.segmented(document.querySelector("[data-day-mode]"), (value) => {
    mode = value;
    const from = share;
    const goal = mode === "soon" ? 1 : 0;
    S.weave(goal ? 2 : 1, "back", goal ? "You answered in two minutes" : "You noticed late");
    if (S.still.matches) { share = goal; draw(); return; }
    const began = performance.now();
    const run = (time) => {
      if ((mode === "soon" ? 1 : 0) !== goal) return;
      const t = Math.min(1, (time - began) / 420);
      share = from + (goal - from) * (1 - (1 - t) ** 4);
      draw();
      if (t < 1) requestAnimationFrame(run);
    };
    requestAnimationFrame(run);
  });

  new ResizeObserver(() => requestAnimationFrame(measure)).observe(host);
})();
