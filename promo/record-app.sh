#!/usr/bin/env bash
# Build the real app with staged agents in build/promo/src and record its window for the promo.
# See promo/README.md
set -euo pipefail

cd "$(dirname "$0")/.."

work=build/promo
app="Shuttle Perf.app"
mkdir -p "$work/src"
rsync -a --delete --exclude build --exclude .git --exclude .build --exclude website --exclude promo ./ "$work/src/"
rm -f "$work"/src/Shuttle/Perf/*.swift
cp promo/app/*.swift "$work/src/Shuttle/Perf/"
sed -i '' 's/engines: \[PerfEngine()\]/engines: [PromoEngine.claude, PromoEngine.codex]/; s/storage: storage, drift: drift)/storage: storage, now: { PerfDriver.clock.now }, drift: drift)/' "$work/src/Shuttle/ShuttleApp.swift"
sed -i '' 's/^SHUTTLE_ID_PERF = .*/SHUTTLE_ID_PERF = com.siolon.Shuttle.promo/' "$work/src/Shuttle.xcconfig"

if ! xcodebuild build -project "$work/src/Shuttle.xcodeproj" -scheme Shuttle -configuration Release \
    -derivedDataPath "$work/DD" SHUTTLE_EDITION=PERF > "$work/build.log" 2>&1; then
    grep -E "error:" "$work/build.log" | sort -u | head -20 >&2 || tail -20 "$work/build.log" >&2
    exit 1
fi

perl -e 'alarm 90; exec @ARGV' "$work/DD/Build/Products/Release/$app/Contents/MacOS/Shuttle Perf" \
    -out "$PWD/$work/app.mov" > "$work/app-marks.txt" 2> "$work/app-errors.txt" || { tail -5 "$work/app-errors.txt" >&2; exit 1; }
cat "$work/app-marks.txt"

rm -rf "$work/app"; mkdir -p "$work/app"
ffmpeg -v error -y -i "$work/app.mov" -vf "fps=60,format=yuvj444p" -q:v 2 "$work/app/%05d.jpg"
echo "$(ls "$work/app" | wc -l) pictures in $work/app"
