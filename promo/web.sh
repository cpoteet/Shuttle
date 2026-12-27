#!/usr/bin/env bash
# The website's smaller copies of the newest films in promo/films, or of the two given: promo/web.sh wide.mp4 tall.mp4
set -euo pipefail
cd "$(dirname "$0")/.."

out=website/assets/film
newest() { ls -t promo/films/shuttle-promo-"$1"*.mp4 | head -1; }
make() {
  echo "$2 from $1"
  ffmpeg -v error -y -i "$1" -vf "scale=$3:-2" -c:v libx264 -preset slow -crf 24 -profile:v high -pix_fmt yuv420p \
    -c:a aac -b:a 160k -movflags +faststart "$out/shuttle-$2.mp4"
  ffmpeg -v error -y -sseof -3.1 -i "$1" -frames:v 1 -vf "scale=$3:-2" -q:v 4 "$out/shuttle-$2.jpg"
}

wide=${1:-$(newest 16x9)}
tall=${2:-$(newest 4x5)}
mkdir -p "$out"
make "$wide" wide 1600
make "$tall" tall 864
ls -lh "$out"
