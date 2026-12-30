#!/usr/bin/env bash
# The picture a shared link shows, website/assets/img/share.jpg, from promo/share.html.
set -euo pipefail
cd "$(dirname "$0")/.."

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
"/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" --headless=new --user-data-dir="$work/chrome" --no-first-run \
  --hide-scrollbars --force-device-scale-factor=1 --force-color-profile=srgb --window-size=1200,630 --virtual-time-budget=3000 \
  --screenshot="$work/share.png" "file://$PWD/promo/share.html" 2> "$work/log" || { cat "$work/log" >&2; exit 1; }
sips -s format jpeg -s formatOptions 90 "$work/share.png" --out website/assets/img/share.jpg > /dev/null
sips -g pixelWidth -g pixelHeight website/assets/img/share.jpg
