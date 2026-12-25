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

## All of it (Tasks 1 to 12)

The finished warm look against the baseline, in one run that ended at midnight on 2026-12-25, with nobody at the Mac.

| Scene | minstr | against the baseline | cpu_pct (baseline) | ws_pct (baseline) | main_max_ms (baseline) | main_over16 (baseline) |
|---|---|---|---|---|---|---|
| idle | 2 | same | 0.03 (0.03) | 1.6 (1.9) | 1.0 (1.1) | 0 (0) |
| working | 41 | -48% | 0.48 (0.76) | 12.6 (10.7) | 4.4 (6.8) | 0 (0) |
| scroll_200 | 116,838 | same | 68.55 (68.50) | 37.5 (36.8) | 37.6 (58.8) | 22 (39) |
| stream_200 | 19,377 | +11% | 31.07 (28.62) | 19.8 (16.9) | 153.6 (60.9) | 34 (36) |
| panel_200 | 33,252 | +63% | 26.85 (14.45) | 21.4 (8.9) | 122.2 (129.8) | 33 (21) |
| send_200 | 19,015 | +87% | 24.80 (14.91) | 21.5 (14.0) | 406.7 (98.7) | 18 (16) |
| switch | 39,314 | +3% | 31.15 (30.01) | 11.2 (6.2) | 371.2 (356.8) | 25 (23) |
| start_send | 1,098 | +212% | 11.86 (4.46) | 12.1 (6.2) | 38.2 (33.7) | 2 (3) |

- **Within the limits:** `idle`, `scroll_200`, `panel_200`, and `working` for Shuttle itself, which does half the work.
- **`working` in WindowServer isn't settled.** With the weave it is either about 8.4 or about 12.7, with nothing between:
  8.3, 12.6 and 8.4 in one run, 12.9, 12.6 and 12.6 in this one. The old pulse was 10.6 to 11.3 in both. What decides
  between the two wasn't looked into.
- **`send_200` is over its limit, and it is the flight.** For the 0.42 s of a send, the message, the thread's scroll and
  the message box all move, and on a 120 Hz screen those frames follow each other without a pause, so they count as one
  hold. There are hardly more long stretches than before (18 against 16). In the VM, whose screen is slower, the same
  build shows 130 to 180 ms.
- **`stream_200` is over by 11% instead of 5%**, for the same reason: it starts with a send. Its streaming costs the same.
- **`switch` is 14 ms (4%) over.** It was 45 in the run before, when every finished work row still measured its line three
  times. Part 1's 7 to 10 ms are in it.
- **`start_send`** is 5 ms over: the start's leave, the ribbon included.
- The baseline itself scrolls at 116,000 here and at 71,000 to 77,000 in the runs above. As said there, only one run's
  builds compare.

## The final code

After that run, a thread of more than 60 rows went back to jumping to its end at a send, and only the message flies. All
eight scenes again, against the baseline in one run at 00:20 on 2026-12-25, with nobody at the Mac.

| Scene | minstr | against the baseline | cpu_pct (baseline) | ws_pct (baseline) | main_max_ms (baseline) | main_over16 (baseline) |
|---|---|---|---|---|---|---|
| idle | 3 | same | 0.03 (0.04) | 0.2 (0.3) | 1.1 (1.3) | 0 (0) |
| working | 37 | -53% | 0.46 (0.79) | 7.3 (7.5) | 4.1 (6.9) | 0 (0) |
| scroll_200 | 118,795 | -1% | 69.37 (69.24) | 37.5 (37.4) | 33.5 (52.5) | 4 (14) |
| stream_200 | 17,308 | -2% | 30.15 (28.71) | 16.5 (14.0) | 205.8 (66.3) | 35 (33) |
| panel_200 | 33,283 | +63% | 26.57 (14.38) | 20.2 (5.8) | 115.3 (124.6) | 32 (22) |
| send_200 | 10,991 | +8% | 19.94 (14.77) | 21.3 (11.3) | 261.5 (95.7) | 24 (16) |
| switch | 38,949 | +1% | 30.09 (29.30) | 9.3 (4.0) | 369.7 (355.5) | 22 (22) |
| start_send | 1,089 | +218% | 11.51 (4.05) | 10.0 (3.1) | 37.0 (28.8) | 3 (3) |

- **Within the limits:** `idle`, `working`, `scroll_200`, `stream_200` and `panel_200`. For WindowServer in `working` that
  is true of this run; the one before had 12.6 against 10.7, and why wasn't found.
- **`stream_200`** has its limit on `minstr`. Its longest hold is 206 ms against 66, since the scene starts with a send.
- **Over, all in `main_max_ms`:** `send_200`, `switch` by 14 ms (4%) and `start_send` by 8 ms.
- **The longest wait in `send_200` is no longer than before, but there are more short ones.** Two builds with an extra timer, the baseline and this code, asked
  the main thread for an answer again and again during the scene, three runs each. The longest wait was 80 to 81 ms, the
  baseline's 81 to 84. So most of the 261 ms is frames of the flight that follow each other without a pause. What the
  flight does add are waits: 39 to 41 over 17 ms in five sends, where the baseline has 20 to 24, and 6 to 10 over 50 ms,
  where it has 5. Their cause wasn't looked into.
- **`start_send`** by the same timer: 32 to 33 ms, the baseline 19 to 30.

A next step for the send would be to let Core Animation move the copy.
