#!/usr/bin/env bash
# Run Shuttle's tests, or the app, in a VMPal VM so this Mac's screen stays free. Optional.
# See docs/notes/implementation-notes.md#tests-in-a-vm
set -euo pipefail

usage() {
    cat <<'USAGE'
Usage: scripts/vm-test.sh [--filter PATTERN]   Build here, run the test suite in the VM.
       scripts/vm-test.sh --app                Build here, open Shuttle Dev in the VM and leave the VM running.
       scripts/vm-test.sh --suspend            Suspend the VM when you're done with the app.

  SHUTTLE_VM=<name or ID>   Another VM than the one called macOS.

Live tests are skipped. Logs go to build/vm-test/.
Exit 0: passed. 1: a test failed or none ran. Anything else: the build or the VM failed.
USAGE
}

mode=tests
filter=()
while [ $# -gt 0 ]; do
    case "$1" in
        --filter)
            if [ $# -lt 2 ]; then echo "--filter needs a pattern." >&2; exit 2; fi
            filter=(--filter "$2"); shift 2 ;;
        --app) mode=app; shift ;;
        --suspend) mode=suspend; shift ;;
        -h|--help) usage; exit 0 ;;
        *) usage >&2; exit 2 ;;
    esac
done
if [ "$mode" != tests ] && [ ${#filter[@]} -gt 0 ]; then usage >&2; exit 2; fi

cd "$(dirname "$0")/.."
root=$PWD
vm=${SHUTTLE_VM:-macOS}
out="$root/build/vm-test"
mkdir -p "$out"

helper=/Applications/VMPal.app/Contents/Helpers/VMPalMachine.app/Contents/MacOS/VMPalMachine
if [ ! -x "$helper" ]; then echo "VMPal isn't installed; run the tests here instead." >&2; exit 2; fi
vmpal() { "$helper" --cli "$@" 9>&-; }
in_vm() { vmpal exec "$vm" -- /bin/zsh -c "$1" vm-test "${@:2}"; }
vm_state() {
    local info
    info=$(vmpal info "$vm" --json) && plutil -extract state raw -o - - <<< "$info"
}

# One run at a time, whichever checkout it comes from. The lock goes when this script exits.
exec 9> "$HOME/Library/Caches/shuttle-vm-test.lock"
if ! lockf -s -t 0 9; then
    echo "Waiting for another vm-test.sh to finish…"
    lockf 9
fi

state=$(vm_state) || exit 2
if [ "$mode" = suspend ]; then
    if [ "$state" = running ]; then vmpal suspend "$vm"; fi
    echo "Suspended: $vm"
    exit 0
fi

echo "Building here at low priority…"
if [ "$mode" = app ]; then build=(scripts/build.sh); else build=(swift build --package-path Packages --build-tests); fi
if ! taskpolicy -c utility "${build[@]}" > "$out/build.log" 2>&1 9>&-; then
    grep -E "error:" "$out/build.log" | head -20 >&2 || tail -20 "$out/build.log" >&2
    echo "The build failed (see build/vm-test/build.log)." >&2
    exit 2
fi

work=$(mktemp -d)
started=0
finish() {
    rm -rf "$work"
    if [ "$started" = 1 ]; then vmpal suspend "$vm" > /dev/null || true; fi
}
trap finish EXIT
trap 'exit 130' INT TERM

state=$(vm_state) || exit 2
if [ "$mode" = tests ] && [ "$state" != running ]; then started=1; fi
vmpal start "$vm" --background --wait > /dev/null

if [ "$mode" = app ]; then
    in_vm 'pkill -x "Shuttle Dev"; while pgrep -qx "Shuttle Dev"; do sleep 0.1; done
        mkdir -p ~/Applications && rm -rf ~/Applications/"Shuttle Dev.app"'
    vmpal cp "$root/build/Shuttle Dev.app" "$vm:Applications/" > /dev/null
    in_vm 'open ~/Applications/"Shuttle Dev.app"'
    echo "Opened in $vm. Run scripts/vm-test.sh --suspend when you're done."
    exit 0
fi

# MARK: - Copy

export COPYFILE_DISABLE=1
products=$(swift build --package-path Packages --build-tests --show-bin-path)
suites=$(cd "$products" && ls -d *.xctest | sed 's/\.xctest$//')
tar -czf "$work/products.tgz" -C "$products" $(cd "$products" && ls -d *.xctest *.bundle PackageFrameworks)
git ls-files -co --exclude-standard -z -- Packages Shuttle/Assets.xcassets \
    | while IFS= read -r -d '' file; do if [ -e "$file" ]; then printf '%s\0' "$file"; fi; done \
    | tar -czf "$work/sources.tgz" --null -T -

if in_vm '[ -e "$1/.git" ]' "$root"; then
    echo "$vm has a real checkout at $root, which this would replace." >&2
    exit 2
fi
in_vm 'mkdir -p ~/shuttle-vm-test && defaults write -g AppleLanguages -array en-US'

xcode=$(xcodebuild -version | paste -sd ' ' -)
if [ "$(in_vm 'cat ~/shuttle-vm-test/xcode-version 2>/dev/null; true')" != "$xcode" ]; then
    platform="$(xcode-select -p)/Platforms/MacOSX.platform/Developer"
    tar -czf "$work/frameworks.tgz" -C "$platform" Library/Frameworks Library/PrivateFrameworks usr/lib
    vmpal cp "$work/frameworks.tgz" "$vm:shuttle-vm-test/" > /dev/null
    in_vm 'cd ~/shuttle-vm-test && rm -rf frameworks && mkdir frameworks && tar -xzf frameworks.tgz -C frameworks \
        && rm frameworks.tgz && print -r -- "$1" > xcode-version' "$xcode"
fi

vmpal cp "$work/products.tgz" "$vm:shuttle-vm-test/" > /dev/null
vmpal cp "$work/sources.tgz" "$vm:shuttle-vm-test/" > /dev/null
in_vm 'set -e
    cd ~/shuttle-vm-test
    rm -rf products && mkdir products && tar -xzf products.tgz -C products
    rm -rf "$1/Packages" "$1/Shuttle" && mkdir -p "$1" && tar -xzf sources.tgz -C "$1"
    rm products.tgz sources.tgz' "$root"

# MARK: - Run

# macOS scrolls nothing while the display is off, so it is turned on and kept on.
run_suite='cd "$1/Packages" || exit 2
caffeinate -du -w $$ > /dev/null 2>&1 &
base=~/shuttle-vm-test
bundle=$base/products/$2.xctest/Contents/MacOS/$2
export DYLD_LIBRARY_PATH=$base/products:$base/frameworks/usr/lib
export DYLD_FRAMEWORK_PATH=$base/frameworks/Library/Frameworks:$base/frameworks/Library/PrivateFrameworks
exec /Library/Developer/CommandLineTools/usr/libexec/swift/pm/swiftpm-testing-helper \
    --test-bundle-path "$bundle" "$bundle" "${@:3}" --testing-library swift-testing'

plain() { sed -E $'s/\x1b\\[[0-9;]*m//g' "$1"; }
ran_count() { plain "$1" | sed -n -E 's/.*Test run with ([0-9]+) tests? in .*/\1/p' | tail -1; }
failures() { plain "$1" | grep -E '^✘ Test .* failed after' | grep -v '^✘ Test run with' || true; }

# Runs the failures again alone, since the VM is slow while every UI test runs at once.
passes_alone() {
    local suite=$1 log=$2 lines names wanted
    lines=$(failures "$log")
    names=$(sed -n -E 's/^✘ Test ([A-Za-z0-9_]+)\(.*/\1/p' <<< "$lines")
    if [ -z "$names" ] || [ "$(wc -l <<< "$names")" -ne "$(wc -l <<< "$lines")" ]; then return 1; fi
    names=$(sort -u <<< "$names")
    wanted=$(wc -l <<< "$names")
    alone=$(paste -sd '|' - <<< "$names")
    echo "      $suite: running alone: ${alone//|/, }"
    in_vm "$run_suite" "$root" "$suite" --filter "/($alone)\\(" > "$log.alone" 2>&1 || return 1
    [ "$(ran_count "$log.alone")" -ge "$wanted" ]
}

failed=0
total=0
for suite in $suites; do
    log="$out/$suite.log"
    rm -f "$log.alone"
    status=0
    in_vm "$run_suite" "$root" "$suite" ${filter[@]+"${filter[@]}"} > "$log" 2>&1 || status=$?
    count=$(ran_count "$log")
    if [ "$status" = 69 ] && [ ${#filter[@]} -gt 0 ]; then
        continue  # EX_UNAVAILABLE: the filter matches nothing in this bundle
    elif [ "$status" = 0 ] && [ -n "$count" ]; then
        echo "ok    $suite: $count tests"
    elif [ -n "$count" ] && passes_alone "$suite" "$log"; then
        echo "ok    $suite: $count tests, but these passed only when run alone: ${alone//|/, }"
    else
        failed=1
        if [ -e "$log.alone" ]; then log="$log.alone"; fi
        echo "FAIL  $suite: exit $status (see ${log#"$root/"})"
        plain "$log" | grep -E "^✘ Test .* (failed|recorded an issue)|error:" | head -20 | sed 's/^/        /' || true
    fi
    total=$((total + ${count:-0}))
done

if [ "$total" = 0 ] && [ "$failed" = 0 ]; then echo "No test ran." >&2; exit 1; fi
exit "$failed"
