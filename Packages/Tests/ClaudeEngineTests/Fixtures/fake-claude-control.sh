#!/bin/sh
# Stands in for the claude CLI in ClaudeControlTests and ClaudeUndoTests.
#   FAKE_CONTROL     how each control request is answered: ok, error, silent or exit
#   FAKE_FIXTURE     if set: NDJSON file printed to stdout after the first stdin line
#   FAKE_STDIN_LOG   if set: file that receives every stdin line
first=1
while IFS= read -r line; do
    if [ -n "$FAKE_STDIN_LOG" ]; then
        printf '%s\n' "$line" >> "$FAKE_STDIN_LOG"
    fi
    if [ "$first" = 1 ]; then
        first=0
        if [ -n "$FAKE_FIXTURE" ]; then
            sed -n p "$FAKE_FIXTURE"
        fi
    fi
    case "$line" in
        *'"control_request"'*) ;;
        *) continue ;;
    esac
    id=$(printf '%s\n' "$line" | sed -n 's/.*"request_id":"\([^"]*\)".*/\1/p')
    subtype=$(printf '%s\n' "$line" | sed -n 's/.*"subtype":"\([^"]*\)".*/\1/p')
    case "$FAKE_CONTROL" in
        ok)
            case "$subtype" in
                set_model) payload='{"model":"claude-sonnet-5-5"}' ;;
                set_permission_mode) payload='{"mode":"default"}' ;;
                rewind_files)
                    case "$line" in
                        *'"dry_run":true'*)
                            payload='{"canRewind":true,"filesChanged":["/tmp/a.txt"],"insertions":1,"deletions":1}' ;;
                        *) payload='{"canRewind":true,"skippedLinks":0}' ;;
                    esac
                    ;;
                *) payload='{}' ;;
            esac
            printf '%s\n' "{\"type\":\"control_response\",\"response\":{\"subtype\":\"success\",\"request_id\":\"$id\",\"response\":$payload}}"
            ;;
        error)
            printf '%s\n' "{\"type\":\"control_response\",\"response\":{\"subtype\":\"error\",\"request_id\":\"$id\",\"error\":\"Unsupported control request subtype: $subtype\"}}"
            ;;
        exit)
            exit 0
            ;;
    esac
done
exit 0
