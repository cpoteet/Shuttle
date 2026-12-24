#!/bin/sh
# Stands in for the claude CLI in ClaudeLiveSessionTests.
#   FAKE_FIXTURE     NDJSON file printed to stdout after the first stdin line that is not initialize
#   FAKE_EXIT        exit code once stdin closes (default 0)
#   FAKE_STDERR      if set: print it to stderr and exit 1 before reading stdin
#   FAKE_STDIN_LOG   if set: file that receives the first stdin line that is not initialize
#   FAKE_HOME_LOG    if set: file that receives $HOME (shows which environment won)
#   FAKE_ENV_LOG     if set: file that receives the CLI feature variables Shuttle sets
echo "$@" >&2
if [ -n "$FAKE_HOME_LOG" ]; then
    printf '%s\n' "$HOME" > "$FAKE_HOME_LOG"
fi
if [ -n "$FAKE_ENV_LOG" ]; then
    printf '%s\n' "checkpointing=$CLAUDE_CODE_ENABLE_SDK_FILE_CHECKPOINTING" "todos=$CLAUDE_CODE_ENABLE_TODO_TOOLS" "changes=$CLAUDE_CODE_BASH_EDIT_DIFF" > "$FAKE_ENV_LOG"
fi
if [ -n "$FAKE_STDERR" ]; then
    echo "$FAKE_STDERR" >&2
    exit 1
fi
while IFS= read -r line; do
    case "$line" in
        *'"subtype":"initialize"'*) continue ;;
    esac
    break
done
if [ -n "$FAKE_STDIN_LOG" ]; then
    printf '%s\n' "$line" > "$FAKE_STDIN_LOG"
fi
cat "$FAKE_FIXTURE"
cat > /dev/null
exit "${FAKE_EXIT:-0}"
