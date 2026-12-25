(() => {
  const root = document.documentElement;
  const store = {
    get(key) { try { return JSON.parse(localStorage.getItem(key)); } catch { return null; } },
    set(key, value) { try { localStorage.setItem(key, JSON.stringify(value)); } catch {} },
  };

  const savedTheme = store.get("shuttle-theme");
  if (savedTheme) root.dataset.theme = savedTheme;

  const listeners = {};
  const on = (name, fn) => (listeners[name] ??= []).push(fn);
  const emit = (name, detail) => (listeners[name] ?? []).forEach((fn) => fn(detail));

  const darkQuery = matchMedia("(prefers-color-scheme: dark)");
  const isDark = () => (root.dataset.theme ? root.dataset.theme === "dark" : darkQuery.matches);
  darkQuery.addEventListener("change", () => emit("theme"));
  const setTheme = (name) => {
    root.dataset.theme = name;
    store.set("shuttle-theme", name);
    emit("theme");
  };

  const light = ["#d9263e", "#f46036", "#f9b233", "#2a9d8f", "#1b3a57"];
  const dark = ["#f04050", "#ff7a45", "#ffc145", "#3dbfae", "#f5e6c8"];

  const still = matchMedia("(prefers-reduced-motion: reduce)");

  // MARK: - What the visitor did, one row of cloth each
  const rows = store.get("shuttle-cloth") ?? [];
  const weave = (color, pattern, label, once = false) => {
    if (once && rows.some((row) => row.label === label)) return;
    if (rows.at(-1)?.label === label) return;
    rows.push({ color, pattern, label });
    if (rows.length > 24) rows.shift();
    store.set("shuttle-cloth", rows);
    emit("weave", rows);
  };

  const icon = (d, size = 14, width = 1.6) =>
    `<svg viewBox="0 0 16 16" width="${size}" height="${size}" fill="none" stroke="currentColor" stroke-width="${width}" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">${d}</svg>`;

  const copyText = async (text) => {
    try { await navigator.clipboard.writeText(text); return true; } catch {}
    const field = Object.assign(document.createElement("textarea"), { value: text });
    field.style.cssText = "position:fixed;opacity:0";
    document.body.append(field);
    field.select();
    const done = document.execCommand("copy");
    field.remove();
    return done;
  };

  // MARK: - A radio group whose fill slides between its choices
  const segmented = (group, change) => {
    const buttons = [...group.querySelectorAll("button")];
    const fill = document.createElement("i");
    group.prepend(fill);
    const place = () => {
      const picked = buttons.find((button) => button.getAttribute("aria-checked") === "true");
      fill.style.width = `${picked.offsetWidth}px`;
      fill.style.transform = `translateX(${picked.offsetLeft}px)`;
    };
    const pick = (button, focus) => {
      buttons.forEach((other) => {
        other.setAttribute("aria-checked", String(other === button));
        other.tabIndex = other === button ? 0 : -1;
      });
      if (focus) button.focus();
      place();
      change(button.dataset.value);
    };
    group.addEventListener("click", (event) => {
      const button = event.target.closest("button");
      if (button && button.getAttribute("aria-checked") !== "true") pick(button);
    });
    group.addEventListener("keydown", (event) => {
      const step = { ArrowRight: 1, ArrowDown: 1, ArrowLeft: -1, ArrowUp: -1 }[event.key];
      if (!step) return;
      event.preventDefault();
      const index = buttons.indexOf(document.activeElement);
      pick(buttons[(index + step + buttons.length) % buttons.length], true);
    });
    new ResizeObserver(() => requestAnimationFrame(place)).observe(group);
    document.fonts?.ready.then(place);
  };

  // MARK: - Plucked strings, off until asked for
  const sound = { isOn: false, context: null };
  const notes = [329.63, 293.66, 246.94, 220, 164.81];
  const pluck = (thread, strength = 1) => {
    if (!sound.isOn) return;
    const context = (sound.context ??= new AudioContext());
    context.resume();
    const length = Math.round(context.sampleRate / notes[thread]);
    const total = Math.round(context.sampleRate * 1.6);
    const buffer = context.createBuffer(1, total, context.sampleRate);
    const data = buffer.getChannelData(0);
    for (let i = 0; i < length; i++) data[i] = Math.random() * 2 - 1;
    for (let i = length; i < total; i++) data[i] = (data[i - length] + (data[i - length - 1] ?? 0)) * 0.4975;
    const source = context.createBufferSource();
    const gain = context.createGain();
    const tone = context.createBiquadFilter();
    tone.type = "lowpass";
    tone.frequency.value = 2200;
    source.buffer = buffer;
    gain.gain.setValueAtTime(0.11 * Math.min(1, strength), context.currentTime);
    gain.gain.exponentialRampToValueAtTime(0.0001, context.currentTime + 1.5);
    source.connect(tone).connect(gain).connect(context.destination);
    source.start();
  };

  window.Shuttle = {
    store, on, emit, isDark, setTheme, still, rows, weave, icon, copyText, segmented, sound, pluck,
    threads: () => (isDark() ? dark : light), light, dark,
  };
})();
