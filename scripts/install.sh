#!/usr/bin/env bash
# Build Shuttle and put it in /Applications, replacing the copy there. Quit Shuttle first.
# See docs/notes/implementation-notes.md#shuttle-and-shuttle-dev
set -euo pipefail

if [ $# -gt 0 ]; then echo "Usage: scripts/install.sh" >&2; exit 2; fi

cd "$(dirname "$0")/.."

installed=/Applications/Shuttle.app
staged=/Applications/.Shuttle-new.app
replaced=/Applications/.Shuttle-old.app
derived=build/install-DD
built="$derived/Build/Products/Release/Shuttle.app"
log=build/install.log
lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

identifier() { plutil -extract CFBundleIdentifier raw "$1/Contents/Info.plist" 2>/dev/null || true; }

stop_if_open() {
    if pgrep -f "^$installed/Contents/MacOS/" > /dev/null; then
        echo "Shuttle is open. Quit it, then run scripts/install.sh again." >&2
        exit 1
    fi
}

if [ -e "$installed" ] && [ "$(identifier "$installed")" != com.siolon.Shuttle ]; then
    echo "$installed is another app. Nothing was changed." >&2
    exit 1
fi
stop_if_open

version=$(git rev-parse --short HEAD)
if [ -n "$(git status --porcelain)" ]; then version="$version plus uncommitted changes"; fi

clean_up() {
    if [ -e "$replaced" ] && [ ! -e "$installed" ]; then mv "$replaced" "$installed"; fi
    # A second app with this identifier could open in place of the installed one.
    rm -rf "$staged" "$built"
}
trap clean_up EXIT
trap 'exit 130' INT TERM

echo "Building Shuttle ($version)…"
mkdir -p build
if ! xcodebuild build -project Shuttle.xcodeproj -scheme Shuttle -configuration Release \
    -derivedDataPath "$derived" SHUTTLE_EDITION=INSTALLED > "$log" 2>&1; then
    grep -E "error:" "$log" | head -20 >&2 || tail -20 "$log" >&2
    echo "The build failed (see $log). Nothing was changed." >&2
    exit 1
fi

rm -rf "$staged"
ditto "$built" "$staged"

codesign --verify --deep --strict "$staged"
if [ "$(identifier "$staged")" != com.siolon.Shuttle ]; then
    echo "The build has the wrong identity. Nothing was changed." >&2
    exit 1
fi
entitlements=$(codesign -d --entitlements - --xml "$staged" 2>/dev/null)
if [[ "$entitlements" == *get-task-allow* ]]; then
    echo "The build still allows debugging. Nothing was changed." >&2
    exit 1
fi

stop_if_open
rm -rf "$replaced"
if [ -e "$installed" ]; then mv "$installed" "$replaced"; fi
mv "$staged" "$installed"
rm -rf "$replaced"
"$lsregister" -f "$installed"

echo "Installed: $installed ($version)"
