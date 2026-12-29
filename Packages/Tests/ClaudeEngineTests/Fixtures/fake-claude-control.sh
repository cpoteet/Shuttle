#!/bin/sh
# Stands in for the claude CLI in ClaudeControlTests, ClaudeUndoTests and the initialize tests.
#   FAKE_CONTROL     how each control request is answered: ok, error, silent or exit
#                    (exit still answers initialize, then quits at the next control request;
#                    refuse-settings answers ok, except an error to get_settings)
#   FAKE_FIXTURE     if set: NDJSON file printed to stdout after the first stdin line that is not initialize
#   FAKE_STDIN_LOG   if set: file that receives every stdin line
#   FAKE_USAGE       silent: get_usage is never answered (other controls still follow FAKE_CONTROL)
#                    backwards: the first waits until the second is answered, with 10 and 20 percent
#   FAKE_SILENT      if set: a control subtype that is never answered
#   FAKE_REPLIES     if set: folder with a file per control subtype; the nth such request (in ok mode) is answered
#                    with the file's nth line as its response, or as above once the file has no line n
initialize_reply='{"models":[{"value":"default","resolvedModel":"claude-opus-5-5","displayName":"Default (recommended)","description":"Opus 5.5","supportedEffortLevels":["low","high"],"supportsFastMode":true},{"value":"opus","resolvedModel":"claude-opus-5-5","displayName":"Opus 5.5","description":"For complex work","supportedEffortLevels":["low","high"],"supportsFastMode":true},{"value":"claude-opus-4-8","resolvedModel":"claude-opus-4-8","displayName":"Opus 4.8","description":"Older","supportedEffortLevels":["low"],"supportsFastMode":null,"overflow":true}],"commands":[{"name":"compact","description":"Free up context","argumentHint":"<instructions>"}],"fast_mode_state":"off","fast_mode_disabled_reason":"sdk_opt_in_required"}'
first=1
while IFS= read -r line; do
    if [ -n "$FAKE_STDIN_LOG" ]; then
        printf '%s\n' "$line" >> "$FAKE_STDIN_LOG"
    fi
    case "$line" in
        *'"subtype":"initialize"'*) is_initialize=1 ;;
        *) is_initialize=0 ;;
    esac
    if [ "$first" = 1 ] && [ "$is_initialize" = 0 ]; then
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
    mode="$FAKE_CONTROL"
    if [ "$subtype" = get_usage ] && [ "$FAKE_USAGE" = silent ]; then
        continue
    fi
    if [ "$subtype" = get_usage ] && [ "$FAKE_USAGE" = backwards ]; then
        if [ -z "$held" ]; then held="$id"; continue; fi
        for answer in "$id:20" "$held:10"; do
            printf '%s\n' "{\"type\":\"control_response\",\"response\":{\"subtype\":\"success\",\"request_id\":\"${answer%:*}\",\"response\":{\"rate_limits\":{\"limits\":[{\"kind\":\"session\",\"percent\":${answer##*:}}]}}}}"
        done
        FAKE_USAGE=silent
        continue
    fi
    if [ -n "$FAKE_SILENT" ] && [ "$subtype" = "$FAKE_SILENT" ]; then
        continue
    fi
    if [ "$is_initialize" = 1 ] && [ "$mode" = exit ]; then
        mode=ok
    fi
    if [ "$mode" = refuse-settings ]; then
        if [ "$subtype" = get_settings ]; then mode=error; else mode=ok; fi
    fi
    replayed=
    if [ "$mode" = ok ] && [ -n "$FAKE_REPLIES" ] && [ -f "$FAKE_REPLIES/$subtype" ]; then
        count=$(( $(cat "$FAKE_REPLIES/$subtype.count" 2>/dev/null || echo 0) + 1 ))
        printf '%s\n' "$count" > "$FAKE_REPLIES/$subtype.count"
        replayed=$(sed -n "${count}p" "$FAKE_REPLIES/$subtype")
    fi
    case "$mode" in
        ok)
            case "$subtype" in
                initialize) payload="$initialize_reply" ;;
                set_model) payload='{"model":"claude-sonnet-5-5"}' ;;
                set_permission_mode) payload='{"mode":"default"}' ;;
                get_usage) payload='{"subscription_type":"pro","rate_limits":{"limits":[{"kind":"session","percent":10,"percent_precise":10.5,"severity":"normal","resets_at":"2026-12-20T17:40:00Z"}]},"behaviors":{"advice":"fake-behaviors-text"}}' ;;
                apply_flag_settings) payload='' ;;
                rewind_files)
                    case "$line" in
                        *'"dry_run":true'*)
                            payload='{"canRewind":true,"filesChanged":["/tmp/a.txt"],"insertions":1,"deletions":1}' ;;
                        *) payload='{"canRewind":true,"skippedLinks":0}' ;;
                    esac
                    ;;
                *) payload='{}' ;;
            esac
            if [ -n "$replayed" ]; then
                payload="$replayed"
            fi
            if [ -n "$payload" ]; then
                printf '%s\n' "{\"type\":\"control_response\",\"response\":{\"subtype\":\"success\",\"request_id\":\"$id\",\"response\":$payload}}"
            else
                printf '%s\n' "{\"type\":\"control_response\",\"response\":{\"subtype\":\"success\",\"request_id\":\"$id\"}}"
            fi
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
