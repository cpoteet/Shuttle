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

## Panels and switching (Task 7)

Tasks 1 to 7 together, against the baseline in one run on 2026-12-24.

| Scene | minstr | against the baseline | cpu_pct | ws_pct | main_max_ms (baseline) | main_over16 (baseline) |
|---|---|---|---|---|---|---|
| idle | 3 | same | 0.03 | 2.0 | 1.2 (0.6) | 0 (0) |
| working | 74 | same | 0.79 | 11.2 | 6.9 (7.3) | 0 (0) |
| scroll_200 | 69,189 | -4% | 50.32 | 36.5 | 59.2 (60.4) | 1 (1) |
| stream_200 | 12,828 | same | 26.43 | 18.1 | 58.4 (59.3) | 37 (35) |
| panel_200 | 27,763 | +49% | 24.99 | 21.8 | 124.1 (118.1) | 31 (22) |
| send_200 | 6,949 | -1% | 14.20 | 17.7 | 68.2 (67.9) | 15 (16) |
| switch | 39,113 | +4% | 30.86 | 11.4 | 358.7 (348.8) | 22 (22) |
| start_send | 421 | +28% | 5.90 | 9.3 | 31.3 (29.8) | 3 (3) |

- **Within the limits:** `idle`, `working`, `scroll_200`, `stream_200`, and `send_200` to within chance.
- **`panel_200`**: the runs overlap (112 to 132 ms, the baseline 105 to 125). The hold is the one new layout, as before.
  The extra work is the frames of the move, which have no limit.
- **`switch` is over its limit**, by 7 to 10 ms (2 to 3%), and the runs don't overlap. It comes from the still look,
  not the fade: see the second table. What in it costs that wasn't found; two profiles show no one cause.
- **`start_send`** overlaps too (28 to 33 ms, the baseline 30).

A run before this one had `scroll_200` 44% and `stream_200` 12% over. That was the still look's hidden toolbar
background, not the motion: see `implementation-notes.md`, "Title".

After that run the toolbar's background was hidden again while no thread shows. Two small fixes from the code review
(⌘., and a panel interrupted by a wider one) came later still and aren't measured. The code before those two, in one run
with the baseline and with the still look alone (`5edbd89`):

| Scene | minstr: baseline, still, final | main_max_ms: baseline, still, final |
|---|---|---|
| scroll_200 | 71,147, 88,389, 70,428 | 62.0, 63.3, 66.1 |
| stream_200 | 12,813, 14,984, 12,706 | 55.1, 64.0, 59.8 |
| switch | 38,175, 39,257, 38,493 | 349.4, 356.1, 357.0 |
