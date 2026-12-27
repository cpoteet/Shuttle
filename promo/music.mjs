// The promo's soundtrack, synthesized. Each thread is an instrument: it stops and returns with its thread.
import { mkdirSync, writeFileSync } from "node:fs";
import { BEAT, END, answers, call, denial, drawS, land, peeks, quiet, rise, stops, tagline, together, windowLine, wink } from "./timeline.mjs";

const RATE = 48000;
const LENGTH = Math.ceil(END * BEAT * RATE);
const out = process.argv[2] ?? "build/promo/audio";
mkdirSync(out, { recursive: true });

let seed = 7;
const random = () => ((seed = (seed * 16807) % 2147483647) / 2147483647) * 2 - 1;
const hz = (note) => 440 * 2 ** ((note - 69) / 12);
const at = (beat) => Math.round(beat * BEAT * RATE);
const clamp = (x, low, high) => Math.min(high, Math.max(low, x));

// MARK: - Buses

const buses = {};
const bus = (name) => (buses[name] ??= { left: new Float32Array(LENGTH), right: new Float32Array(LENGTH) });
const add = (name, beat, sound, gain = 1, pan = 0) => {
  const { left, right } = bus(name);
  const start = at(beat);
  const l = gain * Math.cos(((pan + 1) * Math.PI) / 4) * Math.SQRT2;
  const r = gain * Math.sin(((pan + 1) * Math.PI) / 4) * Math.SQRT2;
  for (let i = 0; i < sound.length && start + i < LENGTH; i++) {
    if (start + i < 0) continue;
    left[start + i] += sound[i] * l;
    right[start + i] += sound[i] * r;
  }
};
const make = (seconds, fn) => {
  const sound = new Float32Array(Math.round(seconds * RATE));
  for (let i = 0; i < sound.length; i++) sound[i] = fn(i / RATE, i);
  const fade = Math.min(sound.length, Math.round(0.004 * RATE));
  for (let i = 0; i < fade; i++) sound[sound.length - 1 - i] *= i / fade;
  return sound;
};

// Two-pole state variable filter, its cutoff free to move every sample.
const filter = () => {
  let low = 0, band = 0;
  return (x, cutoff, q = 0.7) => {
    const g = Math.tan((Math.PI * clamp(cutoff, 20, RATE * 0.45)) / RATE);
    const k = 1 / q;
    const a = 1 / (1 + g * (g + k));
    const high = (x - low - (g + k) * band) * a;
    const b = g * high + band;
    const l = g * b + low;
    band = g * high + b;
    low = g * b + l;
    return { low: l, band: b, high };
  };
};
const saw = (phase) => 2 * (phase - Math.floor(phase + 0.5));

// MARK: - Red: drums

const kick = (() => {
  const beater = filter();
  let phase = 0;
  return make(0.34, (t) => {
    phase += (46 + 120 * Math.exp(-t * 38) + 260 * Math.exp(-t * 260)) / RATE;
    return Math.tanh(1.9 * Math.sin(2 * Math.PI * phase) * Math.exp(-t * 9.5)) * 0.8 + 0.5 * beater(random(), 1900, 1.4).band * Math.exp(-t * 130) + 0.3 * Math.sin(2 * Math.PI * 410 * t) * Math.exp(-t * 60);
  });
})();
const snare = (() => {
  const body = filter(), top = filter();
  return make(0.26, (t) => {
    const noise = random();
    const rattle = body(noise, 2100, 0.8).band * Math.exp(-t * 19) + 0.5 * top(noise, 6500).high * Math.exp(-t * 26);
    return Math.tanh(1.5 * (0.75 * rattle + 0.55 * Math.sin(2 * Math.PI * (188 * t + 1.1 * (1 - Math.exp(-t * 60)))) * Math.exp(-t * 24)));
  });
})();
const clap = (() => {
  const f = filter();
  return make(0.3, (t) => {
    const hands = [0, 0.011, 0.023].reduce((sum, d) => sum + (t >= d ? Math.exp(-(t - d) * 190) : 0), 0) + (t > 0.03 ? 0.6 * Math.exp(-(t - 0.03) * 17) : 0);
    return 1.5 * f(random(), 1500, 1.6).band * hands;
  });
})();
const hat = (length) => {
  const f = filter();
  const partials = [2.13, 3.17, 4.16, 5.43, 6.79, 8.21];
  return make(length, (t) => {
    const metal = partials.reduce((sum, p) => sum + Math.sign(Math.sin(2 * Math.PI * 1310 * p * t)), 0) / 6;
    return f(0.6 * metal + 0.7 * random(), 7800, 0.9).high * Math.exp((-t * 5) / length);
  });
};
const closed = hat(0.05), open = hat(0.26);
const tom = (note) => {
  let phase = 0;
  return make(0.4, (t) => {
    phase += (hz(note) * (1 + 0.7 * Math.exp(-t * 28))) / RATE;
    return Math.tanh(1.4 * Math.sin(2 * Math.PI * phase) * Math.exp(-t * 9)) + 0.06 * random() * Math.exp(-t * 90);
  });
};
const crash = (() => {
  const f = filter();
  return make(2.2, (t) => f(random() + 0.4 * Math.sign(Math.sin(2 * Math.PI * 3170 * t)), 5200, 0.6).high * Math.exp(-t * 2.3));
})();
const cowbell = (() => { const f = filter(); return make(0.16, (t) => f(Math.sign(Math.sin(2 * Math.PI * 562 * t)) + Math.sign(Math.sin(2 * Math.PI * 845 * t)), 1500, 1.8).band * Math.exp(-t * 26)); })();
const swing = (step) => (step % 2 ? 0.055 : 0);

const drumBar = (from, [start, until], hasClap = true) => {
  const beat = (step) => from + step / 4 + swing(step) / 1;
  const hit = (step, sound, gain, pan) => { if (from + step / 4 > start - 0.01 && from + step / 4 < until - 0.01) add("red", beat(step), sound, gain, pan); };
  for (const [step, gain] of [[0, 1], [3, 0.55], [6, 0.85], [10, 0.9], [13, 0.4]]) hit(step, kick, gain * 0.95);
  for (const step of [4, 12]) { hit(step, snare, 1.05); if (hasClap) hit(step, clap, 0.95, 0.12); }
  for (const [step, gain] of [[7, 0.24], [9, 0.28], [15, 0.36]]) hit(step, snare, gain);
  for (let step = 0; step < 16; step++) {
    if (step === 14) hit(step, open, 0.5, -0.25);
    else hit(step, closed, step % 4 === 2 ? 0.62 : step % 2 ? 0.26 : 0.42, -0.25);
  }
};
const fill = (from) => [50, 50, 47, 47, 43, 43, 40, 40].forEach((note, i) => add("red", from + i / 4, tom(note), 0.4 + i * 0.03, 0.5 - i / 7));

// MARK: - Orange: bass

const bassNote = (note, beats, slide = 0, accent = 1) => {
  const f = filter(), g = filter(), growl = filter();
  let phase = 0, sub = 0;
  const length = beats * BEAT;
  return make(length + 0.03, (t) => {
    const pitch = hz(note + slide * Math.min(1, t / (length * 0.9)) ** 1.6);
    phase += pitch / RATE;
    sub += pitch / RATE;
    const gate = Math.min(1, t / 0.003) * (t > length ? Math.max(0, 1 - (t - length) / 0.03) : 1);
    const cutoff = 420 + 2600 * accent * Math.exp(-t * 13) + 260 * Math.exp(-t * 3);
    const raw = 0.62 * saw(phase) + 0.4 * Math.sign(Math.sin(2 * Math.PI * phase * 1.003)) * 0.6;
    return Math.tanh(1.7 * (g(f(raw, cutoff, 2.1).low, cutoff * 1.7, 0.7).low + 0.34 * Math.sin(2 * Math.PI * sub))) * gate * 0.52 + growl(Math.tanh(4 * raw), 700 + 1100 * accent * Math.exp(-t * 9), 1.3).band * gate * 1.25 * Math.exp(-t * 2.2);
  });
};
// Step, semitones above the root, length in steps, accent.
const riff = [[0, 0, 1.7, 1], [3, 12, 0.7, 0.8], [4, 0, 0.6, 0.4], [6, 10, 0.8, 0.9], [7, 12, 0.8, 0.7], [10, 0, 1.4, 1], [12, 5, 0.8, 0.7], [13, 7, 0.7, 0.8], [14, 10, 1.3, 1]];
const bassBar = (from, [start, until], root) => {
  for (const [step, up, length, accent] of riff) {
    if (from + step / 4 < start - 0.01 || from + step / 4 >= until - 0.01) continue;
    add("orange", from + step / 4 + swing(step), bassNote(root + up, length / 4, 0, accent), 0.5 + 0.12 * accent);
  }
};

// MARK: - Gold: clavinet

const clavNote = (note, beats, velocity = 1) => {
  const period = RATE / hz(note) - 0.38;
  const whole = Math.floor(period), part = period - whole;
  const line = new Float32Array(whole + 1);
  for (let i = 0; i < line.length; i++) line[i] = random() * 0.5 + (i < line.length / 7 ? 1 : -0.16);
  const wah = filter(), cut = filter();
  let index = 0, last = 0;
  const length = beats * BEAT;
  return make(length + 0.05, (t) => {
    const a = line[index % line.length], b = line[(index + 1) % line.length];
    const now = a * part + b * (1 - part);
    line[index % line.length] = (now * 0.62 + last * 0.38) * 0.9965;
    last = now;
    index++;
    const damp = t > length ? Math.max(0, 1 - (t - length) / 0.05) : 1;
    const sweep = 650 + 2300 * velocity * Math.exp(-t * 13);
    return Math.tanh(2.2 * (0.55 * cut(now, 300).high + 1.1 * wah(now, sweep, 3.2).band)) * damp;
  });
};
const chops = [[0, 1.1, 0.9], [2, 0.5, 0.5], [3, 1, 1], [5, 0.5, 0.6], [6, 0.9, 0.9], [9, 0.5, 0.7], [10, 0.9, 1], [11, 0.4, 0.5], [13, 0.9, 0.9], [15, 0.6, 0.7]];
const clavBar = (from, [start, until], notes) => {
  for (const [step, length, velocity] of chops) {
    if (from + step / 4 < start - 0.01 || from + step / 4 >= until - 0.01) continue;
    notes.forEach((note, i) => add("gold", from + step / 4 + swing(step) + i * 0.006, clavNote(note, length / 4, velocity), 0.15 * velocity, 0.42));
  }
};

// MARK: - Teal: electric piano

const pianoNote = (note, beats, velocity = 1) => {
  const f = hz(note), length = beats * BEAT;
  return make(length + 0.25, (t) => {
    const tine = Math.sin(2 * Math.PI * f * 14 * t) * 0.5 * velocity * Math.exp(-t * 28);
    const wood = Math.sin(2 * Math.PI * f * t) * (1.3 * velocity * Math.exp(-t * 3.2) + 0.25);
    const body = Math.sin(2 * Math.PI * f * t + wood) + 0.35 * Math.sin(2 * Math.PI * f * 1.002 * t + tine);
    const release = t > length ? Math.exp(-(t - length) * 26) : 1;
    return body * Math.exp(-t * 1.5) * release * Math.min(1, t / 0.002) * (1 - 0.22 * (0.5 + 0.5 * Math.sin(2 * Math.PI * 5.2 * t)));
  });
};
const pianoBar = (from, [start, until], notes) => {
  for (const [step, length, velocity] of [[0, 5, 0.9], [6, 1.6, 0.7], [10, 1, 0.8], [11, 4.4, 1]]) {
    if (from + step / 4 < start - 0.01 || from + step / 4 >= until - 0.01) continue;
    notes.forEach((note, i) => add("teal", from + step / 4 + swing(step) + i * 0.004, pianoNote(note, Math.min(length / 4, until - from - step / 4), velocity), 0.1 * velocity, -0.4 + i * 0.16));
  }
};

// MARK: - Navy: the loom, which never stops

const wood = (note, ring = 60) => make(0.09, (t) => (Math.sin(2 * Math.PI * hz(note) * t) + 0.5 * Math.sin(2 * Math.PI * hz(note) * 2.71 * t)) * Math.exp(-t * ring) + 0.35 * random() * Math.exp(-t * 700));
const clack = wood(84), clock = wood(79);
const shaker = (() => { const f = filter(); return make(0.07, (t) => f(random(), 6000, 1.1).band * Math.min(1, t / 0.014) * Math.exp(-t * 48)); })();

// MARK: - The whistler

const whistle = (line, from, gain = 0.2, slow = 1) => {
  const total = line.reduce((sum, [, beats]) => sum + beats * slow, 0);
  const breath = filter();
  let phase = 0, pitch = line.find(([note]) => note)[0] - 2, index = 0, ends = line[0][1] * slow * BEAT, begins = 0, level = 0;
  add("whistle", from, make(total * BEAT + 0.12, (t) => {
    while (t >= ends && index < line.length - 1) { begins = ends; index++; ends += line[index][1] * slow * BEAT; }
    const [note, , scoop = 0] = line[index];
    const since = t - begins;
    const goal = note ? note + scoop * Math.exp(-since * 22) : pitch;
    pitch += (goal - pitch) * 0.0021;
    const isOn = note && t < ends - 0.028 && t < total * BEAT;
    level += ((isOn ? 1 : 0) - level) * (isOn ? 0.0022 : 0.003);
    phase += (hz(pitch) * (1 + 0.0062 * Math.sin(2 * Math.PI * 5.6 * t) * Math.min(1, since * 4))) / RATE;
    return level * (Math.sin(2 * Math.PI * phase) + 0.05 * Math.sin(4 * Math.PI * phase) + 0.34 * breath(random(), hz(pitch), 9).band);
  }), gain, 0.05);
};
// E dorian, one hook and its answer.
const hook = [[83, 0.75, -2], [86, 0.25], [88, 1, -1], [0, 0.25], [86, 0.25], [83, 0.5], [81, 0.5], [83, 0.5]];
const reply = [[85, 0.75, -1], [83, 0.25], [81, 0.5], [79, 0.5], [76, 1.5, -2], [0, 0.5]];
const lift = [[83, 0.75, -2], [86, 0.25], [88, 0.75, -1], [90, 0.25], [91, 0.75, -1], [90, 0.25], [88, 1]];

// MARK: - Brass, voices and noises

const brass = (notes, beat, beats, gain = 0.13, fall = 0) => notes.forEach((note, i) => {
  const f = filter();
  const phases = [0.1, 0.4, 0.7];
  const length = beats * BEAT;
  add("brass", beat, make(length + 0.08, (t) => {
    const bend = note - 0.8 * Math.exp(-t * 40) + (fall && t > length * 0.45 ? fall * ((t / length - 0.45) / 0.55) ** 1.7 : 0);
    const raw = phases.reduce((sum, _, k) => { phases[k] += (hz(bend) * (1 + (k - 1) * 0.0045)) / RATE; return sum + saw(phases[k]); }, 0) / 3;
    const envelope = Math.min(1, t / 0.012) * (t > length ? Math.max(0, 1 - (t - length) / 0.08) : 1);
    return f(raw, 500 + 3600 * Math.min(1, t / 0.03) * Math.exp(-t * 4), 0.9).low * envelope;
  }), gain, -0.35 + i * 0.22);
});

// A thread speaks: a buzz through three formants, its pitch going up as a question does.
const vowels = { a: [760, 1250, 2600], o: [460, 860, 2500], i: [330, 2200, 2950], e: [520, 1800, 2550], u: [340, 760, 2300] };
const voice = (beat, syllables, base, gain = 0.3, pan = 0) => {
  let when = beat;
  for (const { v, to = v, beats = 0.25, from = 0, up = 0, rest = 0.04 } of syllables) {
    const filters = [filter(), filter(), filter()];
    const length = beats * BEAT;
    let phase = 0;
    add("voices", when, make(length, (t) => {
      const x = t / length;
      phase += (hz(base + from + up * x ** 1.7) * (1 + 0.012 * Math.sin(2 * Math.PI * 6.5 * t))) / RATE;
      const buzz = saw(phase) * 0.8 + 0.06 * random();
      const envelope = Math.min(1, t / 0.018) * Math.min(1, (length - t) / 0.04);
      return envelope * filters.reduce((sum, f, i) => sum + f(buzz, vowels[v][i] + (vowels[to][i] - vowels[v][i]) * x, 9).band * [1, 0.7, 0.35][i], 0);
    }), gain, pan);
    when += beats + rest;
  }
};
const cricket = (beat, gain) => { for (let i = 0; i < 3; i++) add("noises", beat + i * 0.085, make(0.036, (t) => Math.sin(2 * Math.PI * 4350 * t) * Math.sin((Math.PI * t) / 0.036) * (0.7 + 0.3 * Math.sin(2 * Math.PI * 190 * t))), gain, 0.7); };
const snore = (beat) => {
  const f = filter(), g = filter();
  add("noises", beat, make(1.15, (t) => f(random() * (0.4 + 0.6 * Math.abs(Math.sin(2 * Math.PI * 24 * t))), 240 + 160 * t, 3).band * Math.sin((Math.PI * t) / 1.15) ** 2), 0.5, 0.15);
  add("noises", beat + 2.35, make(0.9, (t) => g(random(), 1500 - 700 * t, 5).band * Math.sin((Math.PI * t) / 0.9) ** 2), 0.12, 0.15);
};
const whoosh = (beat, beats, low, high, gain, pan = 0) => {
  const f = filter(), length = beats * BEAT;
  add("noises", beat, make(length, (t) => { const x = t / length; return f(random(), low * (high / low) ** x, 1.6).band * Math.sin(Math.PI * x ** 0.8) ** 1.5; }), gain, pan);
};
const pop = (beat, note, gain = 0.3, pan = 0) => {
  let phase = 0;
  add("noises", beat, make(0.12, (t) => { phase += (hz(note) * (1 + 1.6 * Math.min(1, t / 0.05))) / RATE; return Math.sin(2 * Math.PI * phase) * Math.exp(-t * 34); }), gain, pan);
};
// Down and up of a mechanical switch, with weight under it.
const key = (beat, gain = 1, isBig = true) => {
  const f = filter(), g = filter();
  add("keys", beat, make(0.13, (t) => 1.6 * f(random(), 2700, 2.4).band * Math.exp(-t * 165) + 0.7 * g(random(), 950, 3).band * Math.exp(-t * 75) + (isBig ? 0.9 * Math.sin(2 * Math.PI * (82 * t + 0.8 * (1 - Math.exp(-t * 70)))) * Math.exp(-t * 26) : 0)), gain);
  add("keys", beat + (isBig ? 0.2 : 0.09), make(0.05, (t) => f(random(), 3900, 2.6).band * Math.exp(-t * 210)), gain * 0.55);
};
const skid = (beat, note, pan) => {
  const f = filter();
  let phase = 0;
  add("noises", beat, make(0.24, (t) => {
    phase += hz(note - 17 * (t / 0.24) ** 0.7) / RATE;
    return (0.5 * saw(phase) + 0.25 * random()) * Math.exp(-t * 7) * f(1, 1000).low * 0.6;
  }), 0.2, pan);
};
const bell = (beat, notes, gain) => notes.forEach((note, i) => add("noises", beat + i * 0.09, make(1.4, (t) => (Math.sin(2 * Math.PI * hz(note) * t) + 0.3 * Math.sin(2 * Math.PI * hz(note) * 2.76 * t) * Math.exp(-t * 9)) * Math.exp(-t * 4.2)), gain, 0.2));

// MARK: - Score

const chords = [
  { root: 28, clav: [64, 67, 71, 74], piano: [55, 59, 62, 66], brass: [59, 62, 66, 71] },
  { root: 33, clav: [64, 67, 69, 73], piano: [55, 59, 61, 66], brass: [61, 64, 67, 73] },
];
const chord = (bar) => chords[((bar % 2) + 2) % 2];
const stopOf = (thread) => stops.find((stop) => stop.thread === thread).at;
const backOf = (thread) => answers.find((answer) => answer.thread === thread).press;
const songEnd = wink - 0.5;

const heard = (thread, bar) => {
  if (bar < stopOf(thread)) return [bar, Math.min(songEnd, stopOf(thread))];
  return bar + 4 > backOf(thread) ? [Math.max(bar, backOf(thread)), songEnd] : [bar, bar];
};

for (let bar = 0; bar < songEnd; bar += 4) {
  const { root, clav, piano } = chord(bar / 4);
  drumBar(bar, heard(0, bar));
  bassBar(bar, heard(1, bar), root);
  clavBar(bar, heard(2, bar), clav);
  pianoBar(bar, heard(3, bar), piano);
}

for (let step = 0; step < songEnd * 4; step++) {
  const beat = step / 4;
  const isQuiet = beat >= stops.at(-1).at && beat < answers[0].press;
  if (step % 4 === 0) add("navy", beat, clack, isQuiet ? 0.34 : 0.15, -0.5);
  if (step % 4 === 2) add("navy", beat, clock, isQuiet ? 0.24 : 0.1, 0.5);
  if (!isQuiet || beat >= rise) add("navy", beat + swing(step), shaker, (step % 4 === 2 ? 0.3 : 0.16) * (beat >= rise && beat < answers[0].press ? (beat - rise) / (answers[0].press - rise) + 0.3 : 1), 0.3);
}

add("red", 0, crash, 0.22);
brass(chords[0].brass, 0, 0.45, 0.15);
whistle([...hook, ...reply], 0, 0.19);

const pitches = [57, 50, 64, 54];
const lanes = [-0.3, 0.3, -0.1, 0.4];
stops.forEach(({ thread, at: beat }) => skid(beat, 62 - thread * 3, lanes[thread]));
add("orange", stopOf(1), bassNote(33, 1.4, -14, 1), 0.6);
voice(stopOf(2) + 0.6, [{ v: "a", beats: 0.2 }, { v: "i", beats: 0.2, from: 1 }, { v: "o", to: "u", beats: 0.42, from: 2, up: 7 }], pitches[2], 0.34, lanes[2]);
voice(stopOf(3) + 0.6, [{ v: "e", beats: 0.2 }, { v: "a", to: "e", beats: 0.5, from: 1, up: 6 }], pitches[3], 0.34, lanes[3]);
voice(stopOf(0) + 0.6, [{ v: "a", beats: 0.18 }, { v: "i", beats: 0.18 }, { v: "e", to: "i", beats: 0.4, from: 2, up: 7 }], pitches[0], 0.36, lanes[0]);
voice(stopOf(1) + 0.6, [{ v: "u", beats: 0.22, from: 3 }, { v: "o", beats: 0.22 }, { v: "i", to: "o", beats: 0.5, from: 1, up: 6 }], pitches[1], 0.4, lanes[1]);

for (const beat of [20, 22, 24, 26]) { cricket(beat + 0.25, 0.09); cricket(beat + 0.75, 0.06); }
whistle([[83, 1, -2], [86, 0.5], [88, 2, -1]], 20.4, 0.09);
snore(22.4);
voice(quiet.later[0], [{ v: "a", beats: 0.2 }, { v: "i", beats: 0.2 }, { v: "u", to: "a", beats: 0.5, from: 2, up: 5 }], pitches[2], 0.26, lanes[2]);
voice(quiet.later[1], [{ v: "e", beats: 0.22 }, { v: "o", beats: 0.65, from: 1, up: 6 }], pitches[0], 0.28, lanes[0]);
voice(quiet.later[2], [{ v: "a", beats: 0.4, from: 2 }, { v: "e", beats: 0.3 }, { v: "e", beats: 0.55, from: -1, up: -5 }], pitches[1], 0.32, lanes[1]);

whoosh(rise - 0.8, 1.6, 300, 4200, 0.42);
add("keys", rise + 0.55, tom(36), 0.5);
peeks.forEach((beat, i) => pop(beat, 67 + [0, 3, 7, 10][i], 0.34, -0.45 + i * 0.3));
whoosh(answers[0].press - 2, 2, 250, 6500, 0.2);

whistle(lift, answers[0].press - 4, 0.13);

answers.forEach(({ thread, press, tab, types, from, click }) => {
  key(click, 0.42, false);
  pop(click, 74, 0.2, -0.2);
  if (from > rise + 4) whoosh(from - 0.35, 0.6, 900, 3600, 0.16);
  key(press, 0.95);
  whoosh(press, 1.1, 500, 5200, 0.24, thread % 2 ? 0.5 : -0.5);
  voice(press + 0.12, [{ v: "i", to: "a", beats: 0.34, from: 7, up: 6 }], pitches[thread], 0.26, lanes[thread]);
  if (tab) key(tab, 0.55);
  if (types) for (let i = 0; i < denial.text.length; i++) key(types + i * denial.step, 0.26 + 0.08 * (i % 3 === 0), false);
});
add("red", answers[0].press, crash, 0.18);
fill(answers[2].press - 2);
fill(answers[3].press - 2);

const full = answers[3].press;
for (let beat = full + 4; beat < songEnd; beat++) if (beat < land || beat > land + 1) add("red", beat, cowbell, 0.1, 0.45);
add("red", full, crash, 0.26);
brass(chord(Math.floor(full / 4)).brass, full, 0.4, 0.16);
for (const [beat, bar] of [[together + 0.75, 1], [drawS - 4, 0], [drawS - 2.25, 0], [drawS, 1], [drawS + 1.75, 1]]) brass(chord(bar).brass, beat, 0.32, 0.12);
whistle(hook, drawS - 4, 0.2);
whistle([...lift.slice(0, 7)], drawS, 0.2);
for (const beat of [drawS, windowLine]) whoosh(beat - 0.5, 0.9, 600, 5000, 0.16);
whoosh(drawS + 1.5, 2.5, 220, 7500, 0.34);
fill(land - 2);

add("red", land, crash, 0.34);
add("keys", land, tom(33), 0.6);
brass([...chords[0].brass, 76], land, 0.9, 0.16);
whistle([[88, 1.5, -5], [0, 0.5], [83, 0.5], [86, 0.5], [88, 1, -1]], land, 0.21);
pop(tagline, 72, 0.2);
pop(call, 76, 0.2);
brass(chords[1].brass, land + 4.75, 0.3, 0.11);
brass([...chords[0].brass, 76], songEnd, 0.4, 0.2, -1);
add("orange", songEnd, bassNote(28, 0.6), 0.65);
add("red", songEnd, kick, 1);
add("red", songEnd, snare, 0.6);
add("red", songEnd, crash, 0.2);
bell(wink, [88, 95], 0.14);
voice(wink + 0.05, [{ v: "i", to: "u", beats: 0.2, from: 10, up: 4 }], pitches[2], 0.2);

// MARK: - Mix

const sends = { red: 0.1, orange: 0.02, gold: 0.14, teal: 0.24, navy: 0.3, whistle: 0.42, brass: 0.26, voices: 0.22, noises: 0.3, keys: 0.12 };
const levels = { red: 0.6, orange: 0.52, gold: 0.95, teal: 1.35, navy: 0.95, whistle: 0.72, brass: 1.25, voices: 0.34, noises: 0.95, keys: 0.55 };

const room = (input, times) => {
  const lines = times.map((n) => ({ data: new Float32Array(n), index: 0, dull: 0 }));
  const result = new Float32Array(LENGTH);
  for (let i = 0; i < LENGTH; i++) {
    const read = lines.map((line) => line.data[line.index]);
    const mean = (2 / lines.length) * read.reduce((a, b) => a + b, 0);
    lines.forEach((line, k) => {
      line.dull += 0.42 * (read[k] - mean - line.dull);
      line.data[line.index] = input[i] + 0.8 * line.dull;
      line.index = (line.index + 1) % line.data.length;
    });
    result[i] = read.reduce((sum, x, k) => sum + (k % 2 ? -x : x), 0) / lines.length;
  }
  return result;
};

const DRIVE = 0.68;
let loudest = 0;
const mix = (names) => {
  const left = new Float32Array(LENGTH), right = new Float32Array(LENGTH), wet = new Float32Array(LENGTH);
  for (const name of names) {
    const { left: l, right: r } = bus(name);
    for (let i = 0; i < LENGTH; i++) {
      left[i] += l[i] * levels[name];
      right[i] += r[i] * levels[name];
      if (i >= 720) wet[i] += (l[i - 720] + r[i - 720]) * 0.5 * sends[name] * levels[name];
    }
  }
  const roomLeft = room(wet, [1427, 1777, 2111, 2539, 3011, 3413]);
  const roomRight = room(wet, [1499, 1867, 2207, 2467, 3089, 3547]);
  const lows = [filter(), filter()];
  for (let i = 0; i < LENGTH; i++) {
    const fade = clamp((LENGTH - i) / (0.35 * RATE), 0, 1);
    const l = DRIVE * lows[0](left[i] + roomLeft[i], 28).high, r = DRIVE * lows[1](right[i] + roomRight[i], 28).high;
    loudest = Math.max(loudest, Math.abs(l), Math.abs(r));
    left[i] = Math.tanh(l) * fade;
    right[i] = Math.tanh(r) * fade;
  }
  return { left, right };
};

const save = (name, { left, right }) => {
  const data = Buffer.alloc(44 + LENGTH * 8);
  data.write("RIFF", 0); data.writeUInt32LE(36 + LENGTH * 8, 4); data.write("WAVEfmt ", 8);
  data.writeUInt32LE(16, 16); data.writeUInt16LE(3, 20); data.writeUInt16LE(2, 22); data.writeUInt32LE(RATE, 24);
  data.writeUInt32LE(RATE * 8, 28); data.writeUInt16LE(8, 32); data.writeUInt16LE(32, 34); data.write("data", 36); data.writeUInt32LE(LENGTH * 8, 40);
  for (let i = 0; i < LENGTH; i++) { data.writeFloatLE(left[i], 44 + i * 8); data.writeFloatLE(right[i], 48 + i * 8); }
  writeFileSync(`${out}/${name}.wav`, data);
};

save("mix", mix(Object.keys(sends)));
console.log(`loudest before the clipper: ${loudest.toFixed(2)}`);
if (process.argv.includes("--stems")) for (const name of Object.keys(sends)) save(name, mix([name]));
const peak = Object.fromEntries(Object.entries(buses).map(([name, { left }]) => [name, left.reduce((most, x) => Math.max(most, Math.abs(x)), 0).toFixed(2)]));
console.log(JSON.stringify(peak));
