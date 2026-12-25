# Performance of the warm look

What the warm look (`docs/superpowers/specs/2026-12-24-warm-look-design.md`) costs, measured with `scripts/perf.sh` as
`implementation-notes.md`, "Measuring", describes: medians of three runs on an M5 with 16 GB and macOS 27.3.

Its limits, against the baseline:

- `scroll_200`, `stream_200`: at most 5% more `minstr`.
- `idle`: at most 0.1% `cpu_pct`. The spec says 5% here too, but the scene is 2 to 4 million instructions in 10 s, and
  1 million is chance.
- `working`: under 1% `cpu_pct`, and `ws_pct` no higher.
- `panel_200`, `switch`, `send_200`, `start_send`: `main_max_ms` no higher.

## Baseline

Commit `9e5708e` with only the measuring build added.

| Scene | minstr | cpu_pct | ws_pct | main_max_ms | main_over16 | minstr, lowest to highest |
|---|---|---|---|---|---|---|
| idle | 3 | 0.03 | 2.0 | 1.1 | 0 | 3 to 3 |
| working | 70 | 0.79 | 11.7 | 7.9 | 0 | 70 to 79 |
| scroll_200 | 76,544 | 56.58 | 37.6 | 66.4 | 2 | 71,094 to 76,574 |
| stream_200 | 13,821 | 27.10 | 17.3 | 59.1 | 33 | 13,808 to 13,865 |
| panel_200 | 20,576 | 14.77 | 9.5 | 130.3 | 22 | 20,555 to 20,582 |
| send_200 | 9,964 | 14.77 | 14.2 | 100.8 | 14 | 9,962 to 9,991 |
| switch | 38,791 | 30.09 | 6.6 | 357.9 | 23 | 38,079 to 38,968 |
| start_send | 345 | 4.34 | 7.2 | 30.7 | 3 | 2.9% apart |

**Compare only runs that took turns.** The first `scroll_200` and `stream_200` of this set are left out: they took
114,000 to 117,000 and 17,500 to 17,700, and the same build was back at the numbers above minutes later. What on the
Mac caused it wasn't found; it was in use at the time. So a version is judged against the baseline of its own
`perf.sh run baseline <name>`, not against this table, with the Mac left alone.
