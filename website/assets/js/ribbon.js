(() => {
  const S = window.Shuttle;
  const hero = document.querySelector("[data-hero]");
  const canvas = document.querySelector("[data-ribbon]");
  if (!canvas) return;
  const paint = canvas.getContext("2d");

  const COUNT = 260;
  const DRAW_TIME = 1150;
  const DRAW_GAP = 45;
  const LOOP = [2600, 3200];

  let points = [];
  let normals = [];
  let band = 0;
  let step = 0;
  let length = 0;
  let size = { width: 0, height: 0 };
  let startedAt = 0;
  let frame = 0;
  let last = 0;
  let isSeen = true;

  const swing = Array.from({ length: 5 }, () => new Float32Array(COUNT));
  const speed = Array.from({ length: 5 }, () => new Float32Array(COUNT));
  const weaving = [0, 0, 0, 0, 0];
  let working = new Set();

  // The icon's S, stretched to the page: in at the top right, out at the left edge.
  const lay = () => {
    const box = hero.getBoundingClientRect();
    const app = document.querySelector("[data-window]").getBoundingClientRect();
    const ratio = Math.min(devicePixelRatio || 1, 2);
    size = { width: box.width, height: box.height };
    canvas.width = Math.round(box.width * ratio);
    canvas.height = Math.round(box.height * ratio);
    paint.setTransform(ratio, 0, 0, ratio, 0, 0);

    const { width } = size;
    const isPhone = width < 700;
    const isTablet = !isPhone && width < 1080;
    const appTop = app.top - box.top;
    band = isPhone ? 84 : isTablet ? 96 : Math.min(196, Math.max(120, width * 0.128));
    step = band / 5;
    const radius = isPhone ? 70 : isTablet ? 78 : band * 0.86;
    const top = isPhone ? appTop - 32 : Math.max(band / 2 + 22, appTop - radius * 1.98);
    const left = isPhone ? width * 0.42 : isTablet ? width - 78 : Math.max(width * 0.68, 660 + band / 2 + radius);
    const right = isPhone ? width - radius - 12 : Math.max(left, Math.min(width - radius - band / 2 - 8, app.right - box.left - 40));

    const cue = document.querySelector("[data-cue]");
    cue.style.left = `${left + 44 - cue.parentElement.getBoundingClientRect().left + box.left}px`;
    cue.style.top = `${top + radius - cue.offsetHeight / 2}px`;

    const path = [];
    const line = (x0, y0, x1, y1) => {
      const parts = Math.max(2, Math.ceil(Math.hypot(x1 - x0, y1 - y0) / 6));
      for (let i = 0; i < parts; i++) path.push([x0 + ((x1 - x0) * i) / parts, y0 + ((y1 - y0) * i) / parts]);
    };
    const turn = (cx, cy, from, to) => {
      const parts = Math.ceil((Math.abs(to - from) * radius) / 6);
      for (let i = 0; i < parts; i++) {
        const angle = from + ((to - from) * i) / parts;
        path.push([cx + radius * Math.cos(angle), cy + radius * Math.sin(angle)]);
      }
    };
    line(width + band, top, left, top);
    turn(left, top + radius, -Math.PI / 2, (-Math.PI * 3) / 2);
    line(left, top + 2 * radius, right, top + 2 * radius);
    turn(right, top + 3 * radius, -Math.PI / 2, Math.PI / 2);
    line(right, top + 4 * radius, -band, top + 4 * radius);

    const along = [0];
    for (let i = 1; i < path.length; i++) along.push(along[i - 1] + Math.hypot(path[i][0] - path[i - 1][0], path[i][1] - path[i - 1][1]));
    length = along.at(-1);
    points = [];
    let j = 0;
    for (let i = 0; i < COUNT; i++) {
      const at = (length * i) / (COUNT - 1);
      while (j < along.length - 2 && along[j + 1] < at) j++;
      const share = (at - along[j]) / (along[j + 1] - along[j] || 1);
      points.push([path[j][0] + (path[j + 1][0] - path[j][0]) * share, path[j][1] + (path[j + 1][1] - path[j][1]) * share]);
    }
    normals = points.map((_, i) => {
      const a = points[Math.max(0, i - 1)];
      const b = points[Math.min(COUNT - 1, i + 1)];
      const long = Math.hypot(b[0] - a[0], b[1] - a[1]) || 1;
      return [(b[1] - a[1]) / long, -(b[0] - a[0]) / long];
    });
    wake();
  };

  const lane = (thread) => (thread - 2) * step;

  const place = (thread, i, time) => {
    const at = i / (COUNT - 1);
    const wave = weaving[thread] * step * 0.56
      * Math.sin((at * length) / 66 + thread * 1.26 + ((thread % 2 ? 1 : -1) * time * 2 * Math.PI) / LOOP[thread % 2]);
    const away = lane(thread) + swing[thread][i] + wave;
    return [points[i][0] + normals[i][0] * away, points[i][1] + normals[i][1] * away];
  };

  const drawn = (thread, now) => {
    if (S.still.matches) return 1;
    const t = Math.min(1, Math.max(0, (now - startedAt - thread * DRAW_GAP) / DRAW_TIME));
    return t < 0.5 ? 4 * t ** 3 : 1 - (-2 * t + 2) ** 3 / 2;
  };

  const draw = (now) => {
    paint.clearRect(0, 0, size.width, size.height);
    paint.lineWidth = step + 1;
    paint.lineJoin = "round";
    const colors = S.threads();
    for (let thread = 0; thread < 5; thread++) {
      const upTo = drawn(thread, now) * (COUNT - 1);
      if (upTo <= 0) continue;
      paint.strokeStyle = colors[thread];
      const end = Math.floor(upTo);
      const line = [];
      for (let i = 0; i <= end; i++) line.push(place(thread, i, now));
      if (end < COUNT - 1) {
        const next = place(thread, end + 1, now);
        const tip = line.at(-1);
        line.push([tip[0] + (next[0] - tip[0]) * (upTo - end), tip[1] + (next[1] - tip[1]) * (upTo - end)]);
      }
      paint.beginPath();
      paint.moveTo(...line[0]);
      for (let i = 1; i < line.length - 1; i++) paint.quadraticCurveTo(line[i][0], line[i][1], (line[i][0] + line[i + 1][0]) / 2, (line[i][1] + line[i + 1][1]) / 2);
      paint.lineTo(...line.at(-1));
      paint.stroke();
    }
  };

  // A string fixed at both ends; one step is 1/120 s.
  const settle = () => {
    let energy = 0;
    for (let thread = 0; thread < 5; thread++) {
      const u = swing[thread];
      const v = speed[thread];
      for (let i = 1; i < COUNT - 1; i++) v[i] = (v[i] + 0.34 * (u[i - 1] - 2 * u[i] + u[i + 1]) - 0.012 * u[i]) * 0.984;
      for (let i = 1; i < COUNT - 1; i++) {
        u[i] = Math.max(-step * 1.7, Math.min(step * 1.7, u[i] + v[i]));
        energy = Math.max(energy, Math.abs(u[i]), Math.abs(v[i]) * 4);
      }
    }
    return energy > 0.12;
  };

  const tick = (now) => {
    frame = 0;
    const steps = Math.min(4, Math.max(1, Math.round((now - last) / 8.3)));
    last = now;
    let moves = false;
    for (let i = 0; i < steps; i++) moves = settle();
    for (let thread = 0; thread < 5; thread++) {
      const goal = working.has(thread) ? 1 : 0;
      weaving[thread] += (goal - weaving[thread]) * (S.still.matches ? 1 : Math.min(1, 0.022 * steps));
      if (Math.abs(goal - weaving[thread]) < 0.004) weaving[thread] = goal;
      else moves = true;
    }
    const isDrawing = !S.still.matches && now < startedAt + DRAW_TIME + 5 * DRAW_GAP;
    draw(S.still.matches ? 0 : now);
    if (!isSeen || S.still.matches && !moves) return;
    if (moves || isDrawing) frame = requestAnimationFrame(tick);
    else if (working.size) frame = setTimeout(() => { frame = requestAnimationFrame(tick); }, 24);
  };
  const wake = () => {
    if (!points.length) return;
    clearTimeout(frame);
    cancelAnimationFrame(frame);
    if (!frame) last = performance.now();
    frame = requestAnimationFrame(tick);
  };

  const push = (thread, i, force, isTouch = true) => {
    if (S.still.matches) return;
    for (let k = -9; k <= 9; k++) {
      const at = i + k;
      if (at > 0 && at < COUNT - 1) speed[thread][at] += force * Math.exp(-(k * k) / 18);
    }
    if (isTouch) {
      S.pluck(thread, Math.abs(force) / 5);
      S.weave(thread, "twill", "You plucked a thread", true);
    }
    wake();
  };

  let before = null;
  const nearest = (x, y) => {
    let best = -1;
    let closest = Infinity;
    for (let i = 0; i < COUNT; i++) {
      const away = (points[i][0] - x) ** 2 + (points[i][1] - y) ** 2;
      if (away < closest) { closest = away; best = i; }
    }
    return { i: best, across: (x - points[best][0]) * normals[best][0] + (y - points[best][1]) * normals[best][1] };
  };
  hero.addEventListener("pointermove", (event) => {
    if (!points.length || event.target.closest("[data-window]")) { before = null; return; }
    const box = canvas.getBoundingClientRect();
    const here = nearest(event.clientX - box.left, event.clientY - box.top);
    if (before && Math.abs(here.i - before.i) < 14 && Math.abs(here.across) < band) {
      const moved = here.across - before.across;
      for (let thread = 0; thread < 5; thread++) {
        const at = lane(thread);
        if ((before.across - at) * (here.across - at) < 0) push(thread, here.i, Math.max(-6, Math.min(6, moved * 0.42)));
      }
    }
    before = here;
  }, { passive: true });
  hero.addEventListener("pointerleave", () => { before = null; });
  hero.addEventListener("pointerdown", (event) => {
    if (!points.length || event.target.closest("[data-window], a, button")) return;
    const box = canvas.getBoundingClientRect();
    const here = nearest(event.clientX - box.left, event.clientY - box.top);
    if (Math.abs(here.across) > band / 2) return;
    push(Math.max(0, Math.min(4, Math.round(2 + here.across / step))), here.i, 5.5);
  });

  new IntersectionObserver(([entry]) => { isSeen = entry.isIntersecting; if (isSeen) wake(); }).observe(canvas);
  S.on("theme", wake);
  S.on("working", (threads) => { working = new Set(threads); wake(); });
  S.on("nudge", ({ thread, force }) => push(thread, Math.round(COUNT * 0.24), force, false));
  startedAt = performance.now() + 120;
  addEventListener("load", () => { lay(); new ResizeObserver(() => requestAnimationFrame(lay)).observe(hero); });
})();
