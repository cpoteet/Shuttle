(() => {
  const S = window.Shuttle;
  const rows = [...document.querySelectorAll(".weigh-row")];
  const kinds = {
    memory: {
      title: "Memory in use while the agent waits on a tool",
      write: (value) => (value >= 1000 ? `${(value / 1000).toFixed(1)} GB` : `${Math.round(value / 10) * 10} MB`),
    },
    processor: {
      title: "Processor in use while the agent waits on a tool, as a share of one core",
      write: (value) => (value < 10 ? `${value.toFixed(1)}%` : `${Math.round(value)}%`),
    },
  };
  S.segmented(document.querySelector("[data-weigh-pick]"), (kind) => {
    const values = rows.map((row) => row.dataset[kind].split(" ").map(Number));
    const most = Math.max(...values.map(([all]) => all));
    document.querySelector("[data-weigh-title]").textContent = kinds[kind].title;
    rows.forEach((row, i) => {
      const [all, its] = values[i];
      row.querySelector(".amount").style.width = `${(all / most) * 100}%`;
      row.querySelector(".its").style.flexGrow = its;
      row.querySelector(".agent").style.flexGrow = all - its;
      row.querySelector(".value").textContent = kinds[kind].write(all);
    });
  });
})();
