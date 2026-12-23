#!/usr/bin/env bash
# Build Shuttle and copy the app to build/Shuttle.app: optimized, or unoptimized with --debug.
# Identity and signing come from Shuttle.xcconfig via the Shuttle target.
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

rm -rf build/Shuttle.app
cp -R "build/DD/Build/Products/$configuration/Shuttle.app" build/Shuttle.app

echo "Built ($configuration): $(pwd)/build/Shuttle.app"
