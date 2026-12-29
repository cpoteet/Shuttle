#!/usr/bin/env bash
# Build Shuttle and put it in /Applications, replacing the copy there. Quit Shuttle first.
# See docs/notes/implementation-notes.md#shuttle-and-shuttle-dev
#   scripts/install.sh              build it from the files as they are
#   scripts/install.sh --release    use the notarized app that scripts/release.sh made last
set -euo pipefail

again=scripts/install.sh
notarized=0
case "${1:-}" in
    "") ;;
    --release) notarized=1; again="$again --release" ;;
    *) echo "Usage: scripts/install.sh [--release]" >&2; exit 2 ;;
esac

cd "$(dirname "$0")/.."

installed=/Applications/Shuttle.app
staged=/Applications/.Shuttle-new.app
replaced=/Applications/.Shuttle-old.app
work=
zip=build/release/Shuttle.zip
derived=build/install-DD
built="$derived/Build/Products/Release/Shuttle.app"
log=build/install.log
lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

identifier() { plutil -extract CFBundleIdentifier raw "$1/Contents/Info.plist" 2>/dev/null || true; }

stop_if_open() {
    if pgrep -f "^$installed/Contents/MacOS/" > /dev/null; then
        echo "Shuttle is open. Quit it, then run $again again." >&2
        exit 1
    fi
}

clean_up() {
    if [ -e "$replaced" ] && [ ! -e "$installed" ]; then mv "$replaced" "$installed"; fi
    # A second app with this identifier could open in place of the installed one.
    rm -rf "$staged" "$built" ${work:+"$work"}
}

if [ -e "$installed" ] && [ "$(identifier "$installed")" != com.siolon.Shuttle ]; then
    echo "$installed is another app. Nothing was changed." >&2
    exit 1
fi
stop_if_open

trap clean_up EXIT
trap 'exit 130' INT TERM

rm -rf "$staged"
if [ "$notarized" = 1 ]; then
    [ -f "$zip" ] || { echo "There is no $zip. Nothing was changed." >&2; exit 1; }
    work=$(mktemp -d -t shuttle-install)
    ditto -x -k "$zip" "$work"
    mv "$work/Shuttle.app" "$staged"
    if [[ "$(spctl --assess --type execute -vv "$staged" 2>&1)" != *"source=Notarized Developer ID"* ]]; then
        echo "$zip isn't notarized. Nothing was changed." >&2
        exit 1
    fi
    version="$(plutil -extract CFBundleShortVersionString raw "$staged/Contents/Info.plist"), notarized"
else
    version=$(git rev-parse --short HEAD)
    if [ -n "$(git status --porcelain)" ]; then version="$version plus uncommitted changes"; fi
    # Its number is the last release's, so it can tell when a newer one is out.
    git fetch --quiet --tags origin 2>/dev/null || true
    release=$(git describe --tags --abbrev=0 --match '2???.*' 2>/dev/null || true)

    echo "Building Shuttle ($version)…"
    mkdir -p build
    if ! xcodebuild build -project Shuttle.xcodeproj -scheme Shuttle -configuration Release \
        -derivedDataPath "$derived" SHUTTLE_EDITION=INSTALLED ${release:+MARKETING_VERSION="$release"} > "$log" 2>&1; then
        grep -E "error:" "$log" | head -20 >&2 || tail -20 "$log" >&2
        echo "The build failed (see $log). Nothing was changed." >&2
        exit 1
    fi
    ditto "$built" "$staged"
fi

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
