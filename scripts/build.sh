#!/usr/bin/env bash
# Build Shuttle (Debug) and copy the app to build/Shuttle.app.
# Identity and signing come from Shuttle.xcconfig via the Shuttle target.
set -euo pipefail

cd "$(dirname "$0")/.."

xcodebuild build \
    -project Shuttle.xcodeproj \
    -scheme Shuttle \
    -configuration Debug \
    -derivedDataPath build/DD

rm -rf build/Shuttle.app
cp -R build/DD/Build/Products/Debug/Shuttle.app build/Shuttle.app

echo "Built: $(pwd)/build/Shuttle.app"
