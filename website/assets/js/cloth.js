(() => {
  const S = window.Shuttle;
  const host = document.querySelector("[data-cloth]");
  const canvas = host?.querySelector("canvas");
  const tip = host?.querySelector("[data-cloth-tip]");
  const says = document.querySelector("[data-cloth-says]");
  const colors = S.light;
  const BASE = "#f5e6c8";
  const PLAIN = [
    { color: 4, pattern: "plain", label: "The page’s own thread" },
    { color: 3, pattern: "plain", label: "The page’s own thread" },
  ];
  let shown = 0;
  let isSeen = false;

  const rows = () => (S.rows.length ? S.rows : PLAIN);
  // Which warp threads a row passes over; the rest hide it.
  const over = {
    plain: (x, y) => (x + y) % 2 === 0,
    twill: (x, y) => (x + y) % 4 < 2,
    back: (x, y) => (((x - y) % 4) + 4) % 4 < 2,
  };
  // Few rows are woven wide; many get narrower until all fit, and then the latest ones do.
  const planFor = (cells) => {
    const list = rows().slice(-Math.max(1, Math.floor(cells / 2)));
    return { list, picks: Math.max(2, Math.min(6, Math.floor(cells / list.length))) };
  };

  const mix = (hex, by) => {
    const value = parseInt(hex.slice(1), 16);
    const part = (shift) => Math.max(0, Math.min(255, Math.round(((value >> shift) & 255) * by)));
    return `rgb(${part(16)} ${part(8)} ${part(0)})`;
  };

  // Each thread is drawn where it lies on top, as one piece from where it comes up to where it goes under.
  const paint = (context, width, height, cell, limit = Infinity, cells = undefined) => {
    const down = Math.ceil(height / cell);
    const { list, picks } = planFor(cells ?? down);
    const right = Math.ceil(width / cell);
    const woven = Math.min(down, limit);
    const rowAt = (y) => list[Math.floor(y / picks) % list.length];
    const isWeft = (x, y) => over[rowAt(y).pattern](x, y);
    const slim = cell * 0.1;
    const float = (x, y, wide, high, color, isAcross) => {
      const round = cell * 0.36;
      context.fillStyle = color;
      context.beginPath();
      context.roundRect(x, y, wide, high, round);
      context.fill();
      context.fillStyle = "rgb(255 255 255 / .16)";
      context.beginPath();
      if (isAcross) context.roundRect(x + cell * 0.18, y + high * 0.14, wide - cell * 0.36, high * 0.24, round);
      else context.roundRect(x + wide * 0.16, y + cell * 0.18, wide * 0.24, high - cell * 0.36, round);
      context.fill();
    };
    context.clearRect(0, 0, width, height);
    context.fillStyle = "#12283d";
    context.fillRect(0, 0, width, woven * cell);
    for (let x = 0; x < right; x++) {
      const color = x % 12 === 0 ? "#24486b" : mix(BASE, 0.95);
      for (let y = 0; y < woven; y++) {
        if (isWeft(x, y)) continue;
        let long = 1;
        while (y + long < woven && !isWeft(x, y + long)) long++;
        float(x * cell + slim, y * cell - slim, cell - 2 * slim, long * cell + 2 * slim, color, false);
        y += long;
      }
    }
    for (let y = 0; y < woven; y++) {
      const color = y % picks === picks - 1 ? BASE : rowAt(y).color === 4 ? "#24486b" : colors[rowAt(y).color];
      for (let x = -4; x < right; x++) {
        if (!isWeft(x + 12, y)) continue;
        let long = 1;
        while (x + long < right && isWeft(x + long + 12, y)) long++;
        float(x * cell - slim, y * cell + slim, long * cell + 2 * slim, cell - 2 * slim, color, true);
        x += long;
      }
    }
    if (limit < down) {
      const from = limit * cell;
      for (let x = 0; x < right; x++) {
        context.fillStyle = x % 12 === 0 ? "#f46036" : BASE;
        context.globalAlpha = 0.75;
        context.fillRect((x + 0.36) * cell, from, Math.max(1, cell * 0.28), height - from);
      }
      context.globalAlpha = 1;
    }
  };

  // MARK: - The swatch in the header, a row for each thing done
  const swatch = document.querySelector("[data-swatch]");
  const patch = () => {
    const count = S.rows.length;
    swatch.hidden = !count;
    if (!count) return;
    swatch.setAttribute("aria-label", `Your cloth, ${count} ${count === 1 ? "row" : "rows"}`);
    swatch.title = "See what you’ve woven";
    const small = swatch.firstElementChild ?? swatch.appendChild(document.createElement("canvas"));
    small.width = 102;
    small.height = 102;
    const context = small.getContext("2d");
    context.fillStyle = BASE;
    context.fillRect(0, 0, 102, 102);
    const shownRows = S.rows.slice(-6);
    shownRows.forEach((row, i) => {
      for (let y = 0; y < 3; y++) for (let x = 0; x < 18; x++) {
        if (!over[row.pattern](x, y)) continue;
        context.fillStyle = colors[row.color];
        context.fillRect(x * 5.7, 102 - (shownRows.length - i) * 17 + y * 5.7, 5.7, 5.7);
      }
    });
  };
  S.on("weave", patch);
  patch();
  if (!host) return;

  const cellFor = (width) => (width < 700 ? 7 : 9);
  const draw = () => {
    const ratio = Math.min(devicePixelRatio || 1, 2);
    const width = host.clientWidth;
    const height = host.clientHeight;
    if (!width) return;
    canvas.width = width * ratio;
    canvas.height = height * ratio;
    const context = canvas.getContext("2d");
    context.setTransform(ratio, 0, 0, ratio, 0, 0);
    const cell = cellFor(width);
    paint(context, width, height, cell, shown, goal());
    if (crossing) layRow(context, width, height, cell);
  };

  const goal = () => Math.ceil(host.clientHeight / cellFor(host.clientWidth)) - 9;
  let crossing = null;
  const CROSSINGS = 8;
  // Cloth appears behind the shuttle, from the side it came from.
  const layRow = (context, width, height, cell) => {
    const { from, to, share, isBack } = crossing;
    const x = isBack ? width + 80 - share * (width + 160) : share * (width + 160) - 80;
    context.save();
    context.beginPath();
    context.rect(isBack ? x : 0, from * cell, isBack ? width - x : Math.max(0, x), (to - from) * cell);
    context.clip();
    paint(context, width, height, cell, to, goal());
    context.restore();
    const y = ((from + to) / 2) * cell;
    context.fillStyle = "#f5e6c8";
    context.beginPath();
    context.moveTo(x - 74, y);
    context.bezierCurveTo(x - 52, y - 25, x - 30, y - 27, x, y - 27);
    context.bezierCurveTo(x + 30, y - 27, x + 52, y - 25, x + 74, y);
    context.bezierCurveTo(x + 52, y + 25, x + 30, y + 27, x, y + 27);
    context.bezierCurveTo(x - 30, y + 27, x - 52, y + 25, x - 74, y);
    context.fill();
    colors.slice(0, 4).forEach((color, i) => { context.fillStyle = color; context.fillRect(x - 18, y - 7 + i * 3.6, 36, 3.6); });
  };

  // Weaves itself once, when it first comes into view.
  const weaveIn = () => {
    const began = performance.now();
    const all = goal();
    const run = (time) => {
      const t = Math.min(1, (time - began) / 2000) * CROSSINGS;
      const index = Math.floor(t);
      shown = Math.round((all * index) / CROSSINGS);
      crossing = index < CROSSINGS ? { from: shown, to: Math.round((all * (index + 1)) / CROSSINGS), share: t - index, isBack: index % 2 === 1 } : null;
      draw();
      if (crossing) requestAnimationFrame(run); else tell();
    };
    requestAnimationFrame(run);
  };
  const tell = () => {
    const count = S.rows.length ? planFor(goal()).list.length : 0;
    const latest = count < S.rows.length ? "latest " : "";
    says.textContent = count
      ? `A shuttle carries thread back and forth until there’s cloth. This piece repeats the ${latest}${count === 1 ? "one thing" : `${["", "", "two", "three", "four", "five", "six", "seven", "eight", "nine"][count] ?? count} things`} you did here. ${matchMedia("(pointer: coarse)").matches ? "Tap" : "Point at"} a row to see which.`
      : "A shuttle carries thread back and forth until there’s cloth. Yours is still plain. Everything you try on this page adds a row.";
  };

  new IntersectionObserver(([entry], observer) => {
    if (!entry.isIntersecting) return;
    observer.disconnect();
    isSeen = true;
    if (S.still.matches) { shown = goal(); draw(); } else weaveIn();
  }, { threshold: 0.3 }).observe(host);

  const point = (event) => {
    const box = host.getBoundingClientRect();
    const y = Math.floor((event.clientY - box.top) / cellFor(box.width));
    if (y < 0 || y >= shown) { tip.hidden = true; return; }
    const { list, picks } = planFor(goal());
    tip.textContent = list[Math.floor(y / picks) % list.length].label;
    tip.hidden = false;
    const x = Math.min(box.width - tip.offsetWidth - 12, Math.max(12, event.clientX - box.left + 14));
    tip.style.transform = `translate(${x}px, ${Math.max(8, event.clientY - box.top - tip.offsetHeight - 12)}px)`;
  };
  host.addEventListener("pointermove", point);
  host.addEventListener("pointerdown", point);
  host.addEventListener("pointerleave", (event) => { if (event.pointerType === "mouse") tip.hidden = true; });

  document.querySelector("[data-cloth-save]").addEventListener("click", (event) => {
    const ratio = Math.min(devicePixelRatio || 1, 3);
    const sheet = document.createElement("canvas");
    sheet.width = Math.round(screen.width * ratio);
    sheet.height = Math.round(screen.height * ratio);
    paint(sheet.getContext("2d"), sheet.width, sheet.height, Math.round(9 * ratio));
    const link = document.createElement("a");
    link.download = "my-shuttle-cloth.png";
    link.href = sheet.toDataURL("image/png");
    link.click();
    const button = event.currentTarget;
    const words = button.textContent;
    button.textContent = "Saved to your downloads";
    setTimeout(() => { button.textContent = words; }, 2400);
  });

  S.on("weave", () => { tell(); if (isSeen && !crossing) { shown = goal(); draw(); } });
  S.on("theme", draw);
  new ResizeObserver(() => { if (isSeen && !crossing) shown = goal(); draw(); }).observe(host);
  tell();
})();
