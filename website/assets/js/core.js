(() => {
  const listeners = {};
  const on = (name, fn) => (listeners[name] ??= []).push(fn);
  const emit = (name, detail) => (listeners[name] ?? []).forEach((fn) => fn(detail));

  const darkQuery = matchMedia("(prefers-color-scheme: dark)");
  darkQuery.addEventListener("change", () => emit("theme"));

  const light = ["#d9263e", "#f46036", "#f9b233", "#2a9d8f", "#1b3a57"];
  const dark = ["#f04050", "#ff7a45", "#ffc145", "#3dbfae", "#f5e6c8"];

  const still = matchMedia("(prefers-reduced-motion: reduce)");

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
    const fill = document.createElement("span");
    fill.className = "fill";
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

  window.Shuttle = {
    on, emit, still, icon, copyText, segmented,
    threads: () => (darkQuery.matches ? dark : light), light, dark,
  };
})();
