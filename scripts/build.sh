#!/usr/bin/env bash
# Build Shuttle Dev and copy the app to build/Shuttle Dev.app: optimized, or unoptimized with --debug.
# Identity and signing come from Shuttle.xcconfig via the Shuttle target.
# scripts/install.sh builds the Shuttle in Applications.
set -euo pipefail

configuration=Release
case "${1:-}" in
    "") ;;
    --debug) configuration=Debug ;;
    *) echo "Usage: scripts/build.sh [--debug]" >&2; exit 2 ;;
esac

cd "$(dirname "$0")/.."

xcodebuild build \
    -project Shuttle.xcodeproj \
    -scheme Shuttle \
    -configuration "$configuration" \
    -derivedDataPath build/DD

app="Shuttle Dev.app"
rm -rf "build/$app"
cp -R "build/DD/Build/Products/$configuration/$app" "build/$app"

echo "Built ($configuration): $(pwd)/build/$app"
