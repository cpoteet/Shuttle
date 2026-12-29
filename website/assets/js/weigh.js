(() => {
  const S = window.Shuttle;
  const rows = [...document.querySelectorAll(".weigh-row")];
  const kinds = {
    memory: {
      title: "Memory in use while the agent waits on a tool",
      write: (value) => (value >= 1000 ? `${(value / 1000).toFixed(1)} GB` : `${Math.round(value / 10) * 10} MB`),
    },
    processor: {
      title: "CPU in use while the agent waits on a tool, as a share of one core",
      write: (value) => (value < 10 ? `${value.toFixed(1)}%` : `${Math.round(value)}%`),
    },
  };
  S.segmented(document.querySelector("[data-weigh-pick]"), (kind) => {
    const values = rows.map((row) => Number(row.dataset[kind]));
    const most = Math.max(...values);
    document.querySelector("[data-weigh-title]").textContent = kinds[kind].title;
    rows.forEach((row, i) => {
      row.querySelector(".amount").style.width = `${(values[i] / most) * 100}%`;
      row.querySelector(".value").textContent = kinds[kind].write(values[i]);
    });
  });
})();
