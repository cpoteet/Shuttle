#!/usr/bin/env bash
# Test, build, sign and notarize Shuttle, move the waiting news to the website, leave a draft release on GitHub, and
# put the notarized app in /Applications.
# See docs/releasing.md
#   scripts/release.sh          the whole release; publishing the draft is up to you
#   scripts/release.sh --try    only build, sign and pack, into build/trial/Shuttle.zip
set -euo pipefail

try=0
case "${1:-}" in
    "") ;;
    --try) try=1 ;;
    *) sed -n '5,6s/^#   //p' "$0" >&2; exit 2 ;;
esac

cd "$(dirname "$0")/.."

repository=cpoteet/Shuttle
profile="${SHUTTLE_NOTARY_PROFILE:-quill-notary}"
derived=build/release-DD
built="$derived/Build/Products/Release/Shuttle.app"
log=build/release.log
zip=build/release/Shuttle.zip
trial=build/trial/Shuttle.zip
news=https://shuttle.siolon.com/whats-new.html
work=$(mktemp -d -t shuttle-release)
lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

fail() { echo "✗ $1" >&2; exit 1; }

# Other sessions work in this folder too, and a release takes a while.
still_the_commit() {
    [ "$try" = 1 ] && return
    [ "$(git branch --show-current)" = main ] && [ "$(git rev-parse HEAD)" = "$commit" ] \
        && [ -z "$(git status --porcelain)" ] || fail "Something changed here during the release. $1 Run it again."
}

# The website publishes on its own after the push, which takes a minute or so.
news_is_online() {
    for _ in $(seq 60); do
        if [[ "$(curl -fsS -m 10 "$news?release=$number" 2> /dev/null)" == *"data-release=\"$number\""* ]]; then return; fi
        sleep 5
    done
    return 1
}

clean_up() {
    # A second app with this identifier could open in place of the installed one.
    "$lsregister" -u "$PWD/$built" > /dev/null 2>&1 || true
    rm -rf "$built" "$work"
}
trap clean_up EXIT
trap 'exit 130' INT TERM

pack() { ditto -c -k --keepParent --norsrc --noextattr --noqtn "$built" "$1"; }

waiting=$(python3 -I scripts/whats_new.py check) || fail "website/next.md can't be read. Nothing was changed."

if [ "$try" = 0 ]; then
    [ "$(git branch --show-current)" = main ] || fail "A release is made from main."
    [ -z "$(git status --porcelain)" ] || fail "There are uncommitted changes. A release is built from a commit."
    git fetch --quiet --tags origin
    git merge-base --is-ancestor origin/main HEAD || fail "GitHub has commits that aren't here. Pull first."
    xcrun notarytool history --keychain-profile "$profile" > /dev/null 2>&1 \
        || fail "No notarytool login named $profile in the keychain."
fi

releases=$(gh release list --repo "$repository" --limit 100 --json tagName,isDraft --jq '.[] | "\(.tagName) \(.isDraft)"')
if [ "$try" = 0 ] && draft=$(grep ' true$' <<< "$releases"); then
    fail "${draft%% *} is still a draft. Publish or delete it first."
fi
number=$(python3 -I scripts/whats_new.py number $(cut -d' ' -f1 <<< "$releases") $(git tag))
commit=$(git rev-parse HEAD)

echo "▶ Shuttle $number, from $(git rev-parse --short HEAD)"
if [ -n "$waiting" ]; then echo "  News:"; sed 's/^/    /' <<< "$waiting"; else echo "  No news: small fixes only."; fi

mkdir -p build/release build/trial
if [ "$try" = 0 ]; then
    echo "▶ Testing…"
    swift test --package-path Packages > "$log" 2>&1 || { grep -E 'recorded an issue|error:' "$log" | head -20 >&2; fail "The tests failed (see $log)."; }
fi

still_the_commit "Nothing was sent."
echo "▶ Building…"
xcodebuild build -project Shuttle.xcodeproj -scheme Shuttle -configuration Release -derivedDataPath "$derived" \
    SHUTTLE_EDITION=INSTALLED MARKETING_VERSION="$number" CURRENT_PROJECT_VERSION="$number" \
    OTHER_CODE_SIGN_FLAGS=--timestamp > "$log" 2>&1 \
    || { grep -E 'error:' "$log" | head -20 >&2; fail "The build failed (see $log)."; }

still_the_commit "Nothing was sent."
echo "▶ Checking the app…"
codesign --verify --deep --strict "$built"
signature=$(codesign -dvv "$built" 2>&1)
info() { plutil -extract "$1" raw "$built/Contents/Info.plist"; }
[ "$(info CFBundleIdentifier)" = com.siolon.Shuttle ] || fail "The build has the wrong identity."
[ "$(info CFBundleShortVersionString)" = "$number" ] || fail "The build has the wrong version."
[[ "$signature" == *"Authority=Developer ID Application"* ]] || fail "It isn't signed with a Developer ID."
[[ "$signature" == *"(runtime)"* ]] || fail "The hardened runtime is off."
[[ "$signature" == *"Timestamp="* ]] || fail "The signature has no secure timestamp."
[[ "$(codesign -d --entitlements - --xml "$built" 2> /dev/null)" != *get-task-allow* ]] || fail "It still allows debugging."
[ "$(lipo -archs "$built/Contents/MacOS/Shuttle")" = arm64 ] || fail "It isn't built for Apple silicon only."
for file in LICENSE NOTICE Clarc-LICENSE.txt; do
    [ -f "$built/Contents/Resources/$file" ] || fail "$file is missing from the app."
done

if [ "$try" = 1 ]; then
    pack "$trial"
    echo "✓ $trial, signed but not notarized. Nothing was sent, committed or published."
    exit 0
fi

echo "▶ Sending it to Apple and waiting…"
pack "$work/submit.zip"
xcrun notarytool submit "$work/submit.zip" --keychain-profile "$profile" --wait --output-format json > "$work/result.json"
if [ "$(plutil -extract status raw "$work/result.json")" != Accepted ]; then
    xcrun notarytool log "$(plutil -extract id raw "$work/result.json")" --keychain-profile "$profile" >&2
    fail "Apple didn't accept it."
fi
xcrun stapler staple -q "$built"
pack "$zip"

mkdir "$work/unpacked"
ditto -x -k "$zip" "$work/unpacked"
xcrun stapler validate -q "$work/unpacked/Shuttle.app"
[[ "$(spctl --assess --type execute -vv "$work/unpacked/Shuttle.app" 2>&1)" == *"source=Notarized Developer ID"* ]] \
    || fail "Gatekeeper doesn't see a notarized app."

still_the_commit "Nothing is on GitHub."
echo "▶ Putting it on GitHub…"
if [ -n "$waiting" ]; then
    python3 -I scripts/whats_new.py move "$number"
    git commit --quiet -m "What's new in $number" -- website/whats-new.html website/next.md
fi
git push --quiet origin "$(git rev-parse HEAD):refs/heads/main"
page=$(gh release create "$number" --repo "$repository" --draft --target "$commit" --title "Shuttle $number" \
    --notes "[What’s new in Shuttle]($news)" "$zip")

echo "▶ Updating the copy in Applications…"
scripts/install.sh --release || echo "  The release is fine; only that copy is still the old one." >&2

if [ -n "$waiting" ]; then
    echo "▶ Waiting for the news on the website…"
    news_is_online || fail "Shuttle $number is a draft, but don't publish it yet: $news doesn't show its news. See https://github.com/$repository/actions, then publish it here: $page"
fi

echo "✓ Shuttle $number is a draft. Publish it here: $page"
