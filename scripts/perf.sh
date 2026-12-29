#!/usr/bin/env bash
# Measure Shuttle: build a copy with a fake agent, then play fixed scenes in it.
# See docs/notes/implementation-notes.md#measuring
#   scripts/perf.sh build <name>                       build/perf/<name>/Shuttle Perf.app, from the files as they are
#   scripts/perf.sh run [--scenes "a b"] <name>...     each build three times, in turn; prints the median per scene
set -euo pipefail

cd "$(dirname "$0")/.."

all_scenes="idle working scroll_200 stream_200 panel_200 send_200 switch start_send stream_new"
app="Shuttle Perf.app"
derived=build/perf/DD

usage() { sed -n '4,5s/^#   //p' "$0" >&2; exit 2; }

build() {
    [ $# -eq 1 ] || usage
    local log="build/perf/$1.build.log" built="$derived/Build/Products/Release/$app"
    mkdir -p "build/perf/$1"
    if ! xcodebuild build -project Shuttle.xcodeproj -scheme Shuttle -configuration Release \
        -derivedDataPath "$derived" SHUTTLE_EDITION=PERF > "$log" 2>&1; then
        grep -E "error:" "$log" | head -20 >&2 || tail -20 "$log" >&2
        exit 1
    fi
    rm -rf "build/perf/$1/$app"
    ditto "$built" "build/perf/$1/$app"
    echo "Built: build/perf/$1/$app"
}

play() {
    # perl's alarm outlives exec, so a run that hangs ends here.
    perl -e 'alarm 60; exec @ARGV' "build/perf/$1/$app/Contents/MacOS/Shuttle Perf" -scene "$2" 2> build/perf/last-error.log \
        | grep '^scene=' && return
    echo "$1, $2: failed. $(tail -3 build/perf/last-error.log)" >&2
    return 1
}

run() {
    local scenes="$all_scenes" results name scene pass line
    if [ "${1:-}" = --scenes ]; then scenes="$2"; shift 2; fi
    [ $# -ge 1 ] || usage
    for name in "$@"; do
        [ -d "build/perf/$name/$app" ] || { echo "No build called $name." >&2; exit 1; }
    done
    results="build/perf/$(date +%Y%m%d-%H%M%S).txt"
    caffeinate -d -i -w $$ &
    for scene in $scenes; do
        for pass in 1 2 3; do
            for name in "$@"; do
                line=$(play "$name" "$scene")
                echo "build=$name $line" >> "$results"
            done
        done
    done
    python3 - "$results" "$@" <<'PY'
import statistics, sys
rows = [dict(field.split("=", 1) for field in line.split()) for line in open(sys.argv[1])]
keys = ["minstr", "cpu_pct", "ws_pct", "main_max_ms", "main_over16", "mem_mb"]

def median(runs, key):
    # Builds from before December 29, 2026 don't say their memory.
    if key == "mem_mb" and any(key not in run for run in runs):
        return "–"
    return f"{statistics.median(float(run[key]) for run in runs):g}"

print("| Scene | Build | " + " | ".join(keys) + " | minstr spread |")
print("|---" * (len(keys) + 3) + "|")
for scene in dict.fromkeys(row["scene"] for row in rows):
    for build in dict.fromkeys(sys.argv[2:]):
        runs = [row for row in rows if row["scene"] == scene and row["build"] == build]
        medians = [median(runs, key) for key in keys]
        work = [float(run["minstr"]) for run in runs]
        spread = (max(work) - min(work)) / statistics.median(work) * 100
        print(f"| {scene} | {build} | " + " | ".join(medians) + f" | {spread:.1f}% |")
PY
    echo "Every run: $results"
}

command=${1:-}
[ $# -gt 0 ] && shift
case "$command" in
    build) build "$@" ;;
    run) run "$@" ;;
    *) usage ;;
esac
