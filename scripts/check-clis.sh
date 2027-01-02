#!/usr/bin/env bash
# Check the installed claude and codex against Shuttle. See docs/updating.md and
# docs/notes/implementation-notes.md#cli-checks
set -uo pipefail

usage() {
    cat <<'EOF'
Usage: scripts/check-clis.sh [--claude PATH] [--codex PATH] [--live] [--record-tested]

  --claude PATH     Check this copy of claude instead of Homebrew's.
  --codex PATH      Check this copy of codex instead of Homebrew's.
  --live            Also run the tests that talk to the real CLIs. Uses some of your plan.
  --record-tested   With --live, and only when everything passed: record these versions as tested.

Exit 0: everything checked passed. 1: a check failed. 2: a CLI is missing or doesn't answer.
EOF
}

claude_path=""
codex_path=""
live=0
record=0
while [ $# -gt 0 ]; do
    case "$1" in
        --claude|--codex)
            if [ $# -lt 2 ]; then echo "$1 needs a path." >&2; exit 2; fi
            path=${2/#\~/$HOME}
            case "$path" in /*) ;; *) path="$PWD/$path" ;; esac
            if [ "$1" = --claude ]; then claude_path=$path; else codex_path=$path; fi
            shift 2 ;;
        --live) live=1; shift ;;
        --record-tested) record=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) usage >&2; exit 2 ;;
    esac
done
if [ "$record" = 1 ] && [ "$live" = 0 ]; then
    echo "--record-tested needs --live: only a live pass counts as tested." >&2
    exit 2
fi
if [ "$record" = 1 ] && [ -n "$claude_path$codex_path" ]; then
    echo "--record-tested records the copies Shuttle uses; run it without --claude or --codex." >&2
    exit 2
fi

cd "$(dirname "$0")/.." || exit 2
root=$PWD
out="$root/build/cli-check"
mkdir -p "$out"

# The live switches too: without --live nothing may reach a model, whatever the shell exports.
for name in $(env | sed -n -E 's/^((CLAUDE|ANTHROPIC|MCP_|CODEX_|OPENAI_|SHUTTLE_LIVE_)[^=]*)=.*/\1/p'); do
    unset "$name"
done

trap 'jobs -p | xargs kill 2>/dev/null' EXIT

# Runs a command in a process group of its own and kills the whole group at the limit.
limited() {
    perl -e '
        my $seconds = shift;
        my $pid = fork;
        if (!$pid) { setpgrp(0, 0); exec @ARGV; exit 127; }
        $SIG{ALRM} = sub { kill "KILL", -$pid; };
        alarm $seconds;
        waitpid $pid, 0;
        exit($? & 127 ? 124 : $? >> 8);
    ' "$@"
}

# The cask or formula an executable belongs to; empty when Homebrew didn't install it.
homebrew_name() {
    local target prefix kind rest
    target=$(realpath "$1" 2>/dev/null) || return 0
    for prefix in /opt/homebrew /usr/local; do
        prefix=$(realpath "$prefix" 2>/dev/null) || continue
        for kind in Caskroom Cellar; do
            case "$target" in
                "$prefix/$kind"/*/*)
                    rest=${target#"$prefix/$kind/"}
                    echo "${rest%%/*}"
                    return 0 ;;
            esac
        done
    done
}

# Finds a CLI the way CLILocator does: in Homebrew only, never through PATH.
find_cli() {
    local name=$1 prefix
    for prefix in /opt/homebrew /usr/local; do
        if [ -x "$prefix/bin/$name" ] && [ -n "$(homebrew_name "$prefix/bin/$name")" ]; then
            echo "$prefix/bin/$name"
            return 0
        fi
    done
    return 1
}

resolve() {
    local name=$1 given=$2 path
    if [ -n "$given" ]; then
        path=$given
        if [ ! -x "$path" ]; then
            echo "$name: $given is not an executable" >&2
            return 1
        fi
    elif ! path=$(find_cli "$name"); then
        echo "$name: not found in Homebrew" >&2
        return 1
    fi
    echo "$path"
}

version_of() {
    local path=$1 prefix=$2 output
    output=$(limited 10 "$path" --version 2>/dev/null) || return 1
    echo "$output" | sed -n -E "1s/^${prefix}([0-9]+\.[0-9]+\.[0-9]+).*/\1/p"
}

describe() {
    local name=$1 path=$2 version=$3 owner
    owner=$(homebrew_name "$path")
    if [ -n "$owner" ]; then owner="Homebrew ($owner)"; else owner="not from Homebrew"; fi
    echo "$name $version · $path · $owner"
}

claude=$(resolve claude "$claude_path") || exit 2
codex=$(resolve codex "$codex_path") || exit 2
claude_version=$(version_of "$claude" "")
codex_version=$(version_of "$codex" "codex-cli ")
if [ -z "$claude_version" ]; then echo "claude: $claude did not answer --version" >&2; exit 2; fi
if [ -z "$codex_version" ]; then echo "codex: $codex did not answer --version" >&2; exit 2; fi
describe claude "$claude" "$claude_version"
describe codex "$codex" "$codex_version"
echo

failed=()
note() {
    local status=$1 label=$2 log=${3:-}
    if [ "$status" = 0 ]; then
        echo "ok    $label"
    else
        echo "FAIL  $label${log:+ (see ${log#"$root/"})}"
        failed+=("$label")
    fi
}

plain() { sed -E $'s/\x1b\\[[0-9;]*m//g' "$1"; }

# MARK: - Free checks

python3 -I scripts/cli/claude_startup.py --claude "$claude" > "$out/startup.log" 2>&1 &
startup_job=$!

summary="$out/codex-schema-methods.json"
rm -f "$summary"
python3 -I scripts/cli/codex_schema.py --codex "$codex" --out "$summary" \
    --baseline Packages/Tests/CodexEngineTests/Fixtures/codex-schema-methods.json > "$out/schema.log" 2>&1
schema_status=$?

(
    cd Packages || exit 1
    export SHUTTLE_REAL_HISTORY=1 SHUTTLE_REAL_CLI=1
    export SHUTTLE_CLAUDE_EXECUTABLE="$claude" SHUTTLE_CODEX_EXECUTABLE="$codex"
    if [ -f "$summary" ]; then export SHUTTLE_CODEX_SCHEMA="$summary"; fi
    swift test
) > "$out/tests.log" 2>&1
tests_status=$?

wait "$startup_job"
startup_status=$?
if [ "$startup_status" = 0 ] && ! grep -q "^claude startup: $claude_version\$" "$out/startup.log"; then
    echo "FAIL the session reported another version than --version ($claude_version)" >> "$out/startup.log"
    startup_status=1
fi

# A plain copy: `grep -q` on a pipe would end the pipe early, which pipefail reports as a failure.
results="$out/tests.txt"
plain "$out/tests.log" > "$results"
failed_suites=$(sed -n -E 's/^✘ Suite ([A-Za-z0-9_]+) failed.*/\1/p' "$results" | sort -u)
suite_failed() { grep -qx "$1" <<< "$failed_suites"; }
other_failures=$(echo "$failed_suites" | grep -vx -e CodexSchemaTests -e RealHistoryTests -e RealClaudeTests \
    -e RealCodexTests -e '' | tr '\n' ' ')
# The line each check prints and the test that prints it.
expected_lines='REAL CLI claude sign-in state|RealClaudeTests/theSignInStateIsReadable
REAL CLI claude catalog|RealClaudeTests/catalogListsModelsCommandsSkillsAndPlugins
REAL CLI claude controls|RealClaudeTests/aNewSessionTakesEveryControlBeforeAMessage
REAL CLI claude readings|RealClaudeTests/usageContextAndSettingsAreReadable
REAL CLI claude defaults|RealClaudeTests/defaultsInEffectAreReadable
REAL CLI claude folder mode|RealClaudeTests/aFoldersModeIsReadable
REAL CLI claude servers|RealClaudeTests/theServersStatusIsReadable
REAL CLI claude title|RealClaudeTests/theTitleRequestIsAccepted
REAL CLI claude side question|RealClaudeTests/theSideQuestionRequestIsKnown
REAL CLI claude going back|RealClaudeTests/theRewindRequestIsKnown
REAL CLI claude running session|RealClaudeTests/aRunningSessionIsFound
REAL CLI claude no folder|RealClaudeTests/aNoFolderSessionTakesAnyModeAndAllowsTheWeb
REAL CLI claude tool questions|RealClaudeTests/toolServerQuestionsAreAnswered
REAL CLI claude family tools|RealClaudeTests/shuttlesToolsAreConnected
REAL CLI claude artifacts|RealClaudeTests/artifactsCanBePublished
REAL CLI claude cloud sessions|RealClaudeTests/cloudSessionsCanBeRead
REAL CLI claude publishing off|RealClaudeTests/publishingIsOffByDefault
REAL CLI claude server list|RealClaudeTests/theServersCanBeListedAndKeptOut
REAL CLI claude sign-in|RealClaudeTests/aServerCanBeSignedInTo
REAL CLI claude connectors|RealClaudeTests/connectorsCanBeChosen
REAL CLI claude mods|RealClaudeTests/modsAreBlockedAndTheRestOfTheirPluginIsNot
REAL CLI claude untrusted folder|RealClaudeTests/anUntrustedFoldersOwnSettingsStayOff
REAL CLI codex sign-in state|RealCodexTests/theSignInStateIsReadable
REAL CLI codex catalog|RealCodexTests/catalogListsModelsModesAndCommands
REAL CLI codex thread|RealCodexTests/aNewThreadReportsUsageAndTakesSettings
REAL CLI codex defaults|RealCodexTests/defaultsInEffectAreReadable
REAL CLI codex title thread|RealCodexTests/theTitleThreadIsIsolated
REAL CLI codex no folder|RealCodexTests/aNoFolderThreadOpensInItsMode
REAL CLI codex sites|RealCodexTests/sitesCanBePublished
REAL CLI codex app requests|RealCodexTests/fullAccessLetsAppRequestsThrough
REAL CLI codex reviewer|RealCodexTests/aProfileSaysWhoReviews
REAL CLI codex instructions|RealCodexTests/theUsersInstructionsAreReadable
REAL CLI codex tool questions|RealCodexTests/toolServerQuestionsAreAnswered
REAL CLI codex failed server|RealCodexTests/aServerThatCannotStartIsReported
REAL CLI codex server list|RealCodexTests/theServersCanBeListedAndSwitched
REAL CLI codex sign-in|RealCodexTests/aServerCanBeSignedInTo
REAL CLI codex apps|RealCodexTests/theAppsCanBeSwitchedOff
REAL CLI codex Mac apps|RealCodexTests/macAppsCanBeReached
REAL CLI codex blocked action|RealCodexTests/theRecordOfABlockIsReadable
REAL CLI codex left out|RealCodexTests/unwantedNotificationsAreLeftOut
REAL SCHEMA requests, installed summary|CodexSchemaTests/everyRequestShuttleSendsIsInTheSchema
REAL SCHEMA messages, installed summary|CodexSchemaTests/everyMessageShuttleHandlesIsInTheSchema
REAL SCHEMA items, installed summary|CodexSchemaTests/everyItemTypeIsKnown
REAL SCHEMA command approvals, installed summary|CodexSchemaTests/everyFieldOfACommandApprovalIsInTheSchema
REAL SCHEMA history cuts, installed summary|CodexSchemaTests/forksAndRevertsCanEndAtATurn
REAL HISTORY claude|RealHistoryTests/newestSessionsOpen
REAL HISTORY codex|RealHistoryTests/newestThreadsOpen
REAL HISTORY claude context|RealHistoryTests/aSavedSessionsContextIsReadable
REAL HISTORY codex context|RealHistoryTests/savedThreadsHaveTheirContext'
missing_lines() {
    local line test
    while IFS='|' read -r line test; do
        case "$line" in "$1 "*) ;; *) continue ;; esac
        grep -q "^$line:" "$results" \
            || echo "        missing: \"${line#"$1 "}\", which $test prints when it passes"
        grep -qs "func ${test#*/}(" Packages/Tests/*/"${test%/*}.swift" \
            || echo "        missing: the test $test. Was it renamed?"
    done <<< "$expected_lines"
}
# The tests of a suite that expected_lines leaves out.
unlisted_tests() {
    local file test
    for file in Packages/Tests/*/"$1.swift"; do
        awk '/^ *@Test/ { marked = 1 }
             marked && match($0, /func [A-Za-z0-9_]+/) { print substr($0, RSTART + 5, RLENGTH - 5); marked = 0 }' "$file"
    done | while read -r test; do
        grep -q "|$1/$test\$" <<< "$expected_lines" \
            || echo "        not in expected_lines: the test $1/$test. Add it with the line it prints."
    done
}
issues_in() { sed -n -E "s/^✘ Test ([A-Za-z0-9_]+)\(.*\) recorded an issue at $1[^:]*:[0-9:]+ (.*)/        \1: \2/p" "$results"; }

note "$startup_status" "Claude startup" "$out/startup.log"
sed -n 's/^  /        /p; /^FAIL/s/^/        /p' "$out/startup.log"

missing=$(missing_lines "REAL SCHEMA")
if suite_failed CodexSchemaTests || [ -n "$missing" ]; then schema_status=1; fi
note "$schema_status" "Codex schema" "$out/schema.log"
sed -n 's/^  \([+-]\)/        \1/p; /^FAIL/s/^/        /p' "$out/schema.log"
unhandled=$(sed -n 's/^UNHANDLED //p' "$results" | sort -u | paste -sd ',' - | sed 's/,/, /g')
if [ -n "$unhandled" ]; then echo "        server requests Shuttle doesn't handle: $unhandled"; fi
sed -n 's/^REAL SCHEMA /        /p' "$results"
if [ -n "$missing" ]; then echo "$missing"; fi
issues_in CodexSchemaTests

features_status=0
for suite in RealClaudeTests RealCodexTests; do
    if suite_failed "$suite"; then features_status=1; fi
done
missing=$(missing_lines "REAL CLI"; unlisted_tests RealClaudeTests; unlisted_tests RealCodexTests)
if [ -n "$missing" ]; then features_status=1; fi
note "$features_status" "Features that need no reply" "$out/tests.log"
sed -n 's/^REAL CLI /        /p' "$results"
if [ -n "$missing" ]; then echo "$missing"; fi
issues_in RealClaudeTests
issues_in RealCodexTests

history_status=0
missing=$(missing_lines "REAL HISTORY"; unlisted_tests RealHistoryTests)
if suite_failed RealHistoryTests || [ -n "$missing" ]; then history_status=1; fi
note "$history_status" "Recent history" "$out/tests.log"
sed -n 's/^REAL HISTORY /        /p' "$results"
if [ -n "$missing" ]; then echo "$missing"; fi
issues_in RealHistoryTests
# Not the CLI's files, so what is wrong with them only warns.
desktop=$(sed -n 's/^DESKTOP FILES //p' "$results")
case "$desktop" in
    ok:*) echo "        desktop app's sessions:${desktop#ok:}" ;;
    *) echo "WARN  Sub-sessions of the desktop app: ${desktop:-DesktopFilesTests printed nothing}" ;;
esac

suite_status=0
if [ -n "$other_failures" ] || { [ "$tests_status" != 0 ] && [ -z "$failed_suites" ]; }; then suite_status=1; fi
note "$suite_status" "Test suite" "$out/tests.log"
if [ "$suite_status" != 0 ]; then
    grep -E "^✘ Test .* failed|error:" "$results" | head -20 | sed 's/^/        /'
fi

python3 -I - "$HOME/Library/Application Support/Shuttle/drift.json" <<'EOF'
import json, sys
try:
    with open(sys.argv[1]) as file:
        entries = json.load(file)
except (OSError, ValueError):
    entries = []
print()
if not entries:
    print("Drift record: nothing unrecognized has been seen.")
else:
    print(f"Drift record ({len(entries)} names Shuttle didn't know):")
    for entry in sorted(entries, key=lambda item: item.get("lastSeen", ""), reverse=True):
        version = entry.get("cliVersion") or "version unknown"
        print(f"        {entry.get('engine')} {version}: {entry.get('reason')} {entry.get('name')}, "
              f"seen {entry.get('count')}, last {str(entry.get('lastSeen', ''))[:10]}")
EOF

# MARK: - Live tests

failed_tests() { plain "$1" | sed -n -E 's/^✘ Test ([A-Za-z0-9_]+)\(.*\)( with [0-9]+ test cases?)? failed.*/\1/p' | sort -u | paste -sd '|' -; }

# How many tests a run executed; SwiftPM exits 0 when a filter matches none, so a pass needs this too.
ran_count() { plain "$1" | sed -n -E 's/.*Test run with ([0-9]+) tests? in .*/\1/p' | tail -1; }

run_live() {
    local label=$1 suite=$2 switch=$3 log="$out/live-$2.log" names wanted count
    (cd Packages && env "$switch=1" SHUTTLE_CLAUDE_EXECUTABLE="$claude" SHUTTLE_CODEX_EXECUTABLE="$codex" \
        swift test --skip-build --filter "$suite") > "$log" 2>&1
    local status=$?
    count=$(ran_count "$log")
    if [ "$status" = 0 ] && [ "${count:-0}" -eq 0 ]; then
        echo "      $label: no test ran. Was $suite renamed?"
        status=1
    fi
    names=$(failed_tests "$log")
    if [ "$status" != 0 ] && [ -n "$names" ]; then
        echo "      $label: rerunning once: ${names//|/, }"
        (cd Packages && env "$switch=1" SHUTTLE_CLAUDE_EXECUTABLE="$claude" SHUTTLE_CODEX_EXECUTABLE="$codex" \
            swift test --skip-build --filter "$suite/($names)\(") > "$log.rerun" 2>&1
        status=$?
        log="$log.rerun"
        wanted=$(tr '|' '\n' <<< "$names" | grep -c .)
        count=$(ran_count "$log")
        if [ "$status" = 0 ] && [ "${count:-0}" -ne "$wanted" ]; then
            echo "      $label: the rerun ran ${count:-0} of $wanted tests"
            status=1
        fi
    fi
    note "$status" "$label" "$log"
    if [ "$status" != 0 ]; then
        plain "$log" | grep -E "^✘ Test .* (failed|recorded an issue)|error:" | head -20 | sed 's/^/        /'
    fi
}

if [ "$live" = 1 ]; then
    echo
    if [ ${#failed[@]} -gt 0 ]; then
        echo "Live tests skipped: fix the checks above first."
    else
        echo "Live tests (these use your plan):"
        run_live "Claude live tests" LiveClaudeTests SHUTTLE_LIVE_CLAUDE
        run_live "Sub-session live tests" LiveFamilyTests SHUTTLE_LIVE_CLAUDE
        run_live "Mac apps live test" LiveMacAppsTests SHUTTLE_LIVE_CLAUDE
        run_live "Codex live tests" LiveCodexTests SHUTTLE_LIVE_CODEX
    fi
fi

# MARK: - Result

record_tested() {
    local file=$1 type=$2 version=$3
    cat > "$file" <<EOF
// Written by scripts/check-clis.sh --record-tested; see docs/notes/implementation-notes.md#cli-checks
enum $type {
    static let version: String? = "$version"
}
EOF
}

echo
if [ ${#failed[@]} -gt 0 ]; then
    echo "Failed: $(IFS=,; echo "${failed[*]}" | sed 's/,/, /g')"
    exit 1
fi
if [ "$record" = 1 ]; then
    if ! record_tested Packages/Sources/ClaudeEngine/ClaudeTestedVersion.swift ClaudeTestedVersion "$claude_version" \
        || ! record_tested Packages/Sources/CodexEngine/CodexTestedVersion.swift CodexTestedVersion "$codex_version"; then
        echo "The tested versions could not be written." >&2
        exit 1
    fi
    echo "Recorded as tested: claude $claude_version, codex $codex_version. Run scripts/install.sh to show it in Shuttle's Settings."
fi
echo "OK"
