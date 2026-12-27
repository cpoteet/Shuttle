import { BEAT, answers, call, denial, drawS, land, peeks, quiet, rise, says, stops, tagline, together, windowLine, wink } from "./timeline.mjs";

const query = new URLSearchParams(location.search);
const isWide = query.get("shape") === "wide";
const W = isWide ? 1920 : 1080;
const H = isWide ? 1080 : 1350;
const words = {
  call: query.get("call") ?? "Download today",
  ask: query.get("ask") ?? "shuttle.siolon.com",
};

const canvas = document.querySelector("canvas");
canvas.width = W;
canvas.height = H;
const c = canvas.getContext("2d");

const cream = "#fff5e2", night = "#1b3a57", white = "#ffffff", ink = "#1b3a57";
const color = ["#d9263e", "#f46036", "#f9b233", "#2a9d8f", "#1b3a57"];
const onNight = [...color.slice(0, 4), "#f5e6c8"];

// MARK: - Time

const clamp = (x, low = 0, high = 1) => Math.min(high, Math.max(low, x));
const span = (b, from, beats) => clamp((b - from) / beats);
const mix = (a, b, x) => a + (b - a) * x;
const outCubic = (x) => 1 - (1 - x) ** 3;
const inCubic = (x) => x ** 3;
const inOut = (x) => (x < 0.5 ? 4 * x ** 3 : 1 - (-2 * x + 2) ** 3 / 2);
const back = (x, s = 1.9) => (x <= 0 ? 0 : x >= 1 ? 1 : 1 + (s + 1) * (x - 1) ** 3 + s * (x - 1) ** 2);
const wobble = (b, from, size = 1, rate = 1.9) => (b < from ? 0 : size * Math.exp(-(b - from) * 2.6) * Math.sin((b - from) * Math.PI * 2 * rate));
const noise = (n) => { const x = Math.sin(n * 127.1 + 311.7) * 43758.5453; return x - Math.floor(x); };

// MARK: - Threads

const smooth = (points, width, paint) => {
  if (points.length < 2) return;
  c.strokeStyle = paint;
  c.lineWidth = width;
  c.lineCap = "round";
  c.lineJoin = "round";
  c.beginPath();
  c.moveTo(...points[0]);
  for (let i = 1; i < points.length - 1; i++) c.quadraticCurveTo(...points[i], (points[i][0] + points[i + 1][0]) / 2, (points[i][1] + points[i + 1][1]) / 2);
  c.lineTo(...points.at(-1));
  c.stroke();
};

const blinks = (b, who) => {
  const turn = 5.3 + who * 0.9;
  const x = (b + who * 2.1) % turn;
  return x < 0.28 ? Math.sin((x / 0.28) * Math.PI) : 0;
};

// Two eyes that sit on the head's upper edge. look: where the pupils point, -1 to 1.
const eyes = (x, y, width, { look = [0, 0], lid = 0, mood = "open", paint, wide = 1 } = {}) => {
  const r = width * 0.27 * wide;
  for (const side of [-1, 1]) {
    const ex = x + side * r * 1.02, ey = y - width * 0.24;
    if (mood === "happy" || mood === "asleep") {
      c.strokeStyle = paint === "#f5e6c8" ? night : white;
      c.lineWidth = width * 0.085;
      c.lineCap = "round";
      c.beginPath();
      if (mood === "happy") c.arc(ex, ey + r * 0.5, r * 0.68, Math.PI * 1.12, Math.PI * 1.88);
      else c.arc(ex, ey - r * 0.1, r * 0.68, Math.PI * 0.12, Math.PI * 0.88);
      c.stroke();
      continue;
    }
    c.save();
    c.beginPath();
    c.arc(ex, ey, r, 0, Math.PI * 2);
    c.fillStyle = white;
    c.fill();
    c.lineWidth = width * 0.03;
    c.strokeStyle = "rgb(27 58 87 / .22)";
    c.stroke();
    c.clip();
    c.fillStyle = "#14283c";
    c.beginPath();
    c.arc(ex + look[0] * r * 0.42, ey + look[1] * r * 0.42, r * 0.54, 0, Math.PI * 2);
    c.fill();
    c.fillStyle = white;
    c.beginPath();
    c.arc(ex + look[0] * r * 0.42 + r * 0.17, ey + look[1] * r * 0.42 - r * 0.2, r * 0.16, 0, Math.PI * 2);
    c.fill();
    if (lid > 0) {
      c.fillStyle = paint;
      c.fillRect(ex - r * 1.1, ey - r * 1.1, r * 2.2, r * 2.2 * lid);
    }
    c.restore();
  }
};

// MARK: - Words

const wrapPop = (text, x, y, size, b, from, { paint = ink, align = "left", until = Infinity, gap = 0.12, tilt = 0 } = {}) => {
  if (b < from || b > until + 0.3) return;
  c.save();
  c.font = `400 ${size}px "Tilt Warp"`;
  c.letterSpacing = `${-size * 0.012}px`;
  c.textBaseline = "alphabetic";
  c.fillStyle = paint;
  const leaving = span(b, until, 0.3);
  c.globalAlpha = 1 - leaving;
  const parts = text.split(" ");
  const space = c.measureText(" ").width;
  const widths = parts.map((part) => c.measureText(part).width);
  const total = widths.reduce((sum, w) => sum + w, 0) + space * (parts.length - 1);
  let at = align === "center" ? x - total / 2 : x;
  parts.forEach((part, i) => {
    const p = from < 0 ? 1 : back(span(b, from + i * gap, 0.5), 1.1);
    if (p > 0) {
      c.save();
      c.translate(at + widths[i] / 2, y - size * 0.34 - leaving * 30);
      c.rotate((1 - p) * -0.12 + tilt);
      c.scale(p, p);
      c.textAlign = "center";
      c.fillText(part, 0, size * 0.34);
      c.restore();
    }
    at += widths[i] + space;
  });
  c.restore();
};

const figtree = (text, x, y, size, { weight = 600, paint = ink, align = "left", alpha = 1 } = {}) => {
  c.save();
  c.globalAlpha *= alpha;
  c.font = `${weight} ${size}px Figtree`;
  c.textAlign = align;
  c.textBaseline = "alphabetic";
  c.fillStyle = paint;
  c.fillText(text, x, y);
  c.restore();
};

const round = (x, y, w, h, r) => { c.beginPath(); c.roundRect(x, y, w, h, r); };

const bubble = (text, x, y, size, b, from, until = Infinity, tilt = 0) => {
  const p = back(span(b, from, 0.5), 2.3) * (1 - inCubic(span(b, until, 0.25)));
  if (p <= 0) return;
  c.save();
  c.font = `700 ${size}px Figtree`;
  const w = c.measureText(text).width + size * 1.5, h = size * 2.02;
  c.translate(x, y);
  c.rotate(tilt + wobble(b, from, 0.05));
  c.scale(p, p);
  c.fillStyle = white;
  c.shadowColor = "rgb(27 58 87 / .2)";
  c.shadowBlur = 26;
  c.shadowOffsetY = 8;
  c.beginPath();
  c.moveTo(-size * 0.02, size * 0.42);
  c.lineTo(size * 0.86, -size * 0.34);
  c.lineTo(size * 1.0, size * 0.44);
  c.closePath();
  c.roundRect(size * 0.44, -h * 0.64, w, h, h * 0.42);
  c.fill();
  c.shadowColor = "transparent";
  c.fillStyle = ink;
  c.textBaseline = "alphabetic";
  c.fillText(text, size * 1.19, -h * 0.64 + h * 0.665);
  c.restore();
};

// MARK: - Backgrounds that burst out of a point

const bursts = [
  { at: -9, paint: cream },
  { at: quiet.from, paint: night, x: 0.5, y: 0.98 },
  { at: rise, paint: cream, x: 0.5, y: 1 },
  ...answers.map(({ thread, press }) => ({ at: press, paint: color[thread], isKey: true })),
  { at: together, paint: cream, x: 0.5, y: 0.6 },
];
const ground = (b) => {
  for (const burst of bursts) {
    if (b < burst.at) break;
    const p = outCubic(span(b, burst.at, 1.15));
    const [x, y] = burst.isKey ? keyPlace : [W * (burst.x ?? 0.5), H * (burst.y ?? 0.5)];
    c.fillStyle = burst.paint;
    if (p >= 1) { c.fillRect(0, 0, W, H); continue; }
    c.beginPath();
    c.arc(x, y, p * Math.hypot(W, H) * 1.02, 0, Math.PI * 2);
    c.fill();
  }
};

const clippings = (b, at, x, y, count, reach, paints, salt = 0) => {
  const p = (b - at) / 1.9;
  if (p <= 0 || p >= 1) return;
  for (let i = 0; i < count; i++) {
    const n = i + salt * 100;
    const angle = noise(n) * Math.PI * 2, far = reach * (0.45 + 0.75 * noise(n + 0.5));
    const px = x + Math.cos(angle) * far * outCubic(p), py = y + Math.sin(angle) * far * outCubic(p) + 520 * p * p;
    const turn = noise(n + 0.2) * 6 + p * (noise(n + 0.7) - 0.5) * 16, long = 16 + 22 * noise(n + 0.9);
    c.save();
    c.translate(px, py);
    c.rotate(turn);
    c.globalAlpha = 1 - inCubic(p);
    c.strokeStyle = paints[i % paints.length];
    c.lineWidth = 11;
    c.lineCap = "round";
    c.beginPath();
    c.moveTo(-long, 0);
    c.quadraticCurveTo(0, 14 * (noise(n + 0.3) - 0.5) * 3, long, 0);
    c.stroke();
    c.restore();
  }
};

// MARK: - The race, the stops and the quiet hour

const lanes = isWide ? { top: 408, gap: 142, width: 94, stopX: [0.29, 0.33, 0.27, 0.31], runX: [0.66, 0.78, 0.71, 0.84, 0.6], bubble: 46 }
  : { top: 505, gap: 170, width: 110, stopX: [0.235, 0.28, 0.21, 0.255], runX: [0.72, 0.84, 0.77, 0.88, 0.66], bubble: 47 };
const titles = isWide ? { x: 110, y: 170, size: 132, line: 134 } : { x: 70, y: 190, size: 138, line: 146 };

const runner = (thread, b) => {
  const stop = stops.find((s) => s.thread === thread);
  const start = lanes.runX[thread] - 0.34 + thread * 0.02;
  let x = W * mix(start, lanes.runX[thread], outCubic(clamp((b + 0.35) / 2.6))) + 26 * Math.sin(b * 1.7 + thread * 2);
  let swim = 1, stopped = 0;
  if (stop && b > stop.at) {
    stopped = span(b, stop.at, 0.9);
    x = mix(x, W * lanes.stopX[thread], inOut(stopped)) + wobble(b, stop.at + 0.75, 34, 1.3);
    swim = 1 - outCubic(span(b, stop.at, 0.85));
  }
  const gone = inCubic(span(b, rise - 0.1, 0.9));
  x -= gone * W * 1.4;
  return { x, swim, stopped, stop };
};

const race = (b) => {
  const isNight = b >= quiet.from;
  const paints = isNight ? onNight : color;
  const speed = 1 - 0.8 * span(b, 8, 9);
  const heads = [];
  for (let thread = 0; thread < 5; thread++) {
    const { x, swim, stopped, stop } = runner(thread, b);
    const isAwake = thread === 4;
    const depth = (isAwake && b > 14 ? mix(0.56, 0.32, span(b, 14, 4)) : 0.62) * lanes.gap * swim;
    const lane = lanes.top + thread * lanes.gap;
    const pace = isNight ? 0.42 : 0.72;
    const travelled = b < quiet.from ? b * 0.72 : quiet.from * 0.72 + (b - quiet.from) * pace;
    const flow = (px) => lane + depth * Math.sin(((px - x) / (W * (isWide ? 0.33 : 0.52))) * Math.PI * 2 + travelled * Math.PI * 2 + thread * 1.3)
      + (stop ? wobble(b, stop.at + 0.45 + (x - px) / 2600, 15, 1.7) : 0);
    const points = [];
    for (let px = -140; px < x; px += 22) points.push([px, flow(px)]);
    points.push([x, flow(x)]);
    smooth(points, lanes.width, paints[thread]);
    heads.push({ thread, x, y: flow(x), swim, stopped, stop });
  }
  for (const { thread, x, y, stopped, stop } of heads) {
    if (!stop) {
      eyes(x, y, lanes.width, { look: [0.8, 0.1], lid: blinks(b, 4), paint: paints[4], mood: b > 21 && Math.floor((b - 21) / 2) % 2 === 0 ? "happy" : "open" });
      if (b > 20.5 && b < rise) for (const k of [0, 1]) {
        const p = ((b - 20.5) / 2.4 + k * 0.5) % 1;
        c.save();
        c.translate(x + 60 + p * 90, y - 60 - p * 100 + 12 * Math.sin(p * 12));
        c.rotate(0.2 * Math.sin(p * 9));
        c.globalAlpha = Math.sin(Math.PI * p) * span(b, 20.5, 0.6);
        note(lanes.width * 0.42, paints[4]);
        c.restore();
      }
      continue;
    }
    const since = b - stop.at;
    const isAsleep = thread === 3 && b > 21.2 && b < rise;
    const nod = thread === 3 && b > 20.2 ? span(b, 20.2, 1) : 0;
    let look = [0.9, 0];
    if (stopped > 0.3) look = [0, 0.05];
    if (since > 1.8 && b < quiet.from) look = [0.75 * Math.sin(since * 1.4), 0.1];
    if (b >= quiet.from) {
      const glance = Math.floor(b * 0.9 + thread * 0.37) % 3;
      look = [[0, 0.1], [0.8, -0.35], [-0.7, 0.1]][glance];
      if (thread === 0 && b > 23.3 || thread === 1 && b > 24.8 || thread === 2 && b > 21.3 && b < 23) look = [0, 0.05];
    }
    const lid = Math.max(blinks(b, thread), nod * 0.75, thread === 1 && b > 24.6 ? 0.36 : 0);
    const wide = 1 + 0.16 * Math.exp(-Math.max(0, since - 0.4) * 1.6) * (since > 0.4 ? 1 : 0);
    const dip = isAsleep ? 5 * Math.sin((b - 21) * 1.5) : 0;
    eyes(x, y + dip, lanes.width, { look, lid, wide, paint: paints[thread], mood: isAsleep ? "asleep" : "open" });
    if (isAsleep) for (const k of [0, 1, 2]) {
      const p = ((b - 21.2) / 3.4 + k / 3) % 1;
      if (b - 21.2 < k * 1.1) continue;
      c.save();
      c.globalAlpha = Math.sin(Math.PI * p) * (1 - span(b, rise - 0.4, 0.3));
      c.translate(x + 62 + p * 110 + 10 * Math.sin(p * 9), y - 40 - p * 92);
      c.rotate(0.24 * Math.sin(p * 7));
      c.font = `400 ${34 + 40 * p}px "Tilt Warp"`;
      c.fillStyle = cream;
      c.fillText("z", 0, 0);
      c.restore();
    }
    const spot = [x + lanes.width * 0.52, y - lanes.width * 0.1];
    bubble(stop.asks, ...spot, lanes.bubble, b, stop.at + 0.55, quiet.from - 0.1);
    const when = { 2: quiet.later[0], 0: quiet.later[1], 1: quiet.later[2] }[thread];
    if (stop.later) bubble(stop.later, ...spot, lanes.bubble, b, when, rise - 0.3);
  }
};

const note = (size, paint) => {
  c.fillStyle = paint;
  c.strokeStyle = paint;
  c.lineWidth = size * 0.13;
  c.lineCap = "round";
  c.beginPath();
  c.ellipse(0, 0, size * 0.27, size * 0.2, -0.35, 0, Math.PI * 2);
  c.fill();
  c.beginPath();
  c.moveTo(size * 0.23, -size * 0.05);
  c.lineTo(size * 0.23, -size * 0.92);
  c.quadraticCurveTo(size * 0.36, -size * 0.62, size * 0.62, -size * 0.56);
  c.stroke();
};

const raceTitles = (b) => {
  const { x, y, size, line } = titles;
  const second = isWide ? [x + 1060, y] : [x, y + 108];
  const first = isWide ? size : 110;
  wrapPop("Five coding agents.", x, isWide ? y : y - 10, isWide ? 116 : first, b, -1, { until: 7.7 });
  wrapPop("All working.", ...second, isWide ? 116 : first, b, 3.9, { until: 7.7 });
  const count = ["One needs you.", "Two need you.", "Three need you.", "Four need you."];
  stops.forEach(({ at }, i) => wrapPop(count[i], x, y + (isWide ? 0 : line * 0.5), isWide ? size : 126, b, at + (i ? 0.3 : 0.1), { until: (stops[i + 1]?.at ?? quiet.from) - 0.05, gap: 0.05 }));
  if (b >= quiet.from && b < rise + 0.2) {
    const minutes = Math.round(mix(2 * 60 + 40, 3 * 60 + 52, inOut(span(b, 21, 5.8))));
    const text = `${Math.floor(minutes / 60)}:${String(minutes % 60).padStart(2, "0")} PM`;
    const alpha = span(b, quiet.from + 0.4, 0.4) * (1 - span(b, rise - 0.3, 0.3));
    const cx = isWide ? 1450 : 150, cy = isWide ? 126 : 118, r = isWide ? 54 : 52;
    c.save();
    c.globalAlpha = alpha;
    c.strokeStyle = color[2];
    c.lineWidth = 11;
    c.beginPath();
    c.arc(cx, cy, r, 0, Math.PI * 2);
    c.stroke();
    c.lineCap = "round";
    for (const [turn, long] of [[minutes / 60, 0.62], [minutes / 720, 0.4]]) {
      c.beginPath();
      c.moveTo(cx, cy);
      c.lineTo(cx + Math.sin(turn * Math.PI * 2) * r * long, cy - Math.cos(turn * Math.PI * 2) * r * long);
      c.stroke();
    }
    c.restore();
    c.save();
    c.globalAlpha = alpha;
    c.font = `400 ${isWide ? 74 : 78}px "Tilt Warp"`;
    c.fillStyle = color[2];
    c.fillText(text, cx + r + 28, cy + 27);
    c.restore();
    const top = isWide ? 170 : 300;
    if (isWide) wrapPop("You were in another tab.", x, top, 112, b, 20.8, { paint: cream, until: rise - 0.3 });
    else {
      wrapPop("You were in", x, top - 20, 118, b, 20.8, { paint: cream, until: rise - 0.3 });
      wrapPop("another tab.", x, top + 102, 118, b, 21.2, { paint: cream, until: rise - 0.3 });
    }
  }
};

// MARK: - The app

const marks = {};
const shots = new Map();
const picture = async (seconds) => {
  const frame = clamp(Math.round(seconds * 60) + 1, 1, marks.frames);
  if (!shots.has(frame)) {
    if (shots.size > 6) shots.clear();
    const reply = await fetch(`/build/promo/app/${String(frame).padStart(5, "0")}.jpg`);
    shots.set(frame, await createImageBitmap(await reply.blob()));
  }
  return shots.get(frame);
};
const pane = isWide ? { x: 800, y: 232, w: 1040, h: 769.6 } : { x: 40, y: 394, w: 1000, h: 740 };
const keyPlace = isWide ? [300, 800] : [W / 2, 1212];
const full = [0, 0, 1000];
const views = {
  list: [0, 128, 380],
  both: [0, 130, 672],
  cards: { storefront: [280, 302, 470], "web-app": [281, 407, 318] },
};
const between = (a, b, x) => a.map((value, i) => mix(value, b[i], x));

// Where the row to click stands in the window, in the order the sessions are answered.
const rows = { storefront: [104, 269], api: [104, 269], "web-app": [104, 184], ingest: [104, 184] };

const moves = [
  { at: 29.9, beats: 1.3, view: views.list },
  ...answers.flatMap(({ session, click, press, closeUntil }) => [
    { at: click + 0.35, beats: 1, view: views.cards[session] ?? views.both },
    ...(closeUntil ? [{ at: closeUntil, beats: 1, view: views.both }] : []),
    { at: press + 0.7, beats: 1.1, view: views.list },
  ]),
  { at: together, beats: 1.1, view: full },
];
const camera = (b) => moves.reduce((view, move) => between(view, move.view, inOut(span(b, move.at, move.beats))), full);

const LAG = 0.11;
let knots;
const prepare = () => {
  knots = [[rise, marks.wide], ...answers.flatMap(({ session, click, press, tab, types }) => {
    const mark = marks[session], chosen = mark.at + LAG;
    return [
      [click, chosen], [click + 1, chosen + BEAT],
      ...(tab ? [[tab, mark.tab], [types - 0.1, mark.types[0] - 0.05], ...mark.types.map((time, i) => [types + i * denial.step, time])] : []),
      [press, mark.press], [press + 1, mark.press + BEAT],
    ];
  }), [together, marks.working - 0.1]];
};
const footage = (b) => {
  if (b >= together) return marks.working + 1 + (b - together) * BEAT;
  const next = Math.max(1, knots.findIndex(([beat]) => beat > b));
  const [from, to] = [knots[next - 1], knots[next]];
  return mix(from[1], to[1], (b - from[0]) / (to[0] - from[0]));
};

const app = async (b) => {
  const view = camera(b);
  const shot = await picture(footage(b));
  const up = back(span(b, rise + 0.05, 1.2), 1.2);
  const down = inCubic(span(b, drawS - 0.1, 0.8));
  const hit = answers.reduce((sum, { press }) => sum + wobble(b, press, 0.022, 2.2), 0);
  const small = isWide ? 0.8 : 0.82;
  const size = (1 + hit) * mix(1, small, inOut(span(b, together + 0.1, 1.2)));
  const y = mix(H + 60 - pane.y, 0, up) + down * H;
  c.save();
  c.translate(pane.x + pane.w / 2, pane.y + pane.h / 2 + y + (isWide ? -10 : 20) * span(b, together, 1));
  c.rotate((1 - up) * 0.07 + down * -0.12 + wobble(b, rise + 0.9, 0.006));
  c.scale(size, size);
  c.translate(-pane.w / 2, -pane.h / 2);
  c.shadowColor = "rgb(20 30 45 / .38)";
  c.shadowBlur = 70;
  c.shadowOffsetY = 26;
  c.fillStyle = "#fffefa";
  round(0, 0, pane.w, pane.h, 26);
  c.fill();
  c.shadowColor = "transparent";
  c.save();
  c.clip();
  const [vx, vy, vw] = view, scale = pane.w / vw;
  c.imageSmoothingQuality = "high";
  c.drawImage(shot, vx * 2, vy * 2, vw * 2, vw * 2 * (pane.h / pane.w), 0, 0, pane.w, pane.h);
  if (vy < 40 && vx < 90) {
    c.save();
    c.scale(scale, scale);
    c.translate(-vx, -vy);
    c.fillStyle = "#fbf4e6";
    c.fillRect(8, 8, 90, 30);
    ["#ff5f57", "#febc2e", "#28c840"].forEach((paint, i) => { c.fillStyle = paint; c.beginPath(); c.arc(25 + i * 20, 24, 6.4, 0, Math.PI * 2); c.fill(); });
    c.restore();
  }
  pointer(b, view, scale);
  c.restore();
  c.lineWidth = 2;
  c.strokeStyle = "rgb(38 35 29 / .16)";
  round(0, 0, pane.w, pane.h, 26);
  c.stroke();
  c.restore();
};

const pointer = (b, [vx, vy], scale) => {
  const answer = answers.findLast((a) => b >= a.from);
  if (!answer || b > answer.click + 1.5) return;
  const { session, from, click, thread } = answer;
  const [rx, ry] = rows[session];
  const p = inOut(span(b, from + 0.2, click - from - 0.55));
  const x = (mix(330, rx, p) - vx) * scale, y = (mix(ry + 190, ry, p) - 34 * Math.sin(Math.PI * p) - vy) * scale;
  const down = b < click ? inCubic(span(b, click - 0.12, 0.12)) : 1 - outCubic(span(b, click + 0.08, 0.35));
  const ring = span(b, click, 0.8);
  c.save();
  c.globalAlpha = span(b, from + 0.1, 0.25) * (1 - span(b, click + 0.9, 0.4));
  if (ring > 0 && ring < 1) {
    c.save();
    c.globalAlpha *= 1 - ring;
    c.strokeStyle = color[thread];
    c.lineWidth = 12 * (1 - ring) + 2;
    c.beginPath();
    c.arc(x, y, 16 + 84 * outCubic(ring), 0, Math.PI * 2);
    c.stroke();
    c.restore();
  }
  const size = (isWide ? 3.1 : 3.4) * (1 - 0.16 * down);
  c.translate(x, y);
  c.scale(size, size);
  c.beginPath();
  c.moveTo(0, 0);
  for (const point of [[0, 17], [4, 13.2], [6.7, 19.4], [9.5, 18.2], [6.8, 12.1], [12.2, 12.1]]) c.lineTo(...point);
  c.closePath();
  c.lineJoin = "round";
  c.shadowColor = "rgb(20 30 45 / .35)";
  c.shadowBlur = 14;
  c.shadowOffsetY = 5;
  c.lineWidth = 2.6;
  c.strokeStyle = white;
  c.stroke();
  c.shadowColor = "transparent";
  c.fillStyle = "#14283c";
  c.fill();
  c.restore();
};

// Those still waiting look over the window's edge.
const lookers = (b) => {
  const width = isWide ? 92 : 96;
  stops.forEach(({ thread }, i) => {
    const answer = answers.find((a) => a.thread === thread);
    const from = peeks[i];
    if (b < from || b > answer.press + 0.75) return;
    const x = pane.x + pane.w * (0.17 + i * 0.22);
    const up = back(span(b, from, 0.6), 2.4);
    const isTurn = b >= answer.from && b < answer.press;
    const hop = isTurn ? 16 * Math.abs(Math.sin((b - answer.from) * Math.PI)) : 0;
    const leave = span(b, answer.press, 0.7);
    const top = pane.y - (isWide ? 74 : 62) * up - hop - 46 * Math.sin(Math.PI * clamp(leave * 1.7)) + inCubic(clamp(leave * 1.25 - 0.25)) * 210 + (1 - up) * 90;
    const sway = 7 * Math.sin(b * 1.4 + i * 1.9);
    const points = [];
    for (let k = 0; k <= 14; k++) {
      const y = mix(Math.max(pane.y + 90, top + 20), top, k / 14);
      points.push([x + sway * (k / 14), y]);
    }
    smooth(points, width, color[thread]);
    const [hx, hy] = points.at(-1);
    const middle = pane.x + pane.w / 2;
    const others = Math.sin(b * 0.8 + i * 1.7) > 0.72;
    const look = others ? [i < 2 ? 0.8 : -0.8, 0] : [clamp((middle - x) / 420, -0.7, 0.7), 0.85];
    const isAsleep = thread === 3 && b < 34;
    eyes(hx, hy + 6, width, { look, lid: blinks(b, i), paint: color[thread], mood: leave > 0 ? "happy" : isAsleep ? "asleep" : "open", wide: isTurn ? 1.1 : 1 });
  });
};

const keycap = (b) => {
  const answer = answers.findLast((a) => b >= a.click + 0.5);
  if (!answer || b > answer.press + 1.4) return;
  const { click, press, tab, types, key } = answer;
  const letter = types ? Math.floor((b - types + 0.06) / denial.step) : -1;
  const isTab = tab && b < tab + 0.45;
  const isTyping = types && !isTab && letter < denial.text.length;
  const typed = denial.text[Math.max(0, letter)];
  const label = isTab ? "tab" : isTyping ? (typed === " " ? "space" : typed.toUpperCase()) : key;
  const enter = back(span(b, click + 0.5, 0.6)) * (1 - inCubic(span(b, press + 1, 0.4)));
  const hit = (at) => (b < at ? inCubic(span(b, at - 0.12, 0.12)) : 1 - outCubic(span(b, at + 0.1, 0.35)));
  let down = Math.max(hit(press), tab ? hit(tab) : 0);
  if (isTyping && letter >= 0) down = Math.max(down, 0.7 * (1 - clamp((b - types - letter * denial.step) / denial.step)));
  const [x, y] = keyPlace;
  const h = isWide ? 190 : 116, w = label.length > 1 ? h * (label.length > 3 ? 2.35 : 1.6) : h * 1.06;
  const lift = (isWide ? 26 : 19) * (1 - down);
  c.save();
  c.translate(x, y);
  c.scale(enter, enter);
  c.fillStyle = "rgb(20 30 45 / .25)";
  round(-w / 2 - 4, -h / 2 + 12, w + 8, h + 12, h * 0.24);
  c.fill();
  c.fillStyle = "#0f2437";
  round(-w / 2, -h / 2, w, h + 8, h * 0.23);
  c.fill();
  c.translate(0, -lift);
  c.fillStyle = night;
  round(-w / 2, -h / 2, w, h, h * 0.23);
  c.fill();
  c.fillStyle = "#2b5174";
  round(-w / 2 + h * 0.07, -h / 2 + h * 0.055, w - h * 0.14, h * 0.8, h * 0.18);
  c.fill();
  c.fillStyle = cream;
  c.textAlign = "center";
  c.font = `400 ${label.length > 1 ? h * 0.4 : h * 0.62}px "Tilt Warp"`;
  c.fillText(label, 0, label.length > 1 ? h * 0.08 : h * 0.16);
  c.restore();
};

const appTitles = (b) => {
  const place = isWide ? { x: 100, y: 400, size: 122, line: 128, align: "left" } : { x: W / 2, y: 172, size: 124, line: 126, align: "center" };
  const { x, y, size, line, align } = place;
  const split = (text, from, until, paint, gap = 0.1, wideSize = size) => {
    const lines = isWide ? text.split("|") : [text.replaceAll("|", " ")];
    lines.forEach((part, i) => wrapPop(part, x, y + i * line, isWide ? wideSize : Math.min(size, 1900 / part.length), b, from + i * 0.18, { until, paint, align, gap }));
  };
  const lit = answers.findLast(({ press }) => b >= press + 0.3)?.thread;
  const paint = b < together && (lit === 0 || lit === 3) ? cream : ink;
  says.forEach(({ text, from, until }) => split(text, from, until, paint));
  split("Claude Code|and Codex.", together + 0.1, windowLine - 0.2, ink, 0.1, 100);
  split("One|window.", windowLine, drawS - 0.2, ink);
};

// MARK: - Round the window

const orbit = (b) => {
  if (b < together || b > drawS + 1.2) return;
  const lane = isWide ? 22 : 20;
  const small = isWide ? 0.8 : 0.82;
  const cx = pane.x + pane.w / 2, cy = pane.y + pane.h / 2 + (isWide ? -10 : 20);
  const hw = (pane.w * small) / 2, hh = (pane.h * small) / 2;
  const speedUp = inCubic(span(b, drawS - 0.3, 1.2));
  for (let thread = 0; thread < 5; thread++) {
    const off = (isWide ? 24 : 18) + (4 - thread + 0.5) * lane;
    const w = hw + off, h = hh + off, r = 34 + off;
    const lines = [2 * (w - r), (Math.PI / 2) * r, 2 * (h - r), (Math.PI / 2) * r];
    const around = 2 * lines.reduce((sum, x) => sum + x, 0);
    const where = (s) => {
      let d = ((s % around) + around) % around;
      const sides = [[-w + r, -h, 1, 0, w - r, -h + r, -Math.PI / 2], [w, -h + r, 0, 1, w - r, h - r, 0], [w - r, h, -1, 0, -w + r, h - r, Math.PI / 2], [-w, h - r, 0, -1, -w + r, -h + r, Math.PI]];
      for (let i = 0; i < 4; i++) {
        const straight = i % 2 ? lines[2] : lines[0], [x, y, dx, dy, ax, ay, angle] = sides[i];
        if (d < straight) return [cx + x + dx * d, cy + y + dy * d];
        d -= straight;
        if (d < lines[1]) return [cx + ax + r * Math.cos(angle + d / r), cy + ay + r * Math.sin(angle + d / r)];
        d -= lines[1];
      }
      return [cx, cy];
    };
    const grow = outCubic(span(b, together + 0.1 + thread * 0.08, 2.2));
    const head = around * (0.04 + thread * 0.035 + (b - together) * 0.105 + 0.02 * Math.sin(b * 1.2 + thread) + speedUp * 0.8);
    const long = around * 0.72 * grow * (1 - inCubic(span(b, drawS - 0.1, 1.1)));
    if (long < 4) continue;
    const points = [];
    for (let d = long; d >= 0; d -= 16) points.push(where(head - d));
    points.push(where(head));
    smooth(points, lane + 0.8, color[thread]);
    const [x, y] = points.at(-1);
    if (long > 60) eyes(x, y, lane * 2, { look: [0, 0.5], lid: blinks(b, thread), paint: color[thread], mood: Math.floor(b + thread * 0.6) % 4 === 0 ? "happy" : "open" });
  }
};

// MARK: - The S

const mark = isWide ? { x: 1370, y: 452, radius: 146, turn: 104, band: 200 } : { x: 560, y: 418, radius: 126, turn: 92, band: 170 };
const sPath = (offset) => {
  const { x, y, radius: r, turn } = mark;
  const points = [];
  const line = (x0, y0, x1, y1) => { const n = Math.ceil(Math.hypot(x1 - x0, y1 - y0) / 8); for (let i = 0; i < n; i++) points.push([mix(x0, x1, i / n), mix(y0, y1, i / n)]); };
  const arc = (ax, ay, radius, from, to) => { const n = Math.ceil((Math.abs(to - from) * radius) / 8); for (let i = 0; i < n; i++) { const a = mix(from, to, i / n); points.push([ax + radius * Math.cos(a), ay + radius * Math.sin(a)]); } };
  line(W + 160, y - 2 * r + offset, x - turn, y - 2 * r + offset);
  arc(x - turn, y - r, r - offset, -Math.PI / 2, -Math.PI * 1.5);
  line(x - turn, y - offset, x + turn, y - offset);
  arc(x + turn, y + r, r + offset, -Math.PI / 2, Math.PI / 2);
  line(x + turn, y + 2 * r + offset, -200, y + 2 * r + offset);
  return points;
};

const finale = (b) => {
  if (b < drawS + 0.4) return;
  const step = mark.band / 5;
  const pulse = 1 + wobble(b, land, 0.045, 1.6);
  c.save();
  c.translate(mark.x, mark.y);
  c.scale(pulse, pulse);
  c.translate(-mark.x, -mark.y);
  const tips = [];
  for (let thread = 0; thread < 5; thread++) {
    const path = sPath((thread - 2) * step);
    const p = span(b, drawS + 0.45 + thread * 0.1, 3.05);
    const upTo = Math.round(inOut(p) * 0.35 * path.length + p * 0.65 * path.length);
    if (upTo < 2) continue;
    c.save();
    const points = path.slice(0, upTo);
    smooth(points, step + 1.2, color[thread]);
    c.restore();
    if (p < 1) tips.push({ thread, at: points.at(-1) });
  }
  for (const { thread, at: [x, y] } of tips) eyes(x, y, step * 1.35, { look: [Math.sin(b * 3 + thread) * 0.4, 0.4], paint: color[thread], mood: "happy" });

  if (b > wink - 1.3) {
    const x = mark.x, y = mark.y;
    const open = back(span(b, wink - 1.3, 0.45), 2.2);
    const shut = Math.sin(Math.PI * span(b, wink, 0.6));
    for (const side of [-1, 1]) {
      const r = step * 0.74, ex = x + side * r * 1.08;
      if (side === 1 && shut > 0.15) {
        c.strokeStyle = ink;
        c.lineWidth = step * 0.2;
        c.lineCap = "round";
        c.beginPath();
        c.arc(ex, y + r * 0.42, r * 0.7, Math.PI * 1.12, Math.PI * 1.88);
        c.stroke();
        continue;
      }
      c.save();
      c.translate(ex, y);
      c.scale(open, open);
      c.fillStyle = white;
      c.beginPath();
      c.arc(0, 0, r, 0, Math.PI * 2);
      c.fill();
      c.fillStyle = "#14283c";
      c.beginPath();
      c.arc(0, r * 0.08, r * 0.55, 0, Math.PI * 2);
      c.fill();
      c.fillStyle = white;
      c.beginPath();
      c.arc(r * 0.18, -r * 0.14, r * 0.17, 0, Math.PI * 2);
      c.fill();
      c.restore();
    }
  }
  c.restore();
  if (isWide) {
    wrapPop("Shuttle", 108, 398, 204, b, land);
    wrapPop("Don’t lose the thread.", 112, 512, 76, b, tagline, { gap: 0.13 });
    endCall(b, 112, 922, "left");
  } else {
    wrapPop("Shuttle", W / 2, 960, 214, b, land, { align: "center" });
    wrapPop("Don’t lose the thread.", W / 2, 1054, 84, b, tagline, { align: "center", gap: 0.13 });
    endCall(b, W / 2, 1172, "center");
  }
};

const endCall = (b, x, y, align) => {
  const p = back(span(b, call, 0.55));
  if (p <= 0) return;
  c.save();
  c.font = "700 42px Figtree";
  const w = c.measureText(words.call).width + 76, h = 88;
  const ask = 42;
  c.font = `600 ${ask}px Figtree`;
  const total = w + 30 + c.measureText(words.ask).width;
  const left = align === "center" ? x - total / 2 : x;
  c.save();
  c.translate(left + w / 2, y);
  c.scale(p, p);
  c.fillStyle = ink;
  round(-w / 2, -h / 2, w, h, h / 2);
  c.fill();
  figtree(words.call, 0, 14, 42, { weight: 700, paint: cream, align: "center" });
  c.restore();
  figtree(words.ask, left + w + 30, y + 14, ask, { alpha: span(b, call + 0.6, 0.4) });
  c.restore();
};

// MARK: - One moment of the film

const shake = (b) => [...answers.map((a) => a.press), land].reduce(([x, y], at) => [x + wobble(b, at, 5, 3.1), y + wobble(b, at, 9, 2.6)], [0, 0]);

const draw = async (seconds) => {
  const b = seconds / BEAT;
  c.setTransform(1, 0, 0, 1, 0, 0);
  c.globalAlpha = 1;
  ground(b);
  c.translate(...shake(b));
  if (b < rise + 1) {
    race(b);
    raceTitles(b);
  }
  if (b >= rise) {
    orbit(b);
    lookers(b);
    if (b < drawS + 0.8) await app(b);
    keycap(b);
    answers.forEach(({ press, thread }, i) => clippings(b, press, ...keyPlace, 22, isWide ? 520 : 480, [cream, ...color.filter((_, k) => k !== thread)], i));
    appTitles(b);
    finale(b);
    clippings(b, land, mark.x, mark.y, 46, isWide ? 760 : 700, color, 9);
  }
};

const text = await (await fetch("/build/promo/app-marks.txt")).text();
let current = null;
for (const line of text.trim().split("\n")) {
  const [name, value] = line.split(" ");
  const time = Number(value);
  if (name === "wide" || name === "working") marks[name] = time;
  else if (name === "press") { if (current.press) current.tab = current.press; current.press = time; }
  else if (name === "type") (current.types ??= []).push(time);
  else if (name !== "frames" && !line.includes("pictures")) marks[name] = current = { at: time };
}
marks.frames = Number(query.get("frames") ?? 2000);
prepare();
await Promise.all([document.fonts.load('400 40px "Tilt Warp"'), document.fonts.load("600 40px Figtree"), document.fonts.load("700 40px Figtree")]);

window.frame = async (seconds) => { await draw(seconds); return canvas.toDataURL("image/jpeg", 0.97); };
window.ready = true;

if (query.has("play")) {
  const sound = new Audio("/build/promo/audio/final.wav");
  const run = async () => { await draw(sound.currentTime); requestAnimationFrame(run); };
  addEventListener("click", () => { sound.currentTime = 0; sound.play(); run(); }, { once: true });
  await draw(0);
}
