# Spike: the Claude Code control channel (Task 6)

CLI: `claude` 2.1.352 at `/opt/homebrew/bin/claude`. Date: 2026-12-19. Every verdict below comes from a real run of
`claude -p --input-format stream-json --output-format stream-json --verbose --model haiku` (Opus only where noted),
driven over stdin/stdout by a throwaway Python harness, in a fresh scratch folder under `.superpowers/spikes/runs/`,
with every `CLAUDE*`, `ANTHROPIC*` and `MCP_*` variable unset. Chris's user settings, plugins and hooks were loaded as
they would be for a Finder launch.

Fixtures are in `Packages/Tests/ClaudeEngineTests/Fixtures/`. Each `claude-*.ndjson` is the CLI's stdout only, so
`fake-claude.sh` can replay it. Where Shuttle wrote control messages, a matching `*.sent.ndjson` holds the lines the
host wrote to stdin, in order. Scrubbing: home paths are `/Users/me`; `hook_*` and `commands_changed` lines are dropped;
`init` keeps only `type, subtype, session_id, uuid, model, cwd, permissionMode, claude_code_version, fast_mode_state,
written_at`. The `initialize`, `get_settings`, `get_context_usage` and `mcp_status` responses, and the `/context`
text, are trimmed to the fields named in each section, because they list the account, the org id and Chris's
skills, agents, hooks and MCP servers.

## Summary

| # | Question | Verdict | One-line answer |
|---|----------|---------|-----------------|
| Q1 | Permission prompts to the host | **works** | Needs `--permission-prompt-tool stdio`. With `--permission-prompts host` alone, every prompt is denied automatically. |
| Q2 | Host-to-CLI control | **works (rewind partly)** | interrupt, set_model, set_permission_mode, effort through `apply_flag_settings`, stop_task and rewind_files all work over stdin. Rewind needs an env var and does not restore a file that only Bash created; a Bash edit to an already-checkpointed file is untested. |
| Q3 | User message sent mid-turn | **works** | It queues. During a tool call it joins the current turn at the next tool result (one `result`). During a reply with no tools it runs as the next turn (two `result`s). |
| Q4 | Subagent, failed and stopped task events | **works, with two traps** | `local_agent` tasks, `failed`, and `killed`/`stopped` are all captured. Foreground subagents are never in `background_tasks_changed`, and subagent lines come through the main stream. |
| Q5 | `--permission-mode auto` with no terminal | **works** | It runs. A prompt goes to the host as `can_use_tool` if the stdio prompt tool is set. Without it, the prompt is denied with a `permission_denied` event. |
| Q6 | `/context` and models from the live process | **works** | `get_context_usage` returns the full breakdown. The `initialize` response lists models with their effort levels. |
| Q7 | Computer use under `-p` | **doesn't (unknown past a persistent change)** | No computer-use tools under `-p`. `claude --computer-use-mcp` loads through `--mcp-config`, but every call answers "not wired to a session". |
| Q8 | Claude's own task checklist | **partly** | The tools are `TaskCreate`/`TaskUpdate`/`TaskGet`/`TaskList`, only with `CLAUDE_CODE_ENABLE_TODO_TOOLS=1`. Haiku and Opus did not use them unprompted on a five-step job. |
| Q9 | Error result shape | **works** | Captured for a bad model, max turns, max budget and an interrupt. A bad model gives `subtype:"success"` with `is_error:true`. |
| Q10 | Plan 2 captures | **works** | Plan approval reports the new mode (`default`) in a `status` line. An interrupt ends a foreground command's row with `task_notification` `stopped` and the command with `command_lifecycle` `cancelled`. `set_model` mid-turn does not break the turn. The Write prompts captured offered no `addRules`. |
| Q11 | Plan 3 captures | **works** | A Bash edit to an already-checkpointed file is restored; files only Bash touched are not. Rewind to a message also reverts every later reply, survives `--resume`, and leaves the conversation alone. `--thinking-display summarized` streams thinking text. History files keep Shuttle's uuid on user lines. |
| Q12 | Plan 4 captures | **works (fast mode blocked on this account)** | Image, PDF and text-document blocks work in user lines, and `@/path` expands. Controls work before the first message. Slash commands run under `-p`, some only as "isn't available". Fast mode and extra folders go through `apply_flag_settings`. Plan approval can switch straight into a mode. Free-text answers and MCP session rules work. |
| Q13 | Plan 5 captures | **works (some gaps)** | `get_task_output` reads a running command's output, `task_progress.description` is a subagent's activity line, and `stop_task` stops foreground work too. History rebuilds tokens exactly (once per `message.id`) and the checklist from tool results; Active is approximate. A subagent's checklist changes carry no result. `get_usage` gives plan limits before the first message; `rate_limit_event` comes once per process. |

### Step 1: candidate control messages in the binary

`LC_ALL=C grep -aoE '"?(can_use_tool|set_permission_mode|set_model|interrupt|stop_task|rewind_files|rewindFiles|control_request|control_response|set_max_thinking_tokens)"?' "$(readlink -f "$(command -v claude)")" | sort | uniq -c`

```
   1 "control_response"
   1 "interrupt
   1 "interrupt"
   1 "set_model"
  26 can_use_tool
  42 control_request
  46 control_response
 367 interrupt
   4 rewindFiles
   4 rewind_files
  12 set_max_thinking_tokens
  31 set_model
  12 set_permission_mode
   5 stop_task
```

The same string table also names `initialize`, `get_context_usage`, `get_settings`, `apply_flag_settings`,
`update_settings`, `mcp_status`, `background_tasks`, `get_task_output`, `cancel_async_message`, `set_task_model`,
`rename_session` and `reload_plugins`. Only the ones in the sections below were run. An unknown subtype is refused
cleanly:

```
>> {"type":"control_request","request_id":"bogus1","request":{"subtype":"no_such_subtype"}}
<< {"type":"control_response","response":{"subtype":"error","request_id":"bogus1","error":"Unsupported control request subtype: no_such_subtype","error_code":"unsupported_request"}}
```

### The envelope (applies to every section)

- **Host to CLI:** `{"type":"control_request","request_id":"<any string>","request":{"subtype":"…",…}}`. The answer is
  `{"type":"control_response","response":{"subtype":"success"|"error","request_id":"…","response":{…}|"error":"…"}}`.
- **CLI to host:** the same `control_request` shape, with a CLI-made `request_id`. The host answers with
  `{"type":"control_response","response":{"subtype":"success","request_id":"<theirs>","response":{…}}}`.
- **CLI withdraws a request:** `{"type":"control_cancel_request","request_id":"…"}`.
- **No handshake needed:** sending `initialize` first is optional. Prompts and events arrived in a run that never
  sent it (`q1-no-initialize`). Its response is still useful: models, `current_permission_mode` and `fast_mode_state`.
- **Optional `uuid` on user lines:** when a user line carries `"uuid"`, the CLI uses it as the message id. Rewind
  needs that id, and the CLI emits
  `{"type":"command_lifecycle","command_uuid":"<that uuid>","state":"queued"|"started"|"completed"|"cancelled",…}`
  for it. Lines without `uuid` get no `command_lifecycle`.

---

## Q1. Permission prompts to the host

**Verdict: works**, but only with `--permission-prompt-tool stdio` (the flag is not listed in `--help`).
`--permission-prompts host` is the default. On its own, or passed explicitly (`q1-host-explicit`), it sends no
`can_use_tool`: each prompt is denied at once with a `permission_denied` event, and Claude is told it needs approval.

Without the prompt tool (`--permission-mode manual`):
```
<< {"type":"system","subtype":"permission_denied","tool_name":"Bash","tool_use_id":"toolu_014F…","message":"touch in '/Users/me/…/one.txt' needs approval. …","uuid":"…","session_id":"…"}
<< {"type":"user","message":{"content":[{"type":"tool_result","content":"touch in '…' needs approval. …","is_error":true,…}]}}
```

With `--permission-prompt-tool stdio`, the prompt:
```
<< {"type":"control_request","request_id":"f2f1602f-…","request":{"subtype":"can_use_tool","tool_name":"Bash","display_name":"Bash",
    "input":{"command":"touch one.txt","description":"Create empty file one.txt in current directory"},
    "description":"Create empty file one.txt in current directory",
    "permission_suggestions":[
      {"type":"addRules","rules":[{"toolName":"Bash","ruleContent":"touch one.txt"}],"behavior":"allow","destination":"localSettings"},
      {"type":"addDirectories","directories":["/Users/me/…/q1-stdio"],"destination":"session"},
      {"type":"setMode","mode":"acceptEdits","destination":"session"}],
    "blocked_path":"/Users/me/…/q1-stdio/one.txt","tool_use_id":"toolu_0179…"}}
```
Allow:
```
>> {"type":"control_response","response":{"subtype":"success","request_id":"f2f1602f-…","response":{"behavior":"allow","updatedInput":{"command":"touch one.txt","description":"…"}}}}
```
Deny. The message becomes the tool result Claude reads:
```
>> {"type":"control_response","response":{"subtype":"success","request_id":"2b978876-…","response":{"behavior":"deny","message":"No to this one."}}}
<< {"type":"user","message":{"content":[{"type":"tool_result","content":"No to this one.","is_error":true,"tool_use_id":"toolu_01Gn…"}]},
    "tool_result_meta":[{"id":"toolu_01Gn…","non_execution_kind":"permission-rule","permission_decision":{"decision":"reject","source":"user_reject"}}]}
```
Allow for the session. The host rewrote the suggested rule to `destination:"session"`:
```
>> {"type":"control_response","response":{"subtype":"success","request_id":"a59e620e-…","response":{"behavior":"allow","updatedInput":{…},
    "updatedPermissions":[{"type":"addRules","rules":[{"toolName":"Bash","ruleContent":"touch three.txt"}],"behavior":"allow","destination":"session"}]}}}
```
The same command in the next turn ran with no prompt. A different command (`touch four.txt`) still prompted, and no
settings file was written.

**Trap, seen for real:** echoing `permission_suggestions` back verbatim applies all of them. The first try did that.
The `localSettings` rule went to `.claude/settings.local.json` at the **git root** (the Shuttle repo, not the scratch
cwd), and the `setMode` suggestion switched the session to `acceptEdits` (a `{"type":"system","subtype":"status",
"permissionMode":"acceptEdits"}` line followed). That file was removed straight after. It is not in any fixture.

Other details:
- `AskUserQuestion`, `EnterPlanMode` and `ExitPlanMode` are only in the `init` tool list when the stdio prompt tool is
  set. `AskUserQuestion` arrives as `can_use_tool` with `"requires_user_interaction":true`. The host answers by
  allowing with the answers added to the input, and Claude reads them back (fixture `claude-ask-user-question.ndjson`):
  ```
  >> {"type":"control_response","response":{"subtype":"success","request_id":"81b6dbfe-…","response":{"behavior":"allow",
      "updatedInput":{"questions":[{"question":"Which color?",…}],"answers":{"Which color?":"Red"}}}}}
  << tool_result: "Your questions have been answered: \"Which color?\"=\"Red\". …"
  ```
- Plan approval comes the same way (`claude-plan-mode-exit.ndjson`, launched with `--permission-mode plan`). Claude
  writes its plan to a file under `~/.claude/plans/`, loads `ExitPlanMode` with `ToolSearch`, then calls it. The host
  gets:
  ```
  << {"type":"control_request","request_id":"d1afdd05-…","request":{"subtype":"can_use_tool","tool_name":"ExitPlanMode",
      "input":{"plan":"1. Create `hello.txt` …","planFilePath":"/Users/me/.claude/plans/plan-….md"},
      "tool_use_id":"toolu_01Vv…","auto_mode_offered":true,"requires_user_interaction":true}}
  ```
  A deny (`"message":"Keep planning; do not start yet."`) kept the session in plan mode. Approving it, and which mode
  follows an approval, were not tried.
- MCP tool prompts also carry `"mcp_server":{"name":…,"source":…}` and `"server_policy_ask_only":true` (Q7 fixture).
- An interrupt while a prompt is waiting withdraws it:
  `<< {"type":"control_cancel_request","request_id":"60ba36db-…"}`. A late answer to it is ignored, and the file was
  not created (`claude-interrupt-pending-prompt.ndjson`).
- `result.permission_denials` lists every denied call of the turn.

Fixtures: `claude-permission-prompts-stdio.ndjson` (+`.sent`), `claude-permission-prompts-no-tool.ndjson` (+`.sent`),
`claude-ask-user-question.ndjson`, `claude-interrupt-pending-prompt.ndjson` (+`.sent`), `claude-plan-mode-exit.ndjson`
(+`.sent`).

**Consequence for Plans 2–7:** permissions use host prompts over stdin/stdout. Launch with
`--permission-prompt-tool stdio`, and don't port Clarc's HTTP hook server. Never pass `permission_suggestions` through
unchanged. "Always allow" means sending the rule with `destination:"session"`. Questions (`AskUserQuestion`) and
plan approval come through the same channel, and a `control_cancel_request` must dismiss the card.

---

## Q2. Host-to-CLI control

**Verdict: works for all six. Rewind works partly.** Every request below was sent mid-session on one live process
(`claude-control-mode-model-effort-interrupt.ndjson` + `.sent`, unless noted).

| Control | Sent | Received | Verdict |
|---|---|---|---|
| Permission mode | `{"subtype":"set_permission_mode","mode":"acceptEdits"}` | `{"mode":"acceptEdits"}`, plus `{"type":"system","subtype":"status","permissionMode":"acceptEdits",…}` | works |
| | `mode:"plan"`, `mode:"auto"`, `mode:"default"` | `{"mode":"plan"}`, `{"mode":"auto"}`, `{"mode":"default"}` | works |
| | `mode:"manual"` (the CLI flag's name) | `{"mode":"default"}`: the control channel calls it `default` | works |
| | `mode:"bypassPermissions"` | error `"Cannot set permission mode to bypassPermissions because the session was not launched with --dangerously-skip-permissions"`, `error_code:"bypass_not_launched"` | refused |
| | `mode:"no_such_mode"` | error `"…must be one of acceptEdits, auto, bypassPermissions, default, dontAsk, plan"`, `invalid_mode` | refused |
| Model | `{"subtype":"set_model","model":"sonnet"}` | `{"model":"claude-sonnet-5-5"}`. The next turn's `assistant.message.model` and `result.modelUsage` were Sonnet. | works |
| Effort | `{"subtype":"set_effort",…}` | `Unsupported control request subtype: set_effort` | no such message |
| | `{"subtype":"apply_flag_settings","settings":{"effortLevel":"low"}}` | success, no payload. `get_settings` then reports `effective.effortLevel:"low"` and `applied.effort:"low"`. | works (checked through `get_settings` only, not in the API request) |
| Thinking budget | `{"subtype":"set_max_thinking_tokens","max_thinking_tokens":1024}` | success, no payload | accepted; effect not measured |
| Interrupt (foreground `sleep 30`) | `{"subtype":"interrupt"}` | `{"still_queued":[]}`. Then a tool_result "…this call was stopped while running…", a user text `[Request interrupted by user for tool use]`, and `result` `subtype:"error_during_execution"`, `is_error:true`, `terminal_reason:"aborted_tools"`, no `result` text. The process stays alive and the next turn worked. | works |
| Interrupt while idle | `{"subtype":"interrupt"}` | `{"still_queued":[]}` | harmless |
| Stop a background command | `{"subtype":"stop_task","task_id":"bur4x3daf"}` | `task_updated` `{"status":"killed"}`, then `task_notification` `{"status":"stopped","output_file":…}`, then `background_tasks_changed` `[]`, then the response `{}`. No follow-up turn within 90 s. | works (`claude-stop-task-bash.ndjson`) |
| Stop a background subagent | `{"subtype":"stop_task","task_id":"aca3388c6a9bec956"}` | the agent's `task_updated` `killed`, then `task_notification` `stopped`, then `[]`. The nested Bash task gets `task_notification` `stopped`. The CLI **then starts a follow-up turn** that tells the user the agent was stopped. | works (`claude-stop-task-agent.ndjson`) |
| Stop an unknown id | `{"subtype":"stop_task","task_id":"nope123"}` | success `{}`, not an error | silent |
| Rewind files | see below | | works, partly |

**Rewind.** File checkpointing is off under `-p` unless the env var `CLAUDE_CODE_ENABLE_SDK_FILE_CHECKPOINTING=1` is
set at launch. `--settings '{"fileCheckpointingEnabled":true}'` did not turn it on. The Claude desktop app's own
environment sets that variable. The id is the `uuid` the host put on the user line (with `--replay-user-messages`
the echo carried the same uuid). Turn 1 wrote `notes.txt` = `v1`. Turn 2 edited it to `v2` and wrote `extra.txt`.
```
>> {"subtype":"rewind_files","user_message_id":"<turn-2 uuid>","dry_run":true}
<< {"canRewind":true,"filesChanged":["/Users/me/…/notes.txt","/Users/me/…/extra.txt"],"insertions":1,"deletions":2}
>> {"subtype":"rewind_files","user_message_id":"<turn-2 uuid>"}
<< {"canRewind":true,"skippedLinks":0}            → notes.txt is v1 again, extra.txt is deleted
>> {"subtype":"rewind_files","user_message_id":"<unknown uuid>"}
<< error "No file checkpoint found for this message."
```
Without the env var: dry run → `{"canRewind":false,"error":"File rewinding is not enabled."}`, real → error with the
same text. The gap: `claude-rewind-files-bash-change.ndjson` asked turn 2 to run `printf v2 > notes.txt && printf x >
bashmade.txt` with Bash, but that is not what ran. The owner's PreToolUse hook refused the combined command (it would
truncate the existing `notes.txt`). Claude then created `bashmade.txt` with Bash (`printf x > bashmade.txt`) and wrote
`notes.txt` = `v2` with the Write tool. The dry run listed only `notes.txt`, and the rewind restored `notes.txt` and
left `bashmade.txt` in place. So this shows that **a file that only Bash created is not restored**. Whether **a Bash
edit to a file that is already checkpointed** is restored is **untested**: no Bash command edited `notes.txt`. Plan 3
must capture this again with hooks off before it designs Undo. `rewind_files` acts on files only. Whether it also
changes the conversation was not checked.

Not tested: `set_model` while a turn is running. A mid-session `--add-dir` was not looked for in the binary. One
candidate was captured: permission prompts suggest
`{"type":"addDirectories","directories":[…],"destination":"session"}`. Sending that without a prompt is untested.

Fixtures: `claude-control-mode-model-effort-interrupt.ndjson` (+`.sent`), `claude-interrupt-pending-prompt.ndjson`
(+`.sent`), `claude-stop-task-bash.ndjson` (+`.sent`), `claude-stop-task-agent.ndjson` (+`.sent`),
`claude-rewind-files.ndjson` (+`.sent`), `claude-rewind-files-bash-change.ndjson` (+`.sent`),
`claude-rewind-files-disabled.ndjson` (+`.sent`).

**Consequence for Plans 2–7:** change model, effort (`apply_flag_settings` → `effortLevel`), permission mode and
interrupt in place over stdin, with no restart and no `--resume`. Map Shuttle's "manual" to `default`, and hide
"bypass" unless the process was launched for it. Offer "Stop" on background commands and subagents through
`stop_task`, and don't trust its success reply: wait for the task events. For undo, launch with
`CLAUDE_CODE_ENABLE_SDK_FILE_CHECKPOINTING=1`, put a `uuid` on every user line, and use `rewind_files` (dry run first
for the confirmation text). Keep a Shuttle-side copy only for files that Bash changes, or tell the user Bash changes
are not undone. Before Plan 3 designs Undo, re-capture the Bash case with hooks off, so a Bash edit to an
already-checkpointed file is actually tested.

---

## Q3. A user message written mid-turn

**Verdict: works. It queues and is taken at the next safe point.**
- **During a tool call** (`claude-midturn-message-during-tool.ndjson`): message A started `sleep 8`, and message B
  ("…reply with the word BANANA") was sent while it ran. `command_lifecycle` showed B `queued` at once and `started`
  right after A's tool result. Claude answered both in one reply, `"first\nBANANA"`, under **one** `result`
  (`num_turns:2`). Then both were `completed`.
- **During a reply with no tools** (`claude-midturn-message-during-text.ndjson`): B was `queued`, A finished with its
  own `result`, then B `started` and got its own `result`. That is **two** `result`s, and the second turn opens with
  its own `init`, like any turn.

```
>> {"type":"user","message":{"role":"user","content":"Also, separately, reply with the word BANANA."},"uuid":"2bf1512c-…"}
<< {"type":"command_lifecycle","command_uuid":"2bf1512c-…","state":"queued",…}
…  (A's tool_result)
<< {"type":"command_lifecycle","command_uuid":"2bf1512c-…","state":"started",…}
<< assistant "first\nBANANA"
<< {"type":"command_lifecycle","command_uuid":"2bf1512c-…","state":"completed",…}
<< {"type":"command_lifecycle","command_uuid":"6453a672-…","state":"completed",…}
<< result
```

Fixtures: `claude-midturn-message-during-tool.ndjson` (+`.sent`), `claude-midturn-message-during-text.ndjson`
(+`.sent`).

**Consequence for Plans 2–7:** the message box can write to the live process at any time. Claude engine declares
"accepts input mid-turn: yes". Shuttle can't predict whether a queued message joins the running turn or gets its own
`result`. So send a `uuid` with every message and drive the "queued / sent" state from `command_lifecycle`, not from
counting `result`s. The mapper's `userMessageSent()` must not assume one `result` per message.

---

## Q4. Subagent, failed and stopped task events

**Verdict: works, with two traps that matter for the task panel.**

- **Background subagent** (`claude-background-subagent.ndjson`): `task_type:"local_agent"`, plus `subagent_type`,
  `prompt`, `is_backgrounded:true`, `spawn_depth:1` and `accepts_messages:true`. It is listed in
  `background_tasks_changed`. `task_progress` lines carry
  `{"description":"Running …","usage":{"total_tokens":…,"tool_uses":1,"duration_ms":…},"last_tool_name":"Bash"}`. It
  ends with `task_updated {"status":"completed"}` and a `task_notification` with `"summary":"pong",
  "summary_is_report":true`, `report_message_uuids` and `usage`. The CLI's own follow-up turn comes after it.
- **Nested work inside a subagent** gets its own `task_started` with `owned_by_subagent:true`,
  `parent_task_id:"<agent task id>"`, `is_backgrounded:false` and `task_type:"local_bash"`. It ends with a
  `task_notification` whose `output_file` is `""`, with no `task_updated`, and it never appears in
  `background_tasks_changed`.
- **Failed background command** (`claude-background-bash-failed.ndjson`):
  `task_updated {"status":"failed","end_time":…}`, then
  `task_notification {"status":"failed","summary":"Background command \"…\" failed with exit code 3","output_file":…}`.
  A follow-up turn reports it.
- **Stopped:** the `task_updated` patch says `"killed"` and the `task_notification` says `"stopped"` (see Q2).
- **Subagent lines in the main stream:** yes. The subagent's `assistant` (thinking, tool_use, text) and `user`
  (tool_result) lines arrive in the main stream with `"parent_tool_use_id":"<the Agent tool_use id>"`. In the
  background case they arrive **after** the parent turn's `result` and before the follow-up turn. That happened
  without `--forward-subagent-text`. For a foreground subagent, the run without the flag showed the subagent's
  tool_use and tool_result but not its final text. With the flag, the text came too
  (`claude-foreground-subagent-forwarded-text.ndjson`).
- **Foreground subagents and `background_tasks_changed`:** a foreground (`run_in_background:false`) subagent gets
  `task_started` with `is_backgrounded:false`, `task_progress`, `task_updated` `completed` and `task_notification`.
  It is **never** in `background_tasks_changed`. In `claude-foreground-subagent-with-background-bash.ndjson`, a
  background `sleep 6` ended while the foreground agent (`ab7839a84dfee6b61`) was still running, and the CLI sent
  `background_tasks_changed` with `"tasks":[]`. The agent finished about 12 s later.
- **Long foreground commands** get task events too: an 8-second foreground `sleep` produced `task_started`
  (`is_backgrounded:false`) and `task_notification` (`output_file:""`, no `task_updated`). Instant commands
  (`touch`, `echo`) produced none.

Fixtures: `claude-background-subagent.ndjson`, `claude-foreground-subagent.ndjson`,
`claude-foreground-subagent-forwarded-text.ndjson`, `claude-foreground-subagent-with-background-bash.ndjson`,
`claude-background-bash-failed.ndjson`, `claude-stop-task-bash.ndjson`, `claude-stop-task-agent.ndjson`.

**Consequence for Plans 2–7:** today's reducer ends any running row missing from `background_tasks_changed`, and that
would wrongly end a running foreground subagent. Apply that rule only to rows that were backgrounded
(`is_backgrounded:true`), and let foreground rows end from their own `task_updated`/`task_notification`. The decoder
also needs three changes:
- read `is_backgrounded`, `owned_by_subagent`, `parent_task_id`, `subagent_type` and `task_progress`, and nest or hide
  subagent-owned commands;
- skip `assistant`/`user` lines with a non-null `parent_tool_use_id`. Today's mapper doesn't, so a background
  subagent's lines after `result` would open a fake agent turn in the thread;
- treat a foreground command's `task_started` as tool progress, not a panel row.

---

## Q5. `--permission-mode auto` with no terminal

**Verdict: works.** Auto mode runs under `-p` (`initialize` → `current_permission_mode:"auto"`). Ordinary writes go
through with `permission_decision {"source":"config","reason_type":"mode"}`. Riskier ones also went through, judged by
the classifier: `.claude/settings.json` in the scratch folder, and `rm -rf`/`chmod -R 777` on paths that don't exist
(`reason_type:"classifier"`). No classifier block happened in these runs, so a classifier denial is **unknown**.

A real prompt in auto mode came from an `ask` rule passed for this run only, with
`--settings '{"permissions":{"ask":["Bash(echo askme:*)","Bash(echo askme *)"]}}'`:
- with `--permission-prompt-tool stdio`, it reached the host:
  ```
  << {"type":"control_request","request_id":"d8570420-…","request":{"subtype":"can_use_tool","tool_name":"Bash",…,
      "input":{"command":"echo askme hello",…},"decision_reason_type":"rule","decision_reason_rule_source":"flagSettings",
      "server_policy_ask_only":false,"tool_use_id":"toolu_01Gj…"}}
  ```
- without it, the prompt was denied at once:
  ```
  << {"type":"system","subtype":"permission_denied","tool_name":"Bash","decision_reason_type":"rule",
      "message":"Claude requested permissions to use Bash, but you haven't granted it yet.",…}
  ```
  The turn still ended `success`, with the call in `result.permission_denials`.

Fixtures: `claude-auto-mode-ask-rule-host.ndjson` (+`.sent`), `claude-auto-mode-ask-rule-no-tool.ndjson`.

**Consequence for Plans 2–7:** auto mode is safe to offer in Shuttle. Always launch with
`--permission-prompt-tool stdio`, so that the prompts auto mode still raises (ask rules, questions, plan approval)
reach the approval card instead of being denied silently. Show `permission_denied` events in the thread so a refused
call is visible.

---

## Q6. `/context` and models from the live process

**Verdict: works.**
- `{"subtype":"get_context_usage"}` answers before the first turn and between turns (mid-turn is untested) with the
  structure
  Clarc's popover needs: `categories[] {id,name,tokens,color,kind,isDeferred?}`, `totalTokens`, `maxTokens`,
  `rawMaxTokens`, `percentage`, `model`, `autoCompactThreshold`, `isAutoCompactEnabled`, `messageBreakdown`,
  `apiUsage`. The raw reply also has `gridRows`, `memoryFiles`, `mcpTools`, `agents`, `skills` and `slashCommands`,
  which are removed from the fixture. Example: `totalTokens:32919, maxTokens:1000000, percentage:3` after one turn,
  and `percentage:4` after the next.
- Typing `/context` as a user message also works. It returns a synthetic assistant line (`"model":"<synthetic>"`)
  with a markdown table, a structured `context_usage` object and `local_command_source`, then a `result` with
  `num_turns:0` at no cost.
- Models: the `initialize` response's `models[]` gives `{value, resolvedModel, displayName, description,
  supportsEffort, supportedEffortLevels, supportsAdaptiveThinking, supportsFastMode, supportsAutoMode,
  supportsThinkingOff}`. That is 13 entries for this account: `default`, `opus`, `fable`, `sonnet`, `haiku`, then
  dated ids (`claude-fable-5-1`, `claude-haiku-4-5-20251001`, `claude-sonnet-5`, `claude-opus-5`, `claude-fable-5`,
  `claude-opus-4-8`, `claude-opus-4-7`, `claude-opus-4-6`). There is no separate `get_models`
  (`Unsupported control request subtype: get_models`).

Fixture: `claude-context-usage.ndjson` (+`.sent`). Its `initialize` reply keeps `models`, `current_permission_mode`,
`claude_code_version` and `fast_mode_*`.

**Consequence for Plans 2–7:** the context meter asks the live process with `get_context_usage`. There's no need to
port Clarc's separate `claude -p /context --resume` run. The model picker fills from `initialize.models`, with
`supportedEffortLevels` and `supportsFastMode` per model. The bundled list is only a fallback for before the first
session starts.

---

## Q7. Computer use

**Verdict: doesn't, under `-p`, by any per-run means found. Past that, unknown without a persistent change.**

- **(a) Tools in a `-p` stream-json session:** none. No `computer-use` entry in `init.mcp_servers` or `tools`, in any
  run.
- **(b) A per-run way to turn it on:** the binary has a hidden entry point, `claude --computer-use-mcp`, that serves
  the computer-use MCP server over stdio. Run on its own, it answered `initialize` (`serverInfo:
  {"name":"computer-use","version":"0.3.0"}`) and `tools/list` with 41 tools: `request_access`, `screenshot`,
  `list_apps`, `list_granted_applications`, `app_*` and the rest.
  - Passing it with `--mcp-config` under the name `computer-use` did nothing: the server was dropped silently (absent
    from `mcp_status` and `init`). The name looks reserved.
  - Under another name (`cu-spike`), it loaded under `-p` and all 41 `mcp__cu-spike__*` tools appeared. But every
    call, including the harmless `list_granted_applications`, returned the tool result: "This computer-use server
    instance is not wired to a session. Per-session app permissions are not available on this code path."
  - `ALLOW_ANT_COMPUTER_USE_MCP=1`, which appears in the binary's env list, added nothing to `init` (checked without
    calling any tool).
  - No `--settings` key was tried, because none that turns computer use on was found in `--help` or the binary's
    strings. The docs page was not re-read for this spike. "The docs say" below quotes the addendum.
- **(c) App approval reaching the host:** the MCP tool calls did reach the host as ordinary `can_use_tool` prompts
  (`"mcp_server":{"name":"cu-spike","source":"dynamic"}`, `"server_policy_ask_only":true`). Computer use's own per-app
  approval never happened, because the server refuses before it asks. Nothing was clicked, typed or opened, and no
  screenshot was taken.
- **The persistent change needed to test further (not made):** Chris would run `/mcp` in an interactive terminal
  session, choose `computer-use`, then Enable. The binary's own text says this applies "in all projects", so it is a
  global config change. After that, one would check whether a `-p` stream-json process then lists
  `mcp__computer-use__*`, and whether its app-approval dialog arrives as a control request. The docs say it is not
  available with `-p`, so expect no.

Fixture: `claude-computer-use-mcp-config.ndjson` (+`.sent`). The `mcp_status` reply is cut down to server names and
statuses, because the raw reply includes MCP server configs and their auth headers.

**Consequence for Plans 2–7:** computer use is a gap in v1. Do computer-use testing in the Claude desktop app or an
interactive terminal session. Making it work in Shuttle would mean Shuttle hosting its own computer-use MCP server
(its own plan). The CLI's bundled server can't be borrowed: it refuses calls outside its own session.

---

## Q8. Claude's own task checklist

**Verdict: partly.** The tools exist but are off under `-p` by default.
- **Default:** `init.tools` has `TaskStop`, but no `TaskCreate`/`TaskUpdate`/`TaskList`/`TaskGet`/`TodoWrite`. Told
  "Keep a task list as you go", Haiku wrote a markdown checklist in its reply text and called no tool.
  `CLAUDE_CODE_ENABLE_TASKS=1` changed nothing.
- **With `CLAUDE_CODE_ENABLE_TODO_TOOLS=1`** in the process env (per run, not persistent): `TaskCreate`, `TaskGet`,
  `TaskList` and `TaskUpdate` appear. They are deferred, so Claude first calls `ToolSearch` with
  `select:TaskCreate,TaskUpdate`. Observed shapes (`claude-task-tools.ndjson`):
  ```
  tool_use  TaskCreate {"subject":"Create a.txt containing 1","description":"Write a.txt in the working directory with the content 1","activeForm":"Creating a.txt"}
  result    "Task #1 created successfully: Create a.txt containing 1"
            tool_use_result {"task":{"id":"1","subject":"Create a.txt containing 1","description":"…"}}
  tool_use  TaskUpdate {"taskId":"1","status":"in_progress"}
  result    "Updated task #1 status"
            tool_use_result {"success":true,"taskId":"1","updatedFields":["status"],"statusChange":{"from":"pending","to":"in_progress"}}
  tool_use  TaskUpdate {"taskId":"1","status":"completed"}   → statusChange {"from":"in_progress","to":"completed"}
  ```
  The status values seen were `pending` (implied at creation), `in_progress` and `completed`. That list is what was
  observed, not every value the tool accepts. Ids are strings, `"1"`, `"2"`… per session. No `system` event announces
  task-list changes. The only source is the tool calls and their `tool_use_result`.
- **Unprompted use:** none, on one five-step job ("create a.txt, b.txt, c.txt, write a README, check with ls") with
  the tools enabled. That was one run each for Haiku and Opus. Whether Claude reaches for them on larger jobs is
  unknown.

Fixture: `claude-task-tools.ndjson`.

**Consequence for Plans 2–7:** the Activity panel checklist is possible. Launch with
`CLAUDE_CODE_ENABLE_TODO_TOOLS=1`, decode `TaskCreate` input (`subject`, `description`, `activeForm`) with the id from
its `tool_use_result.task.id`, and apply `TaskUpdate` (`taskId`, `status`, plus any other `updatedFields`) from its
`tool_use_result`. Treat unknown statuses as plain text. Keep these calls out of the thread. Expect an empty panel on
short jobs: Claude didn't use the list unless the user asked. Larger jobs are untested.

---

## Q9. Error result shape

**Verdict: works.** The process stayed alive after each error result below; this was checked by polling it 3 s
later and sending another message.
- Bad model: after `set_model haiku`, the next message succeeded (`claude-error-bad-model.ndjson`).
- Max turns: the next message succeeded.
- Max budget: the next message failed the same way, because the budget counts across the whole session.
- Interrupt: the next turn worked (Q2).

On exit, the code is 1 if the last result was an error.

| Case | `subtype` | `is_error` | `result` | `errors` | `terminal_reason` | other |
|---|---|---|---|---|---|---|
| Unknown model (`--model claude-nonexistent-9-9`) | `success` (sic) | `true` | "There's an issue with the selected model (claude-nonexistent-9-9). It may not exist or you may not have access to it." | null | `api_error` | `api_error_status:404`, stderr `[claude-code:unrecognized_model]` |
| `--max-turns 1` on a two-tool job | `error_max_turns` | `true` | absent | `["Reached maximum number of turns (1)"]` | `max_turns` | `stop_reason:"tool_use"`, `num_turns:2` |
| `--max-budget-usd 0.000001` | `error_max_budget_usd` | `true` | absent | `["Reached maximum budget ($0.000001)"]` | `budget_exhausted` | |
| Interrupt during a tool (Q2) | `error_during_execution` | `true` | absent | `["[ede_diagnostic] result_type=user last_content_type=n/a stop_reason=tool_use"]` | `aborted_tools` | |

Fixtures: `claude-error-bad-model.ndjson` (+`.sent`), `claude-error-max-turns.ndjson`,
`claude-error-max-budget.ndjson`, and the interrupt in `claude-control-mode-model-effort-interrupt.ndjson`.

**Consequence for Plans 2–7:** decide failure by `is_error`, never by `subtype`. For the message, use `result` when it
is a string, else `errors.joined`. Today's decoder reads neither `errors` nor `terminal_reason`. Treat
`terminal_reason:"aborted_tools"` (a user interrupt) as "Stopped", not as an error banner, because the
`ede_diagnostic` text is not for people. An error result ends the turn, not the session.

---

## Q10. Plan 2 captures

Six shapes that Plan 2 depends on and the earlier runs left unseen. Every run: `claude -p --input-format stream-json
--output-format stream-json --verbose --model haiku --permission-prompt-tool stdio` plus the permission mode named,
in `.superpowers/spikes/runs/p2-<name>`, with the env cleaned as above. Every user line carried a lowercase `uuid`.
Prompts were answered only with replies built from `input`; `permission_suggestions` were never sent back. All six
worked on Haiku at the first try, and each fixture's `init.permissionMode` is the launch mode. The only hook lines
(dropped by the scrub) were one `SessionStart` `hook_started`/`hook_response` pair per run. Every tool call ran with
the input Claude asked for; no hook changed a command. Besides the usual scrub, three account-level fields
first seen here are removed: `rate_limit_info.usageScopes` (keyed by an account-scope id),
`rate_limit_info.overageDisabledReason` and `result.credential_expires_at`.

**`command_lifecycle` has a fourth state.** An interrupted command ends with
`{"type":"command_lifecycle","command_uuid":"…","state":"cancelled","idle":true,…}` after the `result`, not
`completed`. Both interrupt captures show it.

**Plan approval** (`claude-plan-mode-approve.ndjson` + `.sent`, `--permission-mode plan`). Claude wrote its plan to
`~/.claude/plans/`, loaded `ExitPlanMode` with `ToolSearch` and called it. The host allowed it with `updatedInput` =
`input`. Right after the allow, before the tool_result, the CLI sent
`{"type":"system","subtype":"status","status":null,"permissionMode":"default",…}`. The tool_result begins "User has
approved your plan. You can now start coding." Claude then went on in the same turn: it called Write for `hello.txt`,
which raised a second `can_use_tool` (`permission_suggestions` only `setMode` `acceptEdits`), because the session was
now in `default` mode. The host allowed that too, so the file exists only because of the second approval. Claude read
the file back, and the turn ended `success`, `terminal_reason:"completed"`, `num_turns:6`. The assistant lines before
the approval report `claude-sonnet-5-5`, like every line in `claude-plan-mode-exit.ndjson`; those after it report
`claude-haiku-5-5`, the launch model.
Seen only for a session launched in plan mode; the mode after approval in a session switched to plan mid-way is
untested.
**Consequence:** a `system/status` line reports the new mode, so Task 6 needs nothing extra. Expect a normal
permission prompt for the first edit after an approved plan, unless the mode allows it.

**Interrupt during a foreground command** (`claude-interrupt-foreground-command.ndjson` + `.sent`,
`--permission-mode auto`). Bash ran `sleep 30 && echo slept` with `run_in_background:false`. After its `task_started`
(`task_id:"bw8uyg7an"`, `is_backgrounded:false`, `task_type:"local_bash"`) the host sent `interrupt`. In order: the
reply `{"still_queued":[]}`; `task_notification` for `bw8uyg7an` with `"status":"stopped"`, `"output_file":""`; the
tool_result ("…this call was stopped while running, not refused before it ran…", `is_error:true`); the user text
`[Request interrupted by user for tool use]`; `result` `subtype:"error_during_execution"`, `is_error:true`, no
`result` text, `errors:["[ede_diagnostic] result_type=user last_content_type=n/a stop_reason=tool_use"]`,
`terminal_reason:"aborted_tools"`; then `command_lifecycle` `cancelled`. No `task_updated` came for the task, and
nothing more arrived in the next 20 s. No `sleep 30` was left running.
**Consequence:** a `task_notification` ends the row, so Task 3 needs only the replay test.

**Interrupt during text** (`claude-interrupt-during-text.ndjson` + `.sent`, `--permission-mode auto`). A 400-word
story with no tools. The first `assistant` line held only a thinking block, and the host sent `interrupt` right after
it. In order: the reply `{"still_queued":[]}`; one partial `assistant` text line ("**The Last Watch**\n\nHalvard had
kept the") carrying a top-level `"aborted":true`; the user text `[Request interrupted by user]`; `result`
`subtype:"error_during_execution"`, `is_error:true`, no `result` text,
`errors:["[ede_diagnostic] result_type=user last_content_type=n/a stop_reason=null"]`, `stop_reason:null`,
`terminal_reason:"aborted_streaming"`; then `command_lifecycle` `cancelled`.
**Consequence:** `terminal_reason` is `aborted_streaming` here and `aborted_tools` during a tool. Task 6 reads a turn
as interrupted when `is_error` is true and either an interrupt was sent during the turn or `terminal_reason` begins
with `aborted`.

**`set_model` mid-turn** (`claude-set-model-mid-turn.ndjson` + `.sent`, `--permission-mode auto`). Claude ran
`sleep 6 && echo done` in the foreground. Right after its `task_started` the host sent
`{"subtype":"set_model","model":"sonnet"}`. The CLI first emitted a replayed user line,
``{"type":"user","message":{"role":"user","content":"<local-command-stdout>Set model to `sonnet (claude-sonnet-5-5)`</local-command-stdout>"},…,"isReplay":true,"local_command_run":{"command":"model","args":"sonnet"}}``,
then the reply `{"model":"claude-sonnet-5-5"}`. The command finished (`task_notification` `completed`, tool_result
`done`), and the turn completed normally: the next assistant line, "ok", reports `claude-sonnet-5-5` (the tool_use
before it was `claude-haiku-5-5`). `result` `success`, `terminal_reason:"completed"`, `num_turns:2`, and
`modelUsage` lists both models. Then `command_lifecycle` `completed`.
**Consequence:** the turn completes, so controls are sent at once. The new model applies from the next API call in
the same turn. The replayed `<local-command-stdout>` user line (also in `claude-control-mode-model-effort-interrupt`
and `claude-error-bad-model`) is not a user message and must not open a turn.

**AskUserQuestion, multi-select** (`claude-ask-user-question-multiselect.ndjson` + `.sent`, `--permission-mode
default`). The `can_use_tool` input was `{"questions":[{"question":"Which colors?","header":"Colors","options":[{"label":"Red",…},{"label":"Blue",…},{"label":"Green",…}],"multiSelect":true}]}`
with `requires_user_interaction:true`. The host allowed with that input plus `"answers":{"Which colors?":"Red, Blue"}`.
Claude read: `Your questions have been answered: "Which colors?"="Red, Blue". You can now continue with these answers
in mind.`, and `tool_use_result.answers` echoed `{"Which colors?":"Red, Blue"}`. Claude replied "You picked **Red**
and **Blue**." Only `", "` was tried. It came back verbatim and Claude read it correctly; that does not show the CLI
requires it.
**Consequence:** Task 6 joins multi-select labels with `", "`.

**Write prompt** (`claude-permission-prompt-write.ndjson` + `.sent`, `--permission-mode default`). The prompt for
Write (`note.txt`) carried `"permission_suggestions":[{"type":"setMode","mode":"acceptEdits","destination":"session"}]`:
one `setMode`, **no `addRules`**. The Write prompt in the plan-approval run had the same single suggestion. The host
denied with `"Not now."`. Claude read the tool_result `"Not now."` (`is_error:true`,
`permission_decision {"decision":"reject","source":"user_reject"}`), no file was written, and the turn ended
`success` with the call in `permission_denials`.
**Consequence:** the Write prompts captured offered no `addRules`, so `canAllowForSession` was false for them.
Task 7's "Allow for session" button follows `canAllowForSession` either way.

Fixtures: `claude-plan-mode-approve.ndjson`, `claude-interrupt-foreground-command.ndjson`,
`claude-interrupt-during-text.ndjson`, `claude-set-model-mid-turn.ndjson`,
`claude-ask-user-question-multiselect.ndjson`, `claude-permission-prompt-write.ndjson`, each with a `.sent.ndjson`.

---

## Q11. Plan 3 captures

Every run: `claude -p --input-format stream-json --output-format stream-json --verbose --model haiku
--permission-prompt-tool stdio --settings '{"disableAllHooks":true}'`, env cleaned as above, scratch folders
`.superpowers/spikes/runs/p3-*`, scripts `p3_*.py`, scrub `p3_scrub.sh`. No hook line appeared in any run.

**Rewind with Bash edits** (`claude-rewind-files-bash-edit.ndjson` + `.sent`, `acceptEdits`,
`CLAUDE_CODE_ENABLE_SDK_FILE_CHECKPOINTING=1`). `pre.txt` = `orig` existed before the session. Turn 1 (u1): Write
`notes.txt` = `v1`. Turn 2 (u2): three Bash calls, `printf v2 > notes.txt`, `printf x > bashmade.txt`,
`printf changed > pre.txt`. Dry run to u2 then: `{"canRewind":true,"filesChanged":[".../notes.txt"],"insertions":1,
"deletions":1}`. Turn 3 (u3): Write `other.txt` = `o1`, Edit `notes.txt` v2 → v3. Dry run to u2 now lists `notes.txt`
and `other.txt`; dry run to u3 lists the same two. Rewind to u3: `notes.txt` = `v2` (the Bash state), `other.txt` gone.
Rewind to u2: `notes.txt` = `v1`. `bashmade.txt` (`x`) and `pre.txt` (`changed`) stayed in every case and were never
listed. A second rewind to u2 succeeded again with `{"canRewind":true,"skippedLinks":0}`. In the next turn Claude said it
last wrote `v3` and that "the latest change notice shows the file now reads `v1`": the conversation is not rewound, and
the CLI tells Claude about the change itself.

**Rewind after `--resume`** (no fixture: its two replies have the shapes above). A session wrote `a.txt` = `v1` (u1),
edited it to `v2` (u2) and closed. A new process with `--resume <id>` and the env var answered a dry run to u2 with
`filesChanged:[a.txt]`, and the rewind restored `v1`. Checkpoints live in `~/.claude/file-history/<session id>/`.

**A reply the CLI starts itself** (`claude-agent-turn-edits.ndjson` + `.sent`). Turn u1 wrote `first.txt` and started a
background `sleep 4`; the CLI's follow-up turn wrote `after.txt`. Every assistant line, the follow-up's included,
carried `user_message_uuid` = u1. In the history file the follow-up's `<task-notification>` user line has its own uuid,
but no `file-history-snapshot` names it. After `--resume`, a dry run to that uuid answered `{"canRewind":false,
"error":"No file checkpoint found for this message."}`; a dry run to u1 listed `first.txt` and `after.txt`. So a
follow-up's edits come back only by rewinding to the user message before it, which also reverts that reply.

**Write over an existing file** (seen in real history files, not captured here): `toolUseResult` is
`{"type":"update","filePath":…,"content":…,"structuredPatch":[…],"originalFile":…,"userModified":false}`.

**Thinking on Opus:** `--thinking-display summarized` with `--model opus` also streamed non-empty thinking deltas and a
readable thinking block (`p3-opus-thinking`, not kept as a fixture).

**History file** (`claude-history-session.jsonl`, the CLI's own `~/.claude/projects/<dir>/<id>.jsonl`, trimmed to the
line types and keys the reader uses; the compaction summary and `/context` output are cut). The session: Write, then
Read + Edit + Bash, `/context`, a background Bash whose follow-up turn the CLI started, `/compact`, one more turn, and
`rename_session`. What the file holds:
- A typed message is a `user` line with string `content`, the host's `uuid`, and `turnOrigin:"sdk"`. The CLI's own
  follow-up is a `user` line whose content starts `<task-notification>` and `turnOrigin:"task_notification"`.
- Assistant lines carry one content block each (`thinking`, `text`, `tool_use`); thinking lines have
  `thinkingDurationMs`. Tool results are `user` lines with a `tool_result` block and `toolUseResult` (Edit:
  `structuredPatch`, `originalFile`; Write create: `type:"create"`, `content`, empty `structuredPatch`).
- A slash command is an `isMeta` `<local-command-caveat>` line, a `<command-name>/context</command-name>…` line, then
  either a `system` `local_command` line (`/context`) or a `<local-command-stdout>` user line (`/compact`).
- Compaction: `system` `compact_boundary` ("Conversation compacted"), then a `user` line with `isCompactSummary` and
  `isVisibleInTranscriptOnly`, whose text begins "This session is being continued from a previous conversation".
- `rename_session` (`{"subtype":"rename_session","title":"…"}`) answered success and appended
  `{"type":"custom-title","customTitle":"…","sessionId":"…"}`.
- Most lines are bookkeeping (`attachment`, `api-request*`, `queue-operation`, `file-history-*`, `cost-state`, …).
  No line records a turn's duration; turns have `timestamp`s.
- The session folder sits beside the file: `<dir>/<id>/` (subagent transcripts go in `<id>/subagents/`).
- Folder names: `/`, `.` and spaces become `-`, and at least one real folder has a suffix
  (`-Users-…-Reviews.21f3b6ac3fe59f3c`), so a folder's history directory must be confirmed by the `cwd` its lines
  record, not by the name alone.

**Partial messages** (`claude-partial-messages.ndjson` and `claude-partial-messages-thinking.ndjson`, each + `.sent`,
`--include-partial-messages`, `--effort high`). Each API message streams as `stream_event` lines
(`{"type":"stream_event","event":{…},"parent_tool_use_id":null,…}`): `message_start` (with `message.id`),
`content_block_start` (`index`, `content_block.type` `thinking`/`text`/`tool_use` with `id` and `name`),
`content_block_delta` (`text_delta.text`, `thinking_delta.thinking`, `input_json_delta.partial_json`,
`signature_delta`), `content_block_stop`, `message_delta`, `message_stop`. The full `assistant` line for a block
arrives after its deltas and before its `content_block_stop`, with the same `message.id`; it carries no block index.
By default (`thinking_display:"updates"`) thinking deltas are empty and only `system` `thinking_tokens` estimates
arrive. With `--thinking-display summarized` the deltas and the final thinking block hold readable summarized thinking,
and the assistant line has `thinking_duration_ms`.

**Consequence for Plans 3–7:** Undo uses `rewind_files` to the uuid of the user message that opened the reply, with a
dry run first. It works for live and resumed sessions. Files changed by Edit/Write, and Bash changes to those same
files, come back; a file only a command created or changed does not, so the card says so when the reply ran commands.
Undoing a reply also reverts every later reply, and the dry run's file list shows which files that touches. A reply
the CLI started itself has no checkpoint of its own; its edits can only be undone together with the user's reply before it. Launch with `--include-partial-messages --thinking-display
summarized`. The history reader skips meta lines, command caveats, compaction summaries and task notifications as user
messages, shows a slash command as its name, and reads titles from `custom-title`.

---

## Q12. Plan 4 captures

Every run used Shuttle's own launch (`ClaudeArguments.swift`): `claude -p --input-format stream-json --output-format
stream-json --verbose --include-partial-messages --thinking-display summarized --permission-prompt-tool stdio
--session-id <uuid> --permission-mode <mode> --model haiku`, plus `--settings '{"disableAllHooks":true}'` as in Q11, with
`CLAUDE_CODE_ENABLE_SDK_FILE_CHECKPOINTING=1` and `CLAUDE_CODE_ENABLE_TODO_TOOLS=1`, and the env cleaned as above. Opus
was used for one fast-mode turn and Sonnet once through `set_model`. Scratch folders are `.superpowers/spikes/runs/p4-*`,
scripts `p4_*.py`, and `p4_scrub.py` builds the fixtures. Prompts were answered only with replies built from `input`;
`permission_suggestions` were never sent back as given, and no settings file appeared at the repo root.
`~/.claude/settings.json` kept its modification time through `/model sonnet`, `/config` and `/fast`. History files were
read from `~/.claude/projects/<dir>/<session id>.jsonl` and only read.

Besides the usual scrub, the fixtures drop `rate_limit_info.usageScopes`, `overageDisabledReason` and
`credential_expires_at` (as in Q10), cut the compaction summary, and keep only the `spike-ping` row of `mcp_status`.
Where a reply or thinking block restated the owner's private instructions (CLAUDE.md, "What changed", commit rules), its
text and its deltas were replaced with `Done.` or `I'm working out the reply.`; the deltas still add up to the final
block. Plan text and tool inputs are kept as written. As in every fixture, the `init` lines keep only the scrub's
`INIT_KEYS`, so `slash_commands`, `skills`, `additional_directories` and the rest are not in them.

### 1. Images and files in user messages

**Verdict: works.** A stream-json user line takes the same content blocks as the Messages API. Every case got the
right answer (`claude-user-attachments.ndjson` + `.sent`):

| Sent | Claude's reply |
|---|---|
| `[{"type":"text","text":"What color is the square? One word."},{"type":"image","source":{"type":"base64","media_type":"image/png","data":"iVBORw0…"}}]` (64×64 red PNG) | `Red` |
| the same with `"media_type":"image/jpeg"` (green, made with `sips`) | `Green` |
| `"Look at /Users/me/…/blue.png and tell me what color the square is. One word."` | called `Read` (no prompt inside cwd), then `Blue` |
| `"@/Users/me/…/note.txt What is the secret word in that file? One word."` | `PINEAPPLE`, with no tool call |
| `"@/Users/me/…/blue.png What color is this square? One word."` | `Blue`, with no tool call |
| `"@/Users/me/…/p4-at-outside-B/note.txt …"`, a file **outside** cwd, mode `default` (`p4-at-outside`) | `WALNUT`, with no tool call and **no prompt**; the history has the same `attachment` line |
| `{"type":"document","source":{"type":"base64","media_type":"application/pdf","data":…}}` | read the rendered page (it said "MANG…", because the test PDF's line ran off the page) |
| `{"type":"document","source":{"type":"text","media_type":"text/plain","data":"The secret word is KIWI."},"title":"note2.txt"}` | `KIWI` |

Live, none of this adds a line: the CLI does not echo the user line, and an `@` mention is expanded silently. A `Read`
of an image returns an image block in the tool_result and
`tool_use_result {"type":"image","file":{"base64":…,"type":"image/png","originalSize":133,"dimensions":{"originalWidth":64,"originalHeight":64,"displayWidth":64,"displayHeight":64}}}`.

**Size and bad data** (`p4-image-large`, `p4-image-limits`, no fixture). Noise PNGs of 3.0 MB, 6.3 MB and 25 MB (a
34 MB stdin line) all went through, with no error and no size limit hit. The CLI re-encodes a large image before the
API call: the history kept each as a ~660 KB base64 `image/jpeg`, and the 25 MB one's meta line says
`original 2900x2900, displayed at 1932x1932. Multiply coordinates by 1.50 to map to original image.` A block whose data
is not an image is not an error either. The CLI swaps it for a text block and the turn succeeds:
`[Image could not be processed: Unable to resize image — image processing is unavailable and dimensions could not be read from the file header. Please convert the image to PNG, JPEG, GIF, or WebP.]`

**History** (`claude-history-image.jsonl`, trimmed; the 25 MB image's data is swapped for the 64×64 JPEG):
- An image block stays in the user line **with its full base64** (re-encoded if it was large), plus `"imagePasteIds":[1]`.
  The next line is an `isMeta` user line, `[Image: source: /private/tmp/claude-502/<project dir>/<session id>/images/1.png]`:
  the CLI also saves the original under `$TMPDIR`. The history file of the session with the 3 MB and 6.3 MB images
  was 2.3 MB.
- A document block stays as sent, base64 included.
- An `@` mention keeps the raw text (`@/Users/me/…/note.txt What is…`) in the user line, followed by an `attachment`
  line: `{"type":"attachment","attachment":{"type":"file","filename":"/Users/me/…/note.txt","content":{"type":"text","file":{"filePath":…,"content":"The secret word is PINEAPPLE.\n","numLines":2,"startLine":1,"totalLines":2}},"displayPath":"note.txt"}}`.
  For an image file, `content` is `{"type":"image","file":{"base64":…,"type":"image/png",…}}`.

`imagePasteIds` and the saved copy suggest the CLI's own convention: a pasted image is an image block, and a file is an
`@` mention.

**`@` mentions in an array** (`p4_at_array*.py`, `p4-at-array*`, no fixture; mode `default`, every case told Claude
not to use a tool). A mention is expanded only when it is in the **last** block of the content array:
`[text "…\n@/abs/n1.txt"]` and `[image, text "…\n@/abs/n4.txt"]` both gave the secret word with no tool call and an
`attachment` `file` line in the history, but `[text "…\n@/abs/notes.txt", image]` and `[text "@/abs/n2.txt …", image]`
did not (Claude saw only the path). A path with a space needs quotes: `@/abs/b c.txt` was not expanded, while
`@"/abs/d e.txt"` was, in an array and as string content. One message `[image, PDF document, text]` whose text ended
with `@"/abs/n6.txt"` and `@"/abs/n 7.txt"` on lines of their own got the image's color and both files' words. So
Shuttle sends images and documents first, the text block last, and every mention as `@"<path>"`.

**Consequence for Plan 4:** send images as base64 `image` blocks (PNG, JPEG, GIF, WebP) and PDFs as base64 `document`
blocks, first, with the text block last. Send any other file as `@"<path>"` (quoted, absolute) at the end of that
text: the CLI reads it once, with no tool call and no prompt (even outside the working folders, so the mention is
itself the user's permission), and the history keeps the mention. No size check is needed for the CLI's sake, but
every image lands in the history file in full, so downscale big pictures before sending. The thread shows what
Shuttle sent, since nothing is echoed. The history reader renders image and document blocks from the user line, skips
the `isMeta` `[Image: source: …]` line, and shows an `attachment` `file` line as a chip on the user message before it.

### 2. `initialize` and controls before the first message

**Verdict: works.** `claude-initialize-before-first-message.ndjson` + `.sent`. Right after spawn:
`{"type":"control_request","request_id":"i1","request":{"subtype":"initialize"}}` answered at once. Its keys:
`account`, `agents`, `analytics_disabled`, `available_output_styles`, `capabilities`, `claude_code_version`, `commands`,
`current_permission_mode`, `fast_mode_disabled_reason`, `fast_mode_state`, `feedback_mode`, `hook_on_failure_supported`,
`hooks_when_unanswered_kept`, `host_worded_ask_rules`, `host_worded_asks`, `ide_rc_auto_enable_gate`, `models`,
`other_hook_ask_outranks_host`, `output_style`, `pid`, `remote_control_*` (4 keys), `sandbox_enabled`, `session_state`
(`"idle"`), `stored_login_organization_uuid`, `user_output_styles_dir`, `work_in_flight`
(`{background_tasks, session_crons, session_cron_list, busy}`).
- `commands` (100 entries) are objects: `name`, `description`, `argumentHint`, and as needed `aliases`, `builtin:true`,
  `menuDescription`, `hostLineRunsOwn:true`, `source` (`"user"`, `"synced"`, `"workflow"`) and `descriptionEnding`.
  55 are built-in. The fixture keeps 54 of them (the one with `source:"workflow"` is dropped), with descriptions cut
  to 80 characters.
- `agents` (11) are `{name, description}`. `available_output_styles` is a list of 6 names, `output_style` the current
  one.
- The `init` line has its own lists: `slash_commands` (100 names only), `skills` (65 names), `agents` (11 names),
  `plugins` (19 `{name, path, source, version}`), `output_style`, plus `additional_directories`,
  `fast_mode_state`, `terminal_slash_commands` (`doctor`, `color`, `focus`, `reload-plugins`). Twelve names differ
  between the two lists: `initialize` gives some synced skills bare (`<name>`) where `init` qualifies them
  (`<plugin>:<name>`).

Then, still before any user message:
```
>> {"subtype":"set_model","model":"sonnet"}                         << {"model":"claude-sonnet-5-5"}
>> {"subtype":"set_permission_mode","mode":"acceptEdits"}           << {"mode":"acceptEdits"}, then system/status permissionMode "acceptEdits"
>> {"subtype":"apply_flag_settings","settings":{"effortLevel":"low"}} << success, no payload
>> {"subtype":"get_settings"}                                        << applied {"model":"claude-sonnet-5-5","effort":"low",…}, effective.effortLevel "low"
```
No `init` line came before the first message: in 7 s of waiting only the `status` line arrived. The first `init` came
right after the user line, already saying `model:"claude-sonnet-5-5"` and `permissionMode:"acceptEdits"`, and both
assistant lines and `modelUsage` were Sonnet. Unlike `set_model` mid-turn (Q10), no replayed `<local-command-stdout>`
user line appeared.

**Consequence for Plan 4:** send `initialize` first and fill the model picker, mode and fast-mode state from it. A
choice made in the composer before the first message can go out as controls at once; there is no need to wait for
`init` or to relaunch. Take the command list from `initialize.commands` (descriptions and argument hints), and refresh
the names from each `init.slash_commands`. `account` and `stored_login_organization_uuid` must never be logged.

### 3. Slash commands under `-p`

**Verdict: works, three ways.** One session sent each command as a plain user line with a `uuid`
(`claude-slash-commands.ndjson` + `.sent`; `/cost` and `/init` are left out of the fixture, the first because its
output shows the account's plan usage, the second because it ran seven tool turns). Every command got
`command_lifecycle` `queued`/`started`/`completed` with its uuid, and its own `init`.

| Sent | Live | `result` |
|---|---|---|
| `/context` | synthetic assistant (`"model":"<synthetic>"`) with the markdown table, `local_command_source:"<local-command-stdout>…"` and `context_usage` | `num_turns:0`, `result` = the text |
| `/cost` | synthetic: plan usage text (it is an alias of `/usage`) | `num_turns:0` |
| `/model` | synthetic: ``Current model: `Haiku 5.5` Usage: /model <name>. Available: sonnet, opus, haiku, fable, best, …`` | `num_turns:0` |
| `/model sonnet` | synthetic: ``Set model to `Sonnet 5.5` for this session only``; the next `init` says Sonnet | `num_turns:0` |
| `/config` | synthetic: `Usage: /config key=value [key=value ...]` and the list of keys | `num_turns:0` |
| `/help`, `/permissions`, `/status`, `/memory` | synthetic: ``/help isn't available in this environment.`` | `num_turns:0` |
| `/hello world` (`.claude/commands/hello.md`, `$ARGUMENTS`) | an ordinary model turn: `HELLO world` | `num_turns:1` |
| `/echo-skill banana` (`.claude/skills/echo-skill/SKILL.md`) | an ordinary model turn: `ECHO BANANA` | `num_turns:1` |
| `/nosuchcommand` | sent to Claude as text; Claude said it isn't a command | `num_turns:1` |
| `/compact` | `status` `compacting`, `status` `compact_result:"success"`, `init`, `compact_boundary`, the summary as a user line with `isSynthetic:true`, then a replayed user line `<local-command-stdout>Compacted </local-command-stdout>` with `isReplay:true` and `local_command_run {"command":"compact","args":""}` | `num_turns:0`, `result:""` |
| `/init` | an ordinary model turn that wrote `CLAUDE.md` in the scratch folder | `num_turns:7` |
| `/clear` | `{"type":"conversation_reset","new_conversation_id":"73e915fa-…","trigger":"clear","user_message_uuid":"<the /clear uuid>","session_id":"<old id>"}`, `background_tasks_changed []`, then an `init` with a **new `session_id`** | `num_turns:0`, `result:""`, cost 0 |

`/review` is an alias of the built-in `code-review` and was not run. No plugin or user skill was run either. Of the
commands asked about, `/help`, `/status`, `/permissions` and `/memory` are not in the command list, and they are the
ones that answer "isn't available". `/model sonnet` and `/fast` say "this session only" and left the settings file
alone. After `/clear` the process keeps running under the new session id; `new_conversation_id` is **not** that id (it
equals the line's own `uuid`), so the new id comes from the next `init` or `result`.

**History** (`claude-history-slash-commands.jsonl`, both files of the session; `/cost` and `/init` removed). Three
shapes, and all keep Shuttle's uuid on the command's user line:
- **Local command** (`/context`, `/usage`, `/model`, `/config`, `/compact`, `/clear`): an `isMeta` user line
  `<local-command-caveat>…</local-command-caveat>`, then a user line
  `<command-name>/model</command-name>\n            <command-message>model</command-message>\n            <command-args>sonnet</command-args>`
  (no `turnOrigin`), then a `system` `local_command` line whose `content` is `<local-command-stdout>…</local-command-stdout>`.
  `/cost` is recorded under its real name, `<command-name>/usage</command-name>`. `/compact` has the
  `compact_boundary` and summary lines first, and its output is a `user` line, not a `system` one.
- **Unavailable command** (`/help`, `/permissions`, `/status`, `/memory`): no caveat and no tags. Two `system`
  `local_command` lines: `content:"/help"`, then `content:"<local-command-stdout>/help isn't available in this environment.</local-command-stdout>"`.
- **Prompt command** (custom command, skill, `/init`): a user line with `turnOrigin:"sdk"` and the tags in another
  order, unindented: `<command-message>hello</command-message>\n<command-name>/hello</command-name>\n<command-args>world</command-args>`
  (`/init` has no `<command-args>`). Then an `isMeta` user line holds the expanded prompt (for a skill it starts
  `Base directory for this skill: …`), then the normal assistant lines.
- An unknown command is an ordinary user line, `/nosuchcommand`.
- `/clear` starts a second file. Its first lines are `{"type":"derived-from","sessions":[{"id":"<old id>","via":"clear"}]}`
  and the `/clear` command itself; the old file has no line for it. `/compact` writes `derived-from` `via:"compact"` into
  the same file.

**Consequence for Plan 4:** the composer can send any slash command as a user line, with a uuid. Show a turn as a
command when the text Shuttle sent starts with a name from the command list. Live, render a `<synthetic>` assistant
line with `local_command_source` (or a turn with `num_turns:0`) as command output, not as Claude speaking. In history,
read the three shapes above: `<command-name>` in either tag order, a `system` `local_command` line whose content starts
with `/` (an unavailable command), and its `<local-command-stdout>` output; skip `isMeta` caveats and expanded prompts.
On `conversation_reset`, keep the thread but take the new session id from the next `init`, and list both history files
as one thread through `derived-from`. Hide or grey out `/help`, `/status`, `/permissions` and `/memory`; they don't
work under `-p`.

### 4. Fast mode

**Verdict: the switch works; this account cannot use fast mode.** `claude-fast-mode-flag-settings.ndjson` + `.sent`
(Opus), plus `p4-fast-mode-haiku` and `p4-flags` (no fixtures).
- `initialize` and the first `init` say `fast_mode_state:"off"`, `fast_mode_disabled_reason:"sdk_opt_in_required"`.
  The binary's text for that reason is "Fast mode is not available in the Agent SDK".
- No control exists for it: `set_fast_mode`, `fast_mode`, `toggle_fast_mode` and `set_fast` all answer
  `Unsupported control request subtype`. `--help` has no flag.
- `/fast on` before the opt-in: ``Fast mode unavailable: Fast mode is not available in the Agent SDK``.
- `{"subtype":"apply_flag_settings","settings":{"fastMode":true}}` is the opt-in. It answers success with no payload,
  and `get_settings` then shows `effective.fastMode:true` (seen in the Haiku run) with the user settings untouched. In
  the fixture, the next `init` lines said `fast_mode_state:"on"`, `/fast on` answered
  `↯ Fast mode ON · $8/$40 per Mtok (this session only) · draws from usage credits`, and `/fast off` answered
  `Fast mode OFF (this session only)`.
- The one Opus turn in that run still reported `usage.speed:"standard"`, with no notice on stdout. In `p4-flags` the
  same flag gave `init` `fast_mode_state:"off"`, `fast_mode_disabled_reason:"extra_usage_disabled"`: the account has
  no usage credits (`rate_limit_event` says `overageStatus:"rejected"`). The early "on" looks like a state shown before
  the CLI's availability check finished; that is an inference.
- `{"fastMode":false}` sets `effective.fastMode:false`, and the reason goes back to `sdk_opt_in_required`.
- On Haiku (`supportsFastMode:null`), the flag set `effective.fastMode:true` but `init` stayed `"off"`, with no
  reason given.
- Models with `supportsFastMode:true`: `default`/`opus` (Opus 5.5), `fable`, `claude-opus-5`, `claude-opus-4-8`.
  `/fast`'s own description says "Toggle fast mode (Opus 5.5)".

**Consequence for Plan 4:** turn fast mode on and off with `apply_flag_settings {"fastMode":true|false}` (or a
`/fast on|off` user line). Read the state from each `init.fast_mode_state`, and show `fast_mode_disabled_reason`
(`extra_usage_disabled` means no usage credits) instead of a switch that does nothing. Offer the switch only for models
with `supportsFastMode:true`. `usage.speed` in the `result` says whether a turn really ran fast.

### 5. An extra folder mid-session

**Verdict: works through `apply_flag_settings` and through a prompt answer. The `add_directory` control is not for
local sessions.** `p4-adddir`, no fixture. Folders `B1`…`B4` sat beside the scratch cwd, mode `default`.
- Read of `B1/f.txt` before anything: a `can_use_tool` prompt whose only suggestion is
  `{"type":"addRules","rules":[{"toolName":"Read","ruleContent":"//Users/me/…/p4-adddir-B1/**"}],"behavior":"allow","destination":"session"}`
  (note the `//` before an absolute path). There was no `addDirectories` suggestion for a Read.
- `{"subtype":"add_directory",…}` exists, but needs `mount_path`, and then answers
  `mount_path must be under /uploads/ or /outputs/, under /connector-downloads/ or /desktop-browser-downloads/ on a managed remote session, …`
  for any local folder. It is for cloud sessions.
- `{"subtype":"apply_flag_settings","settings":{"permissions":{"additionalDirectories":["/Users/me/…/B2"]}}}`: success.
  The next `init` listed it in `additional_directories`, and the Read in `B2` ran with **no prompt**.
- Answering a prompt with
  `"updatedPermissions":[{"type":"addDirectories","directories":["/Users/me/…/B3"],"destination":"session"}]`: allowed,
  the next `init` listed `B3` too, and a second file in `B3` was read with no prompt.
- `--resume <id> --add-dir B4` in a new process: `init.additional_directories` was `[B4]` only, and the Read in `B4`
  had no prompt. Folders added mid-session (`B2`, `B3`) **did not** survive the resume.
- Other suggestion shapes seen in passing: a Write outside cwd offered `setMode acceptEdits` and
  `{"type":"addDirectories","directories":[…],"destination":"session"}`, with `decision_reason_type:"workingDir"`.

**Merge or replace** (`p4-flags`, Opus, no model turn). `apply_flag_settings` merges top-level keys:
`{"effortLevel":"low"}` then `{"fastMode":true}` left both in force. A list inside `permissions` is replaced: B2 then
B3 left only B3 in `effective.permissions.additionalDirectories` and in the next `init.additional_directories`, and
`[]` cleared it. The `/model` command's `init` showed each change, so a free local command is enough to read it back.

**Consequence for Plan 4:** "Add folder" sends `apply_flag_settings` with the **whole** list of extra folders under
`permissions.additionalDirectories`, because each call replaces the list. Removing a folder is the same call without
it (corrected by Q15 §3). Keep the list in Shuttle's session record and pass each as `--add-dir` on
every relaunch or `--resume`, because the CLI forgets them. `init.additional_directories` confirms what is in force.

### 6. Plan approval

**Verdict: works.** Each run: `--permission-mode plan`, "Plan how you would create a file hello.txt containing hi…".
Every `ExitPlanMode` request had `"auto_mode_offered":true,"requires_user_interaction":true`.

| Answer | Mode lines after it | First Write |
|---|---|---|
| allow (`claude-plan-mode-approve.ndjson`, Q10) | `default` | prompted |
| allow with `"updatedPermissions":[{"type":"setMode","mode":"acceptEdits","destination":"session"}]` (`claude-plan-mode-approve-accept-edits.ndjson`) | one `status`, `acceptEdits` | no prompt |
| allow with `setMode` `auto` (`p4-plan-setmode-auto`) | one `status`, `auto` | no prompt |
| allow, then `set_permission_mode acceptEdits` at once (`p4-plan-then-acceptEdits`) | `default`, then `acceptEdits` | no prompt |
| allow, then `set_permission_mode auto` at once (`claude-plan-mode-approve-then-auto.ndjson`) | `default`, then `auto` | no prompt |
| deny with `"message":"Make the file say hello instead of hi, then show me the plan again."` (`claude-plan-mode-reject-feedback.ndjson`) | none: still `plan` | — |

On the deny, Claude read exactly the message as an error tool_result (`is_error:true`,
`permission_decision {"decision":"reject","source":"user_reject"}`), edited its plan file, and called `ExitPlanMode`
again with `hello`. The host allowed that one, the session went to `default`, and the Write prompted as usual. The tool
result for an approval still begins "User has approved your plan. You can now start coding."

The CLI's own approval menu could not be seen, only strings that sit near each other in the binary, so the grouping is
unconfirmed: "Yes, auto-accept edits", "Yes, manually approve edits", "Yes, clear context", "No, keep planning", "Tell
Claude what to change and auto-accept edits", "approve with this feedback", "Would you like to proceed?", the prefix
"User feedback on this plan: ", and option values `yes-resume-auto-mode`, `yes-accept-edits-keep-context`,
`yes-default-keep-context` and `yes-auto-clear-context`. "Yes, and use auto mode" sits among the Bash-prompt strings
instead. The clear-context choices were not tried.

**Consequence for Plan 4:** the plan card offers "Approve and auto mode", "Approve and accept edits", "Approve" (ask
for edits) and "Keep planning" with a feedback box. Send an approval with `setMode` (`auto` or `acceptEdits`) in
`updatedPermissions` (`destination:"session"`), which gives one clean `status` line; allowing and then sending
`set_permission_mode` also works. "Keep planning" is a deny whose `message` is the user's feedback; the session stays in plan mode and Claude
sends a new plan, which is a new card. Offer auto only when `auto_mode_offered` is true.

### 7. AskUserQuestion with a free-text answer

**Verdict: works.** `claude-ask-user-question-free-text.ndjson` + `.sent`. The tool's input schema, from the binary's
descriptions: `questions[]` (1–4) of `{question, header, options[] (2–4) {label, description, preview?}, multiSelect}`,
plus host-filled `answers` (keyed by question text), optional `annotations` ("per-question annotations from the user
… keyed by question text": `{notes?, preview?}`) and `metadata` (`{source?}`, analytics only). "Other" is never in
`options`; the host offers it.
- A free-text answer is the typed text as the value: `"answers":{"Which color do you want?":"Purple, actually"}`.
  Claude read `The user answered: "Which color do you want?"="Purple, actually". Read the answers carefully — they may
  request clarification, changes, or that you not proceed — and follow what they actually say.` and replied
  `Purple, actually`.
- An option plus a note: `"answers":{"Which size do you want?":"Small"},"annotations":{"Which size do you want?":{"notes":"Only if it fits in the box."}}`.
  Claude read `…"Which size do you want?"="Small" notes: Only if it fits in the box.. …` and replied
  `Small, only if it fits in the box.` `tool_use_result` echoed both `answers` and `annotations`.
- Both of these tool results open "The user answered:", where a plain option pick (Q1, Q10) gave "Your questions have
  been answered:". Which inputs switch the wording was not pinned down.

**Consequence for Plan 4:** the question card has an "Other" text field. Its text goes in `answers` as is. A note on a
choice goes in `annotations[question].notes`. Multi-select stays `", "`-joined labels (Q10), and an "Other" text can be
joined in the same way (untested).

### 8. MCP permission prompts and rule shapes

**Verdict: works.** `claude-mcp-prompt-session-rule.ndjson` + `.sent`. A one-tool stdio server written for the spike
(`p4_ping_server.py`, tool `ping`) was passed with `--mcp-config` in mode `default`:
```
<< {"subtype":"can_use_tool","tool_name":"mcp__spike-ping__ping","mcp_server":{"name":"spike-ping","source":"dynamic"},"display_name":"Ping","input":{},
    "permission_suggestions":[{"type":"addRules","rules":[{"toolName":"mcp__spike-ping__ping"}],"behavior":"allow","destination":"localSettings"}],
    "server_policy_ask_only":true,"tool_use_id":"toolu_01P6…"}
>> {"behavior":"allow","updatedInput":{},"updatedPermissions":[{"type":"addRules","rules":[{"toolName":"mcp__spike-ping__ping"}],"behavior":"allow","destination":"session"}]}
```
The rule has `toolName` only, no `ruleContent`. The second call in the next turn ran with **no prompt**
(`permission_decision {"decision":"accept","source":"user_temporary","reason_type":"rule"}`). The Q7 fixture's MCP
prompts have the same shape.

Other shapes, seen in the same session (denied, not in the fixture):
- WebFetch: `{"type":"addRules","rules":[{"toolName":"WebFetch","ruleContent":"domain:example.com"}],"behavior":"allow","destination":"localSettings"}`.
  This request also carried `"agent_id":"ad2d…"`: the call came from a subagent.
- Bash `ls` outside cwd: `addRules` Bash with `ruleContent` = the full command (`localSettings`), **and** `addRules`
  Read `//<folder>/**` (`session`), with `blocked_path`.
- Write outside cwd: `setMode acceptEdits` and `addDirectories` (both `session`), `decision_reason:"Path is outside allowed working directories"`.
- Read outside cwd: `addRules` Read `//<folder>/**` (`session`) only (section 5).

**Consequence for Plan 4:** "Allow for session" works for MCP tools. Rebuild each `addRules` rule from `toolName` and,
when present, `ruleContent`, with `destination:"session"`. Never send `localSettings`. Show `display_name` and
`mcp_server.name` on the card. The Write case also offers `addDirectories`, which could back an "Allow this folder"
choice.

### 9. Model list

**Verdict: works.** `initialize.models` for this account, 13 entries, in order (`supportsAutoMode` is `true` for all
but Haiku 4.5, where it is null):

| `value` | `displayName` | `description` | `supportedEffortLevels` | `supportsFastMode` |
|---|---|---|---|---|
| `default` | Default (recommended) | Opus 5.5 · For complex work and everyday tasks | low, medium, high, xhigh, max | true |
| `opus` | Opus 5.5 | For complex work and everyday tasks | low…max | true |
| `fable` | Fable 5.2 | For your toughest challenges | low…max | true |
| `sonnet` | Sonnet 5.5 | Most efficient for simpler tasks | low…max | null |
| `haiku` | Haiku 5.5 | Fastest for quick answers | low…max | null |
| `claude-fable-5-1` | Fable 5.1 | For your toughest challenges | low…max | null |
| `claude-haiku-4-5-20251001` | Haiku 4.5 | Fastest for quick answers | null (`supportsEffort` null) | null |
| `claude-sonnet-5` | Sonnet 5 | Most efficient for simpler tasks | low…max | null |
| `claude-opus-5` | Opus 5 | For complex work and everyday tasks | low…max | true |
| `claude-fable-5` | Fable 5 | For your toughest challenges | low…max | null |
| `claude-opus-4-8` | Opus 4.8 | For complex work and everyday tasks | low…max | true |
| `claude-opus-4-7` | Opus 4.7 | For complex work and everyday tasks | low…max | null |
| `claude-opus-4-6` | Opus 4.6 | For complex work and everyday tasks | low, medium, high, max | null |

`resolvedModel` maps the aliases: `default`/`opus` → `claude-opus-5-5`, `fable` → `claude-fable-5-2`, `sonnet` →
`claude-sonnet-5-5`, `haiku` → `claude-haiku-5-5`. `/model` also accepts `best`, `sonnet[1m]`, `opus[1m]`,
`fable[1m]` and `opusplan`, which are not in this list.

**Consequence for Plan 4:** the bundled fallback is the five aliases above with these names, descriptions, effort
levels and fast-mode flags. Treat `null` as false. Replace the list with `initialize.models` as soon as a session
starts.

Fixtures: `claude-user-attachments.ndjson`, `claude-initialize-before-first-message.ndjson`,
`claude-slash-commands.ndjson`, `claude-fast-mode-flag-settings.ndjson`, `claude-plan-mode-approve-accept-edits.ndjson`,
`claude-plan-mode-approve-then-auto.ndjson`, `claude-plan-mode-reject-feedback.ndjson`,
`claude-ask-user-question-free-text.ndjson`, `claude-mcp-prompt-session-rule.ndjson`, each with a `.sent.ndjson`;
history excerpts `claude-history-image.jsonl` and `claude-history-slash-commands.jsonl`.

---

## Q13. Plan 5 captures

Every run used Shuttle's launch as in Q12: `claude -p --input-format stream-json --output-format stream-json --verbose
--include-partial-messages --thinking-display summarized --permission-prompt-tool stdio --settings
'{"disableAllHooks":true}' --session-id <uuid> --permission-mode <mode> --model haiku`, with
`CLAUDE_CODE_ENABLE_SDK_FILE_CHECKPOINTING=1` and `CLAUDE_CODE_ENABLE_TODO_TOOLS=1`, and the env cleaned as above. The
mode was `manual`, except `acceptEdits` for the checklist runs. Haiku did every step asked, so no other model was used.
Scratch folders are `.superpowers/spikes/runs/p5-*` (task events, output files, subagents, stops, history) and
`runs/p5u-*` (usage, checklist, `get_usage`). Scripts are `p5_*.py` and `p5u_*.py`; `p5_scrub.py` and `p5u_scrub.py`
build the fixtures. Raw stdout is in `.superpowers/spikes/out/`. Prompts were answered only with `allow` and
`updatedInput` copied from `input`. Only the scratch sessions' history, subagent and task files were read. Every process
started has exited, no `sleep` was left running, and `~/.claude/settings.json` kept its modification time.

Besides the usual scrub and Q10's account fields, the `initialize` response is cut to `account.subscriptionType`, and
the `get_usage` response loses `behaviors` and the billing parts of `rate_limits` (`extra_usage`, `spend`,
`seven_day_breakdown`, `weekly_scoped_shares`, `model_scoped`, `member_dashboard_available`). History and transcript
samples keep only `user`, `assistant` and `cost-state` lines with the keys the readers use (the task-records sample also
keeps `queue-operation` lines and the `queued_command` attachment, without its `prompt`). That drops `session-owner`
(account and org uuids), `api-request*`, attachments and thinking signatures. Replies and thinking that restated the
owner's private instructions were replaced with `Done.` as in Q12, and so was a foreground Agent's
`toolUseResult.content`. Tool inputs, tool results and usage are as captured.

**No run produced a `task_summary` or `post_turn_summary` line.** Of the older fixtures only
`claude-background-bash-stdin-open.ndjson` and `claude-background-bash-stdin-closed.ndjson` have them. What turns them
on is unknown, so Plan 5 must not depend on either.

### 1. A background command's output while it runs

**Verdict: works.** The output is live from the moment the task starts, in two places: the file
`/private/tmp/claude-<uid>/<cwd slug>/<session id>/tasks/<task id>.output`, which grows line by line, and the
`get_task_output` control, which returns its tail at any time. The path is in the Bash tool result
(`tool_use_result.backgroundOutputPath`) at the same moment as `task_started`, so Shuttle never has to derive it.

`claude-p5-background-bash-output.ndjson` + `.sent`, a loop printing one line a second for 12 s (session clock):
```
 1.60 task_started {task_id:"biqpdrf29", is_backgrounded:true, task_type:"local_bash", …}   (no path)
 1.60 tool_result tool_use_result {…, backgroundTaskId:"biqpdrf29", backgroundOutputPath:"/private/tmp/claude-502/…/tasks/biqpdrf29.output"}
 2.03 file: 7 bytes "line 1\n", then 7 more bytes each second
 5.43 >> {"subtype":"get_task_output","task_id":"biqpdrf29"}
      << {"output":"line 1\nline 2\nline 3\nline 4\n","total_bytes":28,"truncated":false,"task_id":"biqpdrf29"}
13.86 task_updated completed · task_notification {status:"completed", output_file:"…/tasks/biqpdrf29.output", duration_ms:12259} · background_tasks_changed []
13.86 << get_task_output → {"output":"line 1\n…line 12\n\n[exited with code 0]\n","total_bytes":109,"truncated":false,…}
13.86 << get_task_output task_id:"nope123" → error "get_task_output: no shell or Monitor task with that task_id in this session"
```
- The CLI appends the `\n[exited with code N]\n` trailer to the file itself.
- A `local_bash` task gets no `task_progress` at all, here or in the foreground stop run.
- `<cwd slug>` is the cwd with `/` and `.` turned into `-`. The base is not `$TMPDIR` (the CLI's env kept
  `/var/folders/…`), and the older `claude-background-bash-stdin-open.ndjson` shows `/tmp/capture/<sid>/tasks/…`, so
  the base varies (cause unknown). The session folder also holds an empty `started/`.
- A background command's file is still there after the task ends and after the process exits. A foreground command's
  is not (section 4).
- Per the binary's strings, `truncated:true` means `output` holds only the last 8 KiB (unverified).

**Consequence for Plan 5:**
- An expanded command row polls `get_task_output` on the live process, about once a second. The engine supplies it,
  so the UI never sees the tmp layout. Show "—" on an error.
- Keep `backgroundOutputPath` and `output_file` on the task, and read the file directly when no process is live.
- Strip the exit trailer or show it as the exit status. The row's description comes from `task_started`.

### 2. Subagent activity lines

**Verdict: works.** `task_progress.description` is a ready-made activity line that the CLI writes from the tool input:
Read gives "Reading <cwd-relative path>", Grep "Searching for <pattern>", Bash "Running <the Bash description>". One
comes per tool call, in the same millisecond as the subagent's own tool_use line, for foreground and background agents
alike (`claude-p5-foreground-subagent-activity.ndjson` and `claude-p5-background-subagent-activity.ndjson`, each +
`.sent`):
```
fg  16:36:16.089 task_progress "Reading Sources/FileDiffView.swift"                  tool_uses:1 | 16:36:16.089 subagent tool_use Read
fg  16:36:18.189 task_progress "Running Wait 4 seconds then list Sources directory"  tool_uses:3 | 16:36:18.188 subagent tool_use Bash
fg  16:36:24.004 task_progress "Searching for TODO"                                  tool_uses:4 | 16:36:24.004 subagent tool_use Grep
```
- Shape: `{task_id, run_id, tool_use_id (the Agent call), description, subagent_type, usage:{total_tokens, tool_uses,
  duration_ms}, last_tool_name}`. It comes when a call is made, not when it ends, and there is no heartbeat: nothing
  came during the subagent's 4 s `sleep`. The first one came 2–3 s after `task_started`.
- A failed call still gets one. Grep is not in this CLI's tool list and the call errored, but its line still said
  "Searching for TODO".
- Subagent `assistant` and `user` lines carry `agent_id` (= `task_id`), `subagent_type` and `task_description` beside
  `parent_tool_use_id`, so a line maps to its task directly. They arrive whole: none of 190+ `stream_event` lines
  carried `parent_tool_use_id`. A foreground agent's lines held only tool_use blocks (as in Q4); a background agent's
  also held its thinking and text.
- A `can_use_tool` raised inside a subagent carries `"agent_id":"<task id>"`
  (`claude-p5-subagent-nested-background-bash.ndjson`).

**Consequence for Plan 5:** a subagent row's latest activity is its last `task_progress.description`, with
`usage.tool_uses`, `total_tokens` and `duration_ms` beside it. ShuttleUI needs no table of tool verbs. Don't show
subagent thinking or text as activity, since only background agents send it. An approval card can name the agent that
asked, through `agent_id`.

### 3. Subagent transcript files

**Verdict: works.** Each subagent writes `~/.claude/projects/<slug>/<session id>/subagents/agent-<task id>.jsonl` and
`agent-<task id>.meta.json`. Both appear within about 0.5 s of `task_started`, and the `.jsonl` grows as the agent
works. A `local_agent`'s `output_file` (`/private/tmp/claude-<uid>/<slug>/<sid>/tasks/<task id>.output`) is a symlink
to that `.jsonl`, made before its target exists. The id in the file name is the `task_id`, the `agentId` in the Agent
tool result and the `agent_id` on stream lines.

In the background run, `task_started` came at 1.99 s, `meta.json` (329 bytes) and the dangling symlink at 2.03 s, and
the `.jsonl` at 2.54 s, already 172 KB of attachments. It ended at 277716 bytes and 42 lines, at 12.63 s, when
`meta.json` was rewritten with `"finished":true`.
- `.meta.json` (`claude-p5-subagent-meta.json`, foreground):
  `{"agentType":"general-purpose","isBuiltIn":true,"description":"Run file reads, grep, and ls","toolUseId":"toolu_01GFd…","spawnDepth":1,"requestShape":"foreground","requestNonInteractive":true,"model":"claude-haiku-5-5",…,"finished":true}`.
  A background one has `"requestShape":"background"`. A stopped one has `"stoppedByUser":true` instead of `finished`.
- The file is mostly attachments (skill listing, prompt snapshot, instructions, environment) and `api-request*`
  records, around 8–9 `assistant` and 5–6 `user` lines. Lines have `isSidechain:true`, `agentId`, and a `sessionId`
  that is the **parent** session's. The agent's final text is there even for a foreground agent, whose stream omits it.
- The `<session id>/` folder sits beside `<session id>.jsonl` and exists only once a subagent has run.

Fixtures: `claude-p5-subagent-transcript.jsonl` (the 12 user and assistant lines, trimmed keys; line 2's `parentUuid`
points at a dropped attachment) and `claude-p5-subagent-meta.json`.

**Consequence for Plan 5:** the engine resolves a task's transcript (the `output_file` symlink while live, the projects
path for history) and hands the UI a URL. A transcript view keeps only `user` and `assistant` lines; never open the
file as text. `.meta.json` alone can rebuild a subagent row: type, description, foreground or background, finished or
stopped.

### 4. Stopping foreground work

**Verdict: works.** `stop_task` stops a running foreground subagent and a running foreground command. The reply is
`{}` and the turn goes on. What Claude sees differs.

Foreground agent (`claude-p5-stop-foreground-agent.ndjson` + `.sent`), stopped while its `sleep 25` ran:
```
>> {"subtype":"stop_task","task_id":"af4fbcf86cbc3cb8f"}
<< task_updated {"status":"killed"} · task_notification {status:"stopped", summary:"Run delayed echo command"} (no usage) · control_response {}
<< task_notification bn95rgdki {owned_by_subagent:true, status:"stopped", output_file:""}
<< Agent tool_result is_error "[Request interrupted by user for tool use]"
<< assistant "The Agent call didn't run. You interrupted it …" → result success, num_turns:2
```
The nested `sleep` was gone from `ps`, no follow-up turn started, and `.meta.json` gained `"stoppedByUser":true`.

Foreground `sleep 30; echo late` (`claude-p5-stop-foreground-bash.ndjson` + `.sent`): its `.output` file existed at
2.53 s, but `task_started` came only at 5.49 s. After `stop_task` came `task_updated` `killed`, a `task_notification`
`stopped` naming an output file that was deleted 50 ms later, and the tool result `Exit code 137\n\n[killed]`. Nothing
told Claude the user had stopped it. It ran the same command again, and the turn ended `success` 33 s later.
- A completed foreground command's `task_notification` has `output_file:""`. A stopped one names a path that is
  already gone: foreground output files are deleted when the command ends.
- A foreground command has no task id until `task_started`, about 3 s in (3.03 s here, 3.04 s and 3.03 s for two
  subagents' commands). A stop before that was not tried.
- History records the stop as a `queue-operation` `enqueue` with `"stoppedTaskId"`, a `queued_command` attachment, and a
  `queue-operation` `remove` with `reason:"absorbed_mid_turn"`.
- `get_task_output` (`claude-p5-get-task-output-agent-and-foreground.ndjson` + `.sent`) refuses a subagent's id ("no
  shell or Monitor task with that task_id") and returns a running foreground command's tail
  (`"tick 1\ntick 2\ntick 3\n"`).
- Not tried: `stop_task` sent straight to an `owned_by_subagent` command, the binary's optional `stop_task` fields ("a
  person pressed Stop", "the stop starts no turn") and its `background_tasks` control (Ctrl+B).

**Consequence for Plan 5:**
- Stop goes on background commands and agents (Q2), foreground agents, and foreground commands once `task_started` has
  named them. Rows with `owned_by_subagent` get no Stop; stopping their agent stops them.
- End the row from `killed`/`stopped`, never from the `{}` reply.
- After a stopped foreground command, Claude may simply run it again. For "stop and don't retry", `interrupt` is the
  right control. Either label foreground Stop to say so, or send `interrupt` for it. Owner's call.
- A foreground command's output vanishes when it ends, so copy the tail in at stop if the row should keep it.

### 5. A background command inside a subagent

**Verdict: works, and it ends with its agent.** `claude-p5-subagent-nested-background-bash.ndjson` + `.sent`: a
foreground agent ran `sleep 40; echo nested > nested.txt` with `run_in_background:true`.
```
3.89 background_tasks_changed [{task_id:"bisa0bz9l", task_type:"local_bash", …, "parent_task_id":"a350087996c260dab"}]
3.89 task_started bisa0bz9l {owned_by_subagent:true, is_backgrounded:true, parent_task_id:"a350087996c260dab", task_type:"local_bash"}
5.84 task_updated bisa0bz9l {"status":"killed"}
5.85 task_notification bisa0bz9l {owned_by_subagent:true, status:"stopped"} · background_tasks_changed []
5.85 task_updated a350… completed · task_notification a350… completed
```
The CLI killed the command before ending the agent. Its file holds `\n[killed]\n`, `nested.txt` was never written, and
no `sleep` was left. Q4's nested command was a foreground one; a backgrounded one **is** listed in
`background_tasks_changed`. The list entry has `parent_task_id` but no `owned_by_subagent`. The same case under a
**background** agent was not run; a background agent may wait for its children instead (unverified).

**Consequence for Plan 5:** nest any row whose `parent_task_id` names an agent row, even when it is in
`background_tasks_changed`. The rule "end backgrounded rows missing from the list" still holds. A command killed with
its agent looks exactly like a user stop, so show it as stopped.

### 6. Task records in the history file

**Verdict: partly.** No `task_started`, `task_updated`, `task_notification` or `background_tasks_changed` line is
stored. Background commands and agents can still be rebuilt with start, end status and summary. A completed foreground
command leaves nothing task-shaped, and a stopped foreground agent is absent from the main file. Sample:
`claude-p5-history-task-records.jsonl`.
- **Background command:** the Bash tool result's `toolUseResult` has `backgroundTaskId` and `backgroundOutputPath`; the
  `tool_use` has the command and description. At the end comes a `queue-operation` `enqueue`, then a user line with
  `origin:{"kind":"task-notification","producer":"session-task",…}` whose content is:
  ```
  <task-notification>
  <task-id>biqpdrf29</task-id>
  <tool-use-id>toolu_018y…</tool-use-id>
  <output-file>/private/tmp/claude-502/…/tasks/biqpdrf29.output</output-file>
  <status>completed</status>
  <summary>Background command "Run a 12-line countdown loop in the background" completed (exit code 0)</summary>
  </task-notification>
  ```
- **Background agent:** `toolUseResult` `{isAsync:true, status:"async_launched", agentId, description, prompt,
  outputFile, …}`. Its notification adds `<note>`, `<result>` (the agent's report) and
  `<usage><subagent_tokens>…</subagent_tokens><tool_uses>…</tool_uses><duration_ms>…</duration_ms></usage>`.
- **Foreground agent, completed:** `toolUseResult` `{status:"completed", agentId, agentType, totalDurationMs,
  totalTokens, totalToolUseCount, toolStats, usage, …}`, and no notification line.
- **Foreground agent, stopped:** the tool result is only "[Request interrupted by user for tool use]". Only
  `subagents/agent-<id>.meta.json` (`toolUseId`, `stoppedByUser`) links it.
- **Foreground command, stopped:** the `queue-operation` lines with `stoppedTaskId` (section 4) and the tool result
  "Exit code 137\n\n[killed]".
- A notification user line has `turnOrigin:"task_notification"`, `promptSource:"system"` and
  `origin.kind:"task-notification"`. A typed prompt has `turnOrigin:"sdk"`, `promptSource:"sdk"` and `origin:null`.

**Consequence for Plan 5:** a session opened from history shows a finished task list, built from the
`backgroundTaskId`/`agentId` tool results, the tags of the matching notification, and `subagents/*.meta.json` for
stopped foreground agents. `ClaudeHistoryReader.classify` already keeps `<task-notification>` lines out of the user
bubbles; Plan 5 adds parsing the tags. Times come from line `timestamp`s only.

### 7. Usage in the session file

**Verdict: Tokens and Cache hit rebuild exactly from history, Active only approximately, Lines only as a session total
at the last process exit.** Fixtures: `claude-p5-usage-turns.ndjson` + `.sent`, `claude-p5-history-usage.jsonl` and
`claude-p5-history-usage-subagent.jsonl`.
- **Count each `message.id` once.** In history, every `assistant` line of one API message repeats the same final
  `message.usage`: `input_tokens`, `cache_creation_input_tokens`, `cache_read_input_tokens`, `output_tokens`, plus
  `output_tokens_details.thinking_tokens`, `cache_creation.ephemeral_5m_input_tokens`/`ephemeral_1h_input_tokens`,
  `service_tier`, `speed` and `iterations`.
- **Live is different.** A live `assistant` line carries the usage from the start of the message (`output_tokens` 2 or
  16 where the final was 102 or 74). The final per-message figure is in the `stream_event` `message_delta.usage`, and
  the per-turn total in `result.usage`.
- **History equals `result.usage`** in all 9 turns checked across two sessions, summing from each `turnOrigin:"sdk"`
  user line over unique `message.id`s. For example, a three-Bash turn: 8 / 22898 / 130038 / 292 (input / cache creation
  / cache read / output), 4 messages over 5 lines.
- **Subagents:** `result.usage` and the parent history file leave them out. `result.model_usage_since_last_result` is
  per turn, subagents included (a subagent turn: cache creation 31670 = 581 parent + 31089 subagent).
  `result.modelUsage` is cumulative for the session, subagents included. The subagent's lines are only in
  `subagents/agent-<id>.jsonl`, with the same repeat rule. In the parent, the Agent tool result's `toolUseResult.usage`
  is the subagent's **last message** only; `totalTokens` is its total. Parent plus subagent files gave 18 / 54656 /
  272784 / 664, equal to `cost-state.modelUsage` and the last `result.modelUsage`.
- **After `--resume`** (checked in the raw `p5u-*` logs): the first `result.model_usage_since_last_result` covers only
  that turn and does not include the totals restored from `cost-state`. `modelUsage` is cumulative and does include
  them.
- **Units:** `result.duration_ms` is per turn. `duration_api_ms` and `total_cost_usd` are cumulative for the session
  (`duration_api_ms` 4811 → 5845 → 10401) and continue from the restored totals after `--resume`.
  `result.usage.iterations` holds only the last API call. `result` itself is not stored in history.
- **Active:** no `turn_duration` or other `system` line was written in these runs. The last assistant `timestamp` minus
  the sdk user `timestamp` came 8–25 ms short of `duration_ms` in all 9 turns (5363 vs 5388 ms, 1026 vs 1043, …).
  Interrupted turns, turns that end on a tool error and follow-ups the CLI starts were not tested.
- **`cost-state`** holds the CLI's own session totals, written once at each process exit (stdin closed, and SIGTERM
  too), never mid-process. After SIGKILL is unverified. Keys: `totalCostUSD`, `totalAPIDuration`,
  `totalAPIDurationWithoutRetries`, `totalToolDuration`, `totalLinesAdded`, `totalLinesRemoved`, `totalDuration` (wall
  time since `startTime`, across processes), `startTime`, `modelUsage` (per model: `inputTokens`, `outputTokens`,
  `thinkingTokens`, `cacheReadInputTokens`, `cacheCreationInputTokens`, …) and `hasUnknownModelCost`. Every value is
  cumulative across processes. `totalLinesAdded` was 2 after two one-line Writes; whether subagent edits count is
  unverified.
- Other history line types seen: `call-started` (tool name and input, written before the tool runs), `mode`,
  `file-history-delta`, `atis-latch`, `tools-used`, `last-prompt`, and `session-owner` (account and org uuids: never
  read or log it).

**Consequence for Plan 5:**
- The history reader sums usage per unique `message.id`, main thread only, to match live `result.usage`. Cache hit is
  cache read / (input + cache creation + cache read).
- Live, sum `result.usage` and `duration_ms` per turn. Never sum `modelUsage`, `duration_api_ms` or `total_cost_usd`.
- Whether Tokens includes subagents is a design call. If it does, sum `model_usage_since_last_result` live (safe after
  `--resume`, since it holds only the turn), and add `subagents/*.jsonl` or take the last `cost-state` for history.
- Active from history is approximate: round it, and show "—" for a turn with no assistant line.
- Lines from history is the last `cost-state`, else "—" (it can be missing after a crash). Counting per turn from Edit
  `structuredPatch` and Write `content` is possible but unchecked against `cost-state`.

### 8. Checklist tool shapes

**Verdict: works.** All four tools were captured, with a delete, two tasks in progress at once, the extra fields and
an unknown id (`claude-p5-checklist.ndjson` + `.sent`). A `TaskUpdate` result is enough for a status change; for any
other change it names only the fields. This refines Q8's consequence.

Schemas, from the session's own API request after `ToolSearch` loaded them (every use was preceded by `ToolSearch`
`select:TaskCreate,TaskUpdate,TaskGet,TaskList`):
- `TaskCreate {subject*, description*, activeForm?, metadata?}`
- `TaskUpdate {taskId*, subject?, description?, activeForm?, status? (pending | in_progress | completed | deleted),
  addBlocks?, addBlockedBy?, owner?, metadata? (merged; null deletes a key)}`
- `TaskGet {taskId*}`, `TaskList {}`

```
TaskList {}                    → {"tasks":[{"id":"1","subject":"Create a.txt","status":"pending","blockedBy":[]},…]}
TaskUpdate 1 and 2 in_progress (one message) → results arrive #2 first; both in_progress at once, accepted
TaskUpdate {"taskId":"3","status":"deleted"}
                               → {"success":true,"taskId":"3","updatedFields":["deleted"],"statusChange":{"from":"pending","to":"deleted"}}
TaskUpdate {"taskId":"4","subject":…,"description":…,"activeForm":"Listing files","owner":"main","metadata":{"note":"x"},"addBlockedBy":["1"]}
                               → {"success":true,"taskId":"4","updatedFields":["subject","description","activeForm","owner","metadata","blockedBy"]}   (no values)
TaskGet {"taskId":"4"}         → {"task":{"id":"4","subject":…,"description":…,"status":"pending","blocks":[],"blockedBy":[]}}   (no activeForm, owner, metadata)
TaskUpdate {"taskId":"99","status":"completed"}
                               → "Task not found", is_error:false, {"success":false,"taskId":"99","updatedFields":[],"error":"Task not found"}
TaskGet {"taskId":"99"}        → {"task":null}
```
- After the delete, TaskList omits #3. TaskList entries carry `owner` when it is set.
- Task 4's file says `blockedBy:["1"]` (and task 1's gained `blocks:["4"]`), but TaskGet and TaskList return `[]`.
  Task 1 was already completed, and TaskList's description says it lists "open task IDs", so resolved blockers look
  hidden. No run blocked a task on an open one, so the cause is unverified.

**Consequence for Plan 5:**
- Create: the id from `tool_use_result.task.id`, the fields from the input (`activeForm` and `metadata` are only there).
- Update: apply only when `success:true`; `is_error` stays false on a failure. Status comes from `statusChange.to`,
  and `deleted` removes the row. Every other name in `updatedFields` takes its value from the same call's input,
  matched by tool_use id, because results can arrive out of order. `addBlockedBy` and `addBlocks` append, with the
  reverse link on the other task.
- Several `in_progress` rows at once are normal.
- A TaskList result is a full snapshot (id, subject, status, owner, open blockers). Resync the whole list from it.

### 9. Checklist store and resume

**Verdict: works.** The CLI keeps each session's list in `~/.claude/tasks/<session id>/<id>.json`. It survives
`--resume`, ids start at `"1"` in each new session, and the history file keeps every main-thread `TaskCreate` and
`TaskUpdate` with its `toolUseResult`, in the same shapes as live (`success:false` and `deleted` included).
- A task file: `{"id":"4","subject":"List all files with ls -la","description":"…","activeForm":"Listing files","owner":"main","status":"pending","blocks":[],"blockedBy":["1"],"metadata":{"note":"x"}}`.
  A deleted task's file is removed, and `.highwatermark` (content `3`) keeps its id from being reused. There is also a
  `.lock`. No `~/.claude/todos/` exists.
- A task file's mtime changes when that task changes, so it could serve as "last updated". `.lock` keeps its creation
  mtime across later reads by a resumed process.
- The checklist session's folder was copied as the fixture folder
  `claude-p5-task-store/e394f11e-2986-470d-b1a0-f1ee960ceabd/` (`1.json`, `2.json`, `4.json`, `5.json`,
  `.highwatermark`, `.lock`).
- After `--resume`, TaskList returned the same list (`claude-p5-checklist-resume.ndjson` + `.sent`). A new session's
  TaskList said "No tasks found" (`{"tasks":[]}`), and its first id was `"1"`
  (`claude-p5-checklist-new-session.ndjson` + `.sent`).
- History: `claude-p5-history-checklist.jsonl` (two processes, two `cost-state` lines).

**Consequence for Plan 5:** at load, the last TaskList result in history is the most complete source, else a replay of
the Task tool results. Neither has tasks a subagent created (section 10). The on-disk store is the most accurate but is
a private CLI path: reading it belongs in ClaudeEngine only, and whether to read it is the owner's call. A "last
updated" time can come from the `timestamp` of the tool result line that last changed the list.

### 10. Checklist from a subagent

**Verdict: partly.** The list is shared: a foreground subagent's `TaskCreate` made task #5 in the main list (the main
TaskList and `5.json` both had it), and ids continue the shared sequence. But the subagent's calls carry no
`tool_use_result`, live or in its transcript, and the parent history file doesn't have them.
- Live, the subagent's user line has only the text result, `"Task #5 created successfully: Subagent task"`.
- The transcript's user lines have no `toolUseResult` key (`claude-p5-history-checklist-subagent.jsonl`).

**Consequence for Plan 5:** no event announces the change. Live, either parse the text (`Task #(\d+) created
successfully: …`) or wait for the next main-thread TaskList. Mark the checklist as possibly stale while a subagent
runs, and resync on the next TaskList. In history, a subagent's tasks show up only through a later TaskList or the
on-disk store.

### 11. Plan name and `rate_limit_event`

**Verdict: works.** `initialize.account.subscriptionType` (`"Claude Max"`) and `get_usage.subscription_type` (`"max"`)
give the plan. `init` has no plan or account field. `rate_limit_event` comes exactly once per process, at the first
API call.
- `initialize.account` also holds `apiProvider`, `email` and `organization`. Only `subscriptionType` was recorded.
- `rate_limit_info`: `status` (`"allowed"`), `resetsAt`, `rateLimitType` (`"five_hour"`), `overageStatus`,
  `isUsingOverage`, `fastWeeklyPace {utilization, resetsAt}`, and `unifiedWindows` with `five_hour` and `seven_day`,
  each `{utilization, resetsAt, status}`. `utilization` is a fraction (0.74) and `resetsAt` is in epoch seconds.
- One event per process in all six processes, right after the first assistant line. No second one came across 8 API
  calls in 3 turns, 19 in 5 turns, or 3 turns 60 s apart, while utilization moved 0.75 → 0.77 between processes. So it
  is not per turn or per API call. A second event on a status change (allowed to warning) is plausible but unverified.

**Consequence for Plan 5:** the engine takes the plan name and never keeps or logs the other `account` fields.
`rate_limit_event` can't keep the windows fresh; `get_usage` can.

### 12. `get_usage`

**Verdict: works.** `{"subtype":"get_usage"}` answers at once, before the first message, with the plan, both windows,
every limit, the CLI's meter thresholds and the live session totals (`claude-p5-get-usage.ndjson` + `.sent`).
`get_settings` and `initialize` carry no limits. It was not on Q2's list: it was found by scanning the binary's strings
for `get_*`, and run because it only reads. No other new control was run.
- Keys: `session`, `subscription_type`, `rate_limits_available`, `rate_limits`, `behaviors`.
- `session`: `{total_cost_usd, total_api_duration_ms, total_duration_ms, total_lines_added, total_lines_removed,
  model_usage}`. All 0 at launch; restored from `cost-state` after `--resume`.
- `rate_limits` has 39 keys, mostly null. `five_hour` and `seven_day` are `{utilization (percent, 76),
  utilization_precise (75.5), resets_at (ISO-8601), limit_dollars, used_dollars, remaining_dollars, locked_reason}`.
  `limits` is a list of `{kind ("session" | "weekly_all" | "weekly_scoped"), group, percent, percent_precise, severity
  ("normal" | "warning"), resets_at, is_active, scope (null or {model:{id, display_name}, surface}), scope_key}`.
  `meter` is `{show_from:70, warning:75, critical:90}`.
- `behaviors` is per-account usage advice that names the owner's plugins and habits. `skip_behaviors:true` and
  `detached:true` were accepted, but it still came back.
- Units differ from `rate_limit_event`: percent and ISO dates here, a fraction and epoch seconds there.
- It answered again after a turn, with updated `session.model_usage`. Mid-turn was not tried, and no call came after an
  edit, so `total_lines_added` as a live Lines figure is unverified beyond the field existing.

**Consequence for Plan 5:** send `get_usage` right after `initialize`, fill the plan name and windows from `limits`
(`percent`, `resets_at`, `severity`), and refresh after each `result` or on a timer while the panel shows. Never show or
log `behaviors`. The CLI's `meter` thresholds or Shuttle's own: a design call. Decoding stays in ClaudeEngine, mapped to
an engine-neutral plan-usage value.

Fixtures, each with a `.sent.ndjson`: `claude-p5-background-bash-output.ndjson`,
`claude-p5-foreground-subagent-activity.ndjson`, `claude-p5-background-subagent-activity.ndjson`,
`claude-p5-stop-foreground-agent.ndjson`, `claude-p5-stop-foreground-bash.ndjson`,
`claude-p5-get-task-output-agent-and-foreground.ndjson`, `claude-p5-subagent-nested-background-bash.ndjson`,
`claude-p5-usage-turns.ndjson`, `claude-p5-checklist.ndjson`, `claude-p5-checklist-resume.ndjson`,
`claude-p5-checklist-new-session.ndjson`, `claude-p5-get-usage.ndjson`. History and disk samples:
`claude-p5-subagent-transcript.jsonl`, `claude-p5-subagent-meta.json`, `claude-p5-history-task-records.jsonl`,
`claude-p5-history-usage.jsonl`, `claude-p5-history-usage-subagent.jsonl`, `claude-p5-history-checklist.jsonl`,
`claude-p5-history-checklist-subagent.jsonl`, and the folder `claude-p5-task-store/<session id>/`.


## Q14. Plan 6 captures: starting from the user's own settings

Chris (2026-12-20): new sessions start from the user's own agent config, read at runtime, never from values built into
Shuttle. These runs used Q13's launch without `--permission-mode`, `--model` or `--effort` (plus
`--allow-dangerously-skip-permissions`), CLI 2.1.352, env cleaned as above, scratch folders `runs/p6c-*`, scripts
`p6c_*.py`, fixtures `claude-p6-*.ndjson` (10 pairs). Each reply was `ok`; no tool ran. `~/.claude/settings.json` was
only read, and only its relevant keys were noted.

1. **Mode:** `initialize.current_permission_mode` is the starting mode, already resolved from every settings source
   (user, project, local, flag, managed). With no settings it is `default` (Manual). `get_settings`'s
   `effective.permissions.defaultMode` is not the live mode: it ignores a refused project bypass and stays put after
   `set_permission_mode` (`claude-p6-no-flags-user-settings`, `-no-user-settings`, `-project-settings`).
2. **Model and effort:** `initialize` has neither. A `get_settings` control sent right after it, before any message,
   answers in 0 to 10 ms with `applied.model` (a resolved id) and `applied.effort`. The first `init` line confirms the
   model and never reports effort. `effective.effortLevel` can be wrong for the running model (Haiku got `medium`
   while it said `high`). The reply's `effective` and `sources` hold the user's whole merged settings (hooks, env,
   rules): decode only the keys needed and never log it.
3. **Effort follows the model silently:** after `set_model` the reply is `{model}` only and no line follows, but
   `get_settings.applied.effort` changes (`claude-p6-set-model-moves-effort`). Ask again after each model change.
4. **Per folder:** a project `.claude/settings.json` changes mode, model and effort before any message. Shuttle must
   read the values back from the session, not from the settings files.
5. **Plan-mode swap:** with `model: haiku` and plan mode, the turn runs on Sonnet 5.5 while `applied.model` and `init`
   still say Haiku; `get_context_usage.model` names the model the request really goes to.
6. **Resume:** the CLI restores the session's last model. Mode comes from settings again and effort is derived afresh
   for that model (`claude-p6-resume-no-flags-switched`). History lines record `permissionMode`, `model` and `effort`.
7. **Bypass:** a project file's `bypassPermissions` is silently ignored (the next source's mode wins); a `--settings`
   one is reported even without `--allow-dangerously-skip-permissions`. A user-file bypass is untested.
8. **Fast:** a project `fastMode: true` shows in `get_settings.effective.fastMode` but `initialize` still says off
   (`sdk_opt_in_required`); only the opt-in control turns it on under `-p`.
9. **Catalog facts:** `initialize.models` (same as `list_models` at any time) gives display names, descriptions, effort
   ids per model, `supportsFastMode`, `supportsAutoMode` and `overflow: true` on the older entries (the CLI's own
   "more models" split). The `default` entry names the account's recommended model, not the user's configured one.
10. **Still not reported:** the permission-mode list (only ids, in `claude --help`: `acceptEdits`, `auto`,
    `bypassPermissions`, `manual`, `dontAsk`, `plan`; the wire spells Manual `default`), mode names and descriptions,
    and effort level names. `get_status` reports the `/status` rows but includes the account's email and organization.

**Consequence:** until `initialize` and `get_settings` answer (0.14 to 0.38 s after spawn), Shuttle's model chip and
mode menu show no value rather than a guess. A value the user picked before the session started still goes out as a
flag. On resume Shuttle keeps passing the last-reported mode and effort, since the CLI restores only the model.

---

## Q15. Plan 7 captures

CLI **2.1.353**. Shuttle's launch as in Q14 (`--permission-mode manual`, `--allow-dangerously-skip-permissions`, hooks
off through `--settings`), `--model haiku`, env cleaned as above, scratch folders `runs/p7a-*`, scripts `p7a_*.py`,
fixtures `claude-p7-*.ndjson` (11 pairs). In the fixtures `rate_limit_event` and `thinking_tokens` lines are dropped,
thinking signatures are `sig`, and lists are cut to a few entries with private names replaced (`example-*`), so list
tokens no longer add up to their category. Each trimmed reply says what was cut in `_trimmed`.

### 1. `get_context_usage`: when it can be asked

**Verdict: works at any time, mid-turn too, and does not disturb the turn.** It can be slow, so never wait on it.
Fixtures: `claude-p7-context-usage`, `-context-usage-mid-turn`, `-context-usage-resumed`,
`-context-usage-200k-and-auto-compact-off`.

| Asked | Answer |
|---|---|
| With `initialize`, before any message | 0.45 to 1.0 s for the first call in a process |
| Between turns | 15 to 40 ms when nothing changed; 0.14 to 0.55 s after a new turn, model or MCP change |
| While text streams, `sleep 5` runs, an approval waits or `/compact` runs | at once, same times |
| After `set_model` | the new model's window: 1,000,000 to 200,000 for Haiku 4.5 and Opus 4.6 |
| Resumed session, before its first message | the whole conversation: the same total as before the exit |

- **Turn untouched:** one `result` per message, no extra `init` or user line, and `sleep 5` still took 5.0 s. Text
  still streaming is not counted.
- **Free and invisible:** `get_session_cost` and the history file's line count were the same before and after 4 calls.
- **It seems to call the token-counting API** and cache the result (inferred from the binary's strings and the times).
  With the network cut it still answered, in 1.8 s: the rows that could be compared were within 2%, and no field says
  that they are estimates.
- **One slow answer:** 1 of 29 first calls took 20.7 s, and a second call sent meanwhile came back 0.3 s after it.
  The turn went on normally, and the process stayed up for the answer though stdin had closed 13 s before. Five reruns
  took 0.4 to 0.6 s; the cause is unknown.
- **Numbers move at the start.** Asked at once: 28,153. Five seconds later: 35,203, because MCP servers had connected.
  After the first turn: 38,215, which is exactly the last request's `input + cache_creation + cache_read` tokens, so
  the last reply's own tokens join the total one turn later. Before the first turn, and after `/compact` until the next
  turn, the total is an estimate (here 2,000 to 3,000 too low).
- After `/compact` the reply gains `lastCompactedAt` (ms). The total was 37,998, not `compact_boundary`'s
  `post_tokens` (12,915), which leaves out the baseline.

**Consequence:** ask after `initialize`, after each `result`, after a model change, and when the popover opens, mid-turn
included. Keep one request in flight, show the last numbers meanwhile, and allow 30 s before giving up.

### 2. The full `get_context_usage` reply

**Verdict: works.** `claude-p7-context-usage` has every key except `lastCompactedAt`.
- `categories[]` `{id, name, tokens, color, kind, isDeferred?}`. `kind` is one of `used`, `deferred`, `buffer`, `free`.
  Ids: `system_prompt`, `system_tools`, `mcp_tools`, `mcp_instructions`, `custom_agents`, `memory_files`, `skills`,
  `messages` (used); `mcp_tools_deferred`, `system_tools_deferred` (deferred); `autocompact_buffer` (buffer);
  `free_space` (free). An empty category is left out. `color` is a terminal theme name, no use to Shuttle.
- `totalTokens` is the sum of the `used` rows. Deferred rows (115,149 tokens here) are **not** in the window.
  `percentage` is `totalTokens / maxTokens`, rounded to a whole number.
- `maxTokens` and `rawMaxTokens` were equal in every reply, so which one `percentage` divides by is unknown. An
  `autoCompactWindow` setting of 200,000 lowered both on a 1M model, so they are the window in force, not the model's
  own.
- `autoCompactThreshold` was the window minus 33,000. With auto-compact off (`autoCompactEnabled:false`, or
  `DISABLE_AUTO_COMPACT=1`) `isAutoCompactEnabled` is `false`, the key `autoCompactThreshold` is missing, and the
  buffer row becomes `compact_buffer`, "Compact buffer", 3,000. Haiku 4.5 has no buffer row while auto-compact is on.
- `memoryFiles[]` `{path, type, tokens}` (`User`, `Project`) · `agents[]` `{agentType, source, path, tokens}` ·
  `mcpTools[]` `{name, serverName, tokens, isLoaded}` · `mcpInstructions[]` `{serverName, tokens}` ·
  `skills` `{totalSkills, includedSkills, tokens, skillFrontmatter[] {name, source, tokens, path?, pluginName?,
  pluginId?}}`. Each list adds up to its category; for `mcpTools`, `isLoaded:true` adds up to `mcp_tools` and the rest
  to `mcp_tools_deferred`.
- `skillFrontmatter` also holds custom command files. `source` is `userSettings`, `projectSettings`, `plugin`,
  `syncedSkills` or `built-in` (no `path`).
- `slashCommands` `{totalCommands, includedCommands, tokens}` has counts only. `messageBreakdown` has seven token sums
  plus `toolCallsByType` and `attachmentsByType`; its `attachmentTokens` covers the baseline too, so it does not add up
  to `messages`. `gridRows` is the terminal's 10 × 20 grid. `apiUsage` is the last request's usage (`null` before
  one). `toolSearch` and `autocompactSource` are internal.

**Consequence:** the popover decodes `categories`, `totalTokens`, `maxTokens`, `percentage`, `model`,
`autoCompactThreshold?`, `isAutoCompactEnabled`, `mcpTools`, `memoryFiles`, `agents` and `skills.skillFrontmatter`, all
optional. List `used` rows as the table, show deferred rows apart ("loaded on demand"), and mark or fold MCP tools with
`isLoaded:false` (130 of 132 here). Skip `gridRows`, `color`, `messageBreakdown`, `toolSearch` and `autocompactSource`.

### 3. Removing an extra folder

**Verdict: only folders added by `apply_flag_settings` can be removed that way. This corrects Q12 §5.** Each case was
checked with the next `init` and with a Read of a fresh file in B1, in mode `default`.

| B1 came from | Then sent | B1 |
|---|---|---|
| `apply_flag_settings [B1,B2]` | `[B2]`, or `[]` | **gone:** the Read prompts (`claude-p7-remove-folder-applied`) |
| `--add-dir B1 --add-dir B2` | `[B2]`, or `[]` | **stays** (`claude-p7-remove-folder-launch-flag`) |
| `--add-dir B1`, then `[B1,B2]` | `[B2]` | **stays** |
| `--settings` with both folders | `[B2]` | **stays** |
| project `.claude/settings.json` | `[B3]`, or `[]` | **stays** (`claude-p7-remove-folder-project-settings`) |
| `--add-dir`, process ended | `--resume <id> --add-dir B2` | **gone:** the Read prompts |

- After `[B2]` over `--add-dir`, `get_settings` says `[B2]` while B1 is still open: only `init` is right there.
- For a project-settings folder it is the other way round: `init.additional_directories` was `[]` while the folder was
  open. Only `get_settings` `effective.permissions.additionalDirectories` (and `sources[]`) shows it.
- An approval answer with `updatedPermissions [{"type":"removeDirectories","directories":[B1],"destination":"session"}]`
  did remove an `--add-dir` folder and a project-settings folder for the session, and left the file alone. It needs a
  waiting approval, and no control does the same (`remove_directory` is for cloud mounts, like `add_directory`).
- `--add-dir` also loads the folder's `.claude/skills`; a folder added by `apply_flag_settings` does not.

**Consequence:** the cheapest removal is one `apply_flag_settings` with the shorter list, about 20 ms, but only if
Shuttle passes **no** folder as `--add-dir` and sends the list right after `initialize` in every process, resumes
included. The price is the folder's own skills. If Shuttle keeps `--add-dir`, removing one of those folders means
ending the process while idle and `--resume` without the flag (not tried with background work running). Show a
project-settings folder as set by the project, with no remove button.

### 4. A background command that ends while the session is idle

**Verdict: works, and `result.origin.runId` names the task.** `claude-p7-background-end`:
```
 1.285 background_tasks_changed [b50jkkgaz] · task_started {task_id:"b50jkkgaz", run_id:"0mxxhx79g-98846127", …}
 1.752 result (the user's turn ends)
 9.311 task_updated {task_id, run_id, patch:{status:"completed", end_time}}
 9.312 task_notification {task_id, run_id, tool_use_id, status, output_file, summary, duration_ms}
 9.312 background_tasks_changed []
 9.332 init (no user_message_uuids) · status "requesting" (no user_message_uuids)
10.663 assistant text
10.665 result {"origin":{"kind":"task-notification","producer":"session-task","runId":"0mxxhx79g-98846127"}, …}
```
- `runId` equals the `run_id` on `task_started`, `task_updated` and `task_notification`. The live stream has no user
  line for the notification and no `command_lifecycle`. A turn from a user message has `user_message_uuids` on its
  `init` and `result`; an agent-started turn has neither. So the owner is known at `init`, the task only at `result`.
- History: the notification's user line has the same `origin.runId` and `turnOrigin:"task_notification"`.
- A failed command (`exit 3`) gives the same lines with `status:"failed"` and "failed with exit code 3" in `summary`.

| Two commands end | Follow-up turns |
|---|---|
| 0.7 s or 1.4 s apart (`claude-p7-background-end-two`) | two, one after the other, each with its own `runId` |
| 2 ms apart (`claude-p7-background-end-together`) | two `init`/`result` pairs, one reply (see below) |
| one, while the user's turn runs a tool | none: the notification joins that turn |

Ending together, the first `result` is empty (`num_turns:0`, `result:""`) and the second turn's text covers both.

**Consequence:** post "background task finished" from `task_notification`, not from the follow-up turn. An `init`
without `user_message_uuids` opens an agent-started turn; use `result.origin.runId` to link it to the task row, and
drop a follow-up turn whose `result` has `num_turns:0` and no text.

### 5. Version, `/status`, `/memory` and command kinds

**Verdict: works; one field is missing.** `claude-p7-command-kinds`.
- **Version:** `claude --version` prints `2.1.353 (Claude Code)` and a newline, exit code 0, nothing on stderr, in 8 to
  13 ms (60 ms the first time). `initialize` and every `init` have `claude_code_version:"2.1.353"`.
- **`/status`, `/memory`** (and `/help`, `/permissions`) still answer ``/status isn't available in this environment.``
  with `num_turns:0`, and are still not in the `initialize` command list, by name or alias.
- **Kinds:** no `initialize.commands` field tells a skill from a command file. `init.skills` does: a project skill is in
  it, a `.claude/commands` file is not. 104 commands on this machine, 4 of them the scratch project's:

| Kind | Count | How to tell |
|---|---|---|
| Built in | 55 | `builtin:true` (one also has `source:"workflow"`); 21 of them are in `init.skills` |
| User | 5 | `source:"user"`, all skills |
| Project | 4 | `source:"project"`: 2 skills (one hidden from the model), 2 command files |
| Synced from claude.ai | 18 | `source:"synced"`; 12 have a bare name here and `<plugin>:<name>` in `init` |
| Plugin | 22 | **no** `source` and no `builtin`, name `<plugin>:<name>`: 21 skills, 1 command file |

- `get_context_usage` `skillFrontmatter[].path` tells them apart too (`…/SKILL.md` or `…/commands/….md`), before the
  first message, but leaves out skills the model may not run (`disable-model-invocation: true`).
- `descriptionEnding` is the suffix the CLI adds to `description` (` (user)`, ` (project)`, ` (claude.ai sync)`).

**Consequence:** group the slash menu by `builtin`, then `source`, then a `:` in the name for plugins. Strip
`descriptionEnding` from the description. Label something "Skill" only once an `init` has arrived. Read the version from
`initialize`; run `claude --version` only when no session is live. Keep hiding `/status` and `/memory`.

---

## What the current decoder (Plan 1) does with these lines

From `Packages/Sources/ClaudeEngine/Wire/`:
- **Ignored today (fine for Plan 1, needed later):** `control_request` (`can_use_tool`), `control_cancel_request`,
  `control_response`, `command_lifecycle`, `system/status`, `system/permission_denied`, `system/task_progress`, and
  `init` lines after the first. A new `init` comes before every turn, including the CLI's follow-up turns.
- **Mis-handled later:**
  - subagent `assistant`/`user` lines (`parent_tool_use_id` set) are treated as main-thread lines (Q4);
  - `background_tasks_changed` ends running foreground subagents (Q4);
  - foreground and subagent-owned commands become panel rows (Q4);
  - an interrupt shows as a failure (Q9);
  - a message queued mid-turn that gets its own turn (Q3) opens that turn as `.turnStarted(.agent)`.
    `userMessageSent()` returns nothing while a turn is open, so the turn is credited to the agent, not to the user;
  - `errors` text is dropped (Q9).
- **Already right:** `killed` and `stopped` both map to stopped. A `result` always closes the turn. `is_error` drives
  failure.
