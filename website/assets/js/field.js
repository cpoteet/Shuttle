(() => {
  const S = window.Shuttle;
  const host = document.querySelector("[data-field]");
  if (!host) return;
  const COUNT = 167;
  const OURS = 61;
  const svg = document.createElementNS("http://www.w3.org/2000/svg", "svg");
  svg.setAttribute("preserveAspectRatio", "none");
  host.append(svg);
  const lines = Array.from({ length: COUNT }, (_, i) => {
    const line = document.createElementNS("http://www.w3.org/2000/svg", "path");
    line.setAttribute("fill", "none");
    line.style.stroke = i === OURS ? "var(--t1)" : "light-dark(#d9c9a8, #465066)";
    svg.append(line);
    return { line, bend: 0, speed: 0 };
  });
  let width = 0;
  let height = 0;
  let gap = 0;
  let pointer = null;
  let frame = 0;

  const shape = (one, i) => {
    const x = gap * (i + 0.5);
    const y = pointer?.y ?? height / 2;
    one.line.setAttribute("d", Math.abs(one.bend) < 0.05 ? `M${x} 0V${height}` : `M${x} 0Q${x + one.bend * 1.6} ${y} ${x} ${height}`);
  };
  const measure = () => {
    width = host.clientWidth;
    height = host.clientHeight;
    gap = width / COUNT;
    svg.setAttribute("viewBox", `0 0 ${width} ${height}`);
    lines.forEach((one, i) => { one.line.style.strokeWidth = i === OURS ? Math.max(4, gap * 0.72) : Math.max(1, gap * 0.3); shape(one, i); });
  };
  let last = 0;
  const tick = (now) => {
    frame = 0;
    const steps = Math.min(3, Math.max(1, Math.round((now - last) / 8.3)));
    last = now;
    let moves = false;
    lines.forEach((one, i) => {
      const x = gap * (i + 0.5);
      let goal = 0;
      if (pointer) {
        const away = x - pointer.x;
        const reach = Math.max(70, width * 0.075);
        if (Math.abs(away) < reach) goal = Math.sign(away || 1) * (1 - Math.abs(away) / reach) ** 1.6 * reach * 0.52;
      }
      for (let i = 0; i < steps; i++) {
        one.speed = (one.speed + (goal - one.bend) * 0.05) * 0.87;
        one.bend += one.speed;
      }
      if (Math.abs(one.speed) > 0.04 || Math.abs(goal - one.bend) > 0.08) { moves = true; shape(one, i); }
      else if (one.bend !== goal) { one.bend = goal; one.speed = 0; shape(one, i); }
    });
    if (moves) frame = requestAnimationFrame(tick);
  };
  const wake = () => { if (!frame && !S.still.matches) last = performance.now(); if (!frame && !S.still.matches) frame = requestAnimationFrame(tick); };
  host.addEventListener("pointermove", (event) => {
    const box = host.getBoundingClientRect();
    pointer = { x: event.clientX - box.left, y: event.clientY - box.top };
    S.weave(1, "twill", "You combed 167 threads", true);
    wake();
  }, { passive: true });
  host.addEventListener("pointerleave", () => { pointer = null; wake(); });
  new ResizeObserver(() => requestAnimationFrame(measure)).observe(host);
})();
