#!/usr/bin/env bash
# The soundtrack and both films, from the recording that promo/record-app.sh made.
set -euo pipefail
cd "$(dirname "$0")/.."

audio=build/promo/audio
node promo/music.mjs "$audio" > /dev/null
loudness=$(ffmpeg -hide_banner -nostats -i "$audio/mix.wav" -af ebur128 -f null - 2>&1 | awk '/^ +I:/ {value=$2} END {print value}')
ffmpeg -v error -y -i "$audio/mix.wav" -af "volume=$(echo "-14 - ($loudness)" | bc)dB,alimiter=limit=0.84:level=disabled:attack=3:release=60" -c:a pcm_s24le "$audio/final.wav"
[ -d build/promo/node_modules/playwright-core ] || npm install --prefix build/promo playwright-core > /dev/null
for shape in "${@:-feed wide}"; do for one in $shape; do node promo/render.mjs "$one"; done; done
