# Spike: the Codex app-server (Plan 6)

CLI: `codex-cli` 0.179.0 at `/opt/homebrew/bin/codex`. Date: 2026-12-20. Every verdict below comes from a real run of
`codex app-server` over stdio, one process per run (no daemon, no proxy), spawned by a throwaway Python harness in its
own process group, in a scratch folder under `.superpowers/spikes/runs/p6a-*` or `runs/p6b-*`, against the real
`~/.codex` (no `CODEX_HOME`, no copied auth). Every `ANTHROPIC_*`, `CLAUDE*` and `MCP_*` variable was removed from the
child's env. `initialize` sent `clientInfo.name: "shuttle-capture"` and `experimentalApi: true` unless noted. Two
capture agents ran in parallel: A (conversation and control) and B (catalog, history, account, undo, background work,
commands); a controller run checked stopping one background command. The model was `gpt-6-luna` at `low` unless a
section names another. Values from `config/read` or an omitted-params `thread/start` are this machine's config, not
Codex defaults.

Fixtures are in `Packages/Tests/CodexEngineTests/Fixtures/` (70 files: 40 from A, 29 from B, 1 from the controller).
Each line is `{"dir":"client"|"server","t":<ms since spawn>,"msg":<JSON-RPC message>}`, in wire order, except
`codex-history-rollout.jsonl` and `codex-history-revert-segment.jsonl`, which are rollout files. Citations read
`file.jsonl:line`. Scrubbing: home paths are `/Users/user` in values and keys; hostnames, user and account ids,
`installationId` and `creator_*` fields are replaced (a grep found no unredacted `accountId`); `planType` is
`"unknown"` in A's fixtures and real in B's; `config/read` keeps key names but private subtrees (`mcp_servers`,
`projects`, `notify`, `hooks`, …) are `"<scrubbed>"`; model text that echoed private instructions is replaced, with
deltas still concatenating to the completed text. `mcpServer/startupStatus/updated` and `turn/moderationMetadata` are
dropped everywhere except `codex-initialize.jsonl`; B also drops `remoteControl/status/changed`. The engine ignores all
three.

Hygiene:
- Every app-server and its descendants (the configured MCP servers, the `notify` program) were recorded by PID. After
  the last run none was alive. No `claude` or Codex app process was touched.
- `~/.codex/config.toml` gained two `trust_level = "trusted"` entries: the Shuttle repo and `runs/p6b-cmds`. Chris
  decided to keep both (C2).
- `acceptWithExecpolicyAmendment` wrote one `prefix_rule` to `~/.codex/rules/default.rules` (C7). A removed exactly
  that line; the file is byte-identical to the copy taken before.
- Scratch threads were archived (reversible) by A's and B's cleanup runs, except two B kept as the rollout fixtures'
  sources and one the delete test removed. Threads with no turn and ephemeral forks have nothing to archive.

## Summary

| # | Topic | Verdict |
|---|-------|---------|
| C1 | initialize | ~35 ms; `experimentalApi:true` is required, and refusals without it are explicit |
| C2 | Thread start, resume, defaults | response is the effective settings; omitted params take the config's values |
| C3 | Per-turn settings, modes | overrides are sticky and reported; profiles and modes named, never described |
| C4 | Items and streaming | `item/started`/`item/completed` pairs; early output is not streamed; reasoning empty |
| C5 | Token usage and context | `total` cumulative and includes cached input; `last` is the context size |
| C6 | Steer, queue, interrupt | steer joins the turn; queue starts a new one; interrupt leaves commands running |
| C7 | Approvals | command and file requests; all four answers work; one answer writes a persistent rule |
| C8 | Plan mode and questions | `plan` item; questions are async messages answered with `toolOutput` |
| C9 | Lifecycle and errors | closing stdin kills everything; resume keeps settings; errors are `-32600` |
| C10 | Attachments, extra folders | `localImage` works; `runtimeWorkspaceRoots` works in place |
| C11 | Models | `model/list` has everything but a current/older flag and the context window |
| C12 | History | `thread/list {cwd}` and `thread/turns/list` suffice; archive is reversible |
| C13 | Plan usage | read once, then unprompted updates after every model response |
| C14 | Undo | `thread/revert` touches history only; fileChange items reverse-apply |
| C15 | Background, subagents | background commands are open items; one can be terminated; subagents stream inline |
| C16 | Commands and skills | no command list; skills are per cwd; a few commands have methods |
| C17 | Other methods | fork (ephemeral side chat), goals, feature list |
| C18 | Still hard-coded | profile pairing and descriptions, model split, window wording, command table |
| C19 | Open questions | reasoning, blocking questions, auto-review denial, trust writes, and others |

## C1. initialize and the experimental API

**Verdict: works.** Ready in ~35 ms (134 ms cold). One request, one `initialized` notification, then three unprompted
notifications. `experimentalApi:true` is needed for most of what Shuttle uses.

`codex-initialize.jsonl:1-6`:
```
>> {"id":1,"method":"initialize","params":{"clientInfo":{"name":"shuttle-capture",…},
    "capabilities":{"experimentalApi":true}}}
<< {"id":1,"result":{"userAgent":"shuttle-capture/0.179.0 (Mac OS 27.3.0; arm64) …","codexHome":"/Users/user/.codex",
    "platformFamily":"unix","platformOs":"macos"}}
>> {"method":"initialized"}
<< remoteControl/status/changed · account/updated {"authMode":"chatgpt",…} (~0.5 s later) · skills/changed {}
```
- The CLI version is only inside `userAgent`, and there is no command list (C16). `clientInfo.name` is stored as each
  thread's `originator`. `mcpServer/startupStatus/updated` comes per thread, after `thread/start`.
- Without the capability (`codex-initialize-no-experimental.jsonl`) each experimental use fails with `-32600`, e.g.
  `collaborationMode/list requires experimentalApi capability`; the same for `thread/start.permissions` and
  `turn/start.collaborationMode`. `permissionProfile/list` works either way.
- The schema in `.superpowers/spikes/codex-schema/` is the stable one and lacks `collaborationMode`, `permissions`,
  `thread/settings/update`, `thread/queue/*`, `thread/backgroundTerminals/*` and about 90 more.
  `codex app-server generate-json-schema --experimental` has them.

**Consequence:** send `experimentalApi:true`, decode against the experimental schema, and ignore unknown
notifications. `account/updated` and `account/rateLimits/updated` arrive on every connection unasked.

## C2. Thread start, resume, and defaults from config/read

**Verdict: works, and fully dynamic.** The `thread/start` response is the effective settings snapshot, with the thread
id and rollout path, before any turn. With model, effort, policies and tier omitted, the thread takes the user's config.
`config/read` gives the same values with their sources, and rereads the files on every call.

Params that matter: `cwd`, `model`, `serviceTier`, `sandbox` (`read-only|workspace-write|danger-full-access`) or
`permissions` (a profile id, experimental), `approvalPolicy` (`untrusted|on-request|never|{granular…}`),
`approvalsReviewer` (`user|auto_review`), `config` (free-form overrides), `ephemeral`, `runtimeWorkspaceRoots`.
There is no `effort` and no `collaborationMode` on `thread/start`.

Response with everything omitted (`codex-config-read-omitted-defaults.jsonl:12`, trimmed):
```
{"thread":{"id":"01a29537-…","sessionId":<same>,"path":"/Users/user/.codex/sessions/2026/12/20/rollout-…-<id>.jsonl",
  "status":{"type":"idle"},"model":"gpt-6.3-astra","reasoningEffort":"medium","historyMode":"paginated","turns":[],…},
 "model":"gpt-6.3-astra","serviceTier":"default","approvalPolicy":"never","approvalsReviewer":"user",
 "sandbox":{"type":"dangerFullAccess"},"activePermissionProfile":null,"multiAgentMode":"explicitRequestOnly",…}
```
- `thread/started` follows. `thread/settings/updated` is sent only when a turn or settings update changes something.
  `thread/status/changed` goes `idle → active → idle` around each turn, with `activeFlags:["waitingOnApproval"]`
  while an approval is pending. An invalid model is accepted here and fails at the first turn (C9).
- `config/read {cwd, includeLayers}` (`codex-config-read-omitted-defaults.jsonl:6-8`) returns 120 keys, among them
  `model`, `model_reasoning_effort`, `approval_policy`, `approvals_reviewer`, `sandbox_mode`, `service_tier`,
  `profiles` and `permissions`. `origins` maps each dotted key to its layer and a `version` hash; a key with no origin
  is a built-in default. Layers seen: `user`, `system`; the schema adds `project`, `mdm`, `enterpriseManaged`.
- Live re-read (`codex-config-read-layers-live.jsonl`): a scratch project `.codex/config.toml` (luna, `low`) showed as
  `origins.model = {name:{type:"project",…},version:"sha256:…"}`, and a thread started there with nothing set got
  luna/`low`. After the file was edited, the same process returned the new values, and the next `thread/start` used
  them. Shown for a project layer in a trusted folder only; the user layer's re-read is inferred.
- Resume with only `{threadId, excludeTurns:true}` restores the thread's last model, effort, approval policy, sandbox
  and collaboration mode, not the config's (`codex-resume-settings-persisted.jsonl`). A fork without `model` does the
  opposite: it takes the config's default model (C17).
- Trust writes: B's only scratch folder with its own `.git` (`runs/p6b-cmds`) opened with a `configWarning` that its
  `.codex` was ignored "until the project is trusted", and was trusted afterwards. So `thread/start` in an untrusted
  git root appears to trust it. A's runs, all inside the Shuttle repo, wrote nothing. The reports disagree on the
  16:01:27 write: A matches it to B's cleanup run; B says that run made no `thread/start`. Not reproduced.

**Consequence:** a new Codex session omits model, effort, tier and policies on `thread/start` unless the user picked
one, and reads the effective values from the response. A picker can call `config/read {cwd}` to show the starting
values per folder (cheap; `version` says whether anything changed). Shuttle cannot choose the thread id, so Codex
ignores `SessionRequest.newSessionID`; `.sessionStarted` can be sent when `thread/start` answers. Starting a thread may
add a trust entry to the user's `config.toml`, as the Codex app does.

## C3. Per-turn settings and modes

**Verdict: works.** Every override on `turn/start` (`model`, `effort`, `summary`, `serviceTier`, `approvalPolicy`,
`sandboxPolicy`, `approvalsReviewer`, `collaborationMode`, `cwd`, `runtimeWorkspaceRoots`) applies to this turn and
all later ones, and `thread/settings/updated` reports the new effective settings before the `turn/start` response.
`serviceTierForTurn` is the only one-turn override and reports nothing. `thread/settings/update` changes the same
settings between turns.

`codex-turns-settings-per-turn.jsonl`:
- Turn 2 sent `model:"gpt-5.6-luna", effort:"medium"` → line 60 `thread/settings/updated {threadSettings:{model,
  effort, summary, collaborationMode, approvalPolicy, approvalsReviewer, sandboxPolicy, serviceTier, cwd, …}}`.
- Turn 3 sent nothing: no notification, same settings. Turn 4 `serviceTierForTurn:"priority"`: no notification.
  `thread/settings/update {model, effort}` → `{}` then `thread/settings/updated` (lines 102-106).
- Turn 5 `sandboxPolicy:{type:"readOnly"}, approvalPolicy:"on-request"` was reported, and the next `touch` asked for
  approval (line 114). The mode really changes in place.
- Fast mode is service tier `priority`, sticky; `serviceTier:null` returns to `"default"`
  (`codex-image-extra-folders-fast-tier.jsonl:63-64`). `turn/started` and `turn/completed` never name the model.

What the server names about modes:
- `permissionProfile/list {cwd}` → `[{id:":read-only",description:null,allowed:true},{id:":workspace",…},
  {id:":danger-full-access",…}]`. `thread/start {permissions:<id>}` sets only the sandbox half and
  `activePermissionProfile`; `approvalPolicy` stays the config's. `:workspace` gave `networkAccess:false`, while
  `sandbox:"workspace-write"` took the config's `network_access=true`. User-defined profiles would be listed too.
- `collaborationMode/list` → `[{name:"Plan",mode:"plan",model:null,reasoning_effort:"medium"},{name:"Default",…}]`.
- Clarc's approval/sandbox/reviewer triples are accepted and echoed back unchanged, with no name. Every
  `description` is `null`; the TUI's labels ("Read Only", "Full Access", "Custom permissions", …) are binary strings.

Clarc's five modes, as observed (`codex-permission-profiles-and-modes.jsonl`, `codex-mode-*`): default (read-only /
on-request / user) runs commands in the sandbox first, where they fail with "Command denied by sandbox", and prompts
only when the model escalates or patches; acceptEdits (workspace-write / on-request / user) prompts only outside the
workspace; auto (same with `auto_review`) never asks the user (C7); plan (read-only / never + plan mode) never prompts
(C8); bypass (danger-full-access / never) writes anywhere unasked.

**Consequence:** model, effort, fast and permission changes are "send with the next `turn/start`", or
`thread/settings/update` at once. Emit `.modelChanged`, `.effortChanged`, `.fastModeChanged` and
`.permissionModeChanged` from `thread/settings/updated`, never from what Shuttle sent. The mode menu's entries and
current state come from the server; descriptions and the approval half do not (C18). A triple that matches no entry
shows as a custom mode named from its values, kept until the user picks another.

## C4. Items and streaming

**Verdict: works.** Every unit of work is an `item/started` … `item/completed` pair keyed by `item.id`. Text streams
as `item/agentMessage/delta`, command output as `item/commandExecution/outputDelta`, the checklist as
`turn/plan/updated` (only when `update_plan` is enabled). Reasoning items arrived empty in every run.

`codex-turn-command-edit-plan.jsonl` (luna `high`, `config:{"tools":{"update_plan":{"enabled":true}}}`):
```
16  item/started {item:{type:"agentMessage",id:"msg_…",text:"",phase:"commentary"}} + agentMessage/delta {itemId,delta}
35  turn/plan/updated {turnId,explanation:null,plan:[{step:"Run the counter command",status:"inProgress"},…]}
38  item/started {item:{type:"reasoning",id:"rs_…",summary:[],content:[]}}          (completes still empty)
40  item/started {item:{type:"commandExecution",id:"exec-…",command:"/bin/zsh -lc '…'",processId:"70649",
                 source:"unifiedExecStartup",status:"inProgress",commandActions:[{type:"unknown",command}]}}
41  item/commandExecution/outputDelta {itemId,delta:"tick 2\n"} … then item/completed {aggregatedOutput,exitCode:0}
53  item/started {item:{type:"fileChange",changes:[{path,kind:{type:"update",move_path:null},diff:"@@ -1,2 +1,2 @@…"}]}}
54  item/completed {…status:"completed"} then turn/diff/updated {turnId,diff:"diff --git a/… b/…"}
118 turn/completed {turn:{status:"completed",error:null,items:[<final answer only>],itemsView:"summary",durationMs}}
```
- A command's `item/started` arrives after it has begun; output from before that is never sent as a delta, and fast
  commands get no deltas at all. `aggregatedOutput` is the truth. `commandActions[].type` classifies commands
  (`listFiles`, `read`, `search`, `unknown`).
- `agentMessage.phase` is `"commentary"` or `"final_answer"`. `turn/completed.turn.items` holds only the final answer.
- `turn/diff/updated` is the turn's cumulative git diff, with paths relative to the git root, not the cwd.
- A command that writes a file is a `commandExecution`; only `apply_patch` edits are fileChanges.
- `update_plan` is off by default for luna and astra here; `{"update_plan":true}` is rejected ("expected struct
  UpdatePlanToolConfig"). `item/fileChange/outputDelta` and `patchUpdated` never arrived.
- Reasoning items were empty (luna high, astra high) or absent (astra medium; B's luna low and medium), even with
  `summary:"detailed"`. A fileChange's `item/started` comes before the write; the gap depends on the mode (C14).

**Consequence:** `.toolCall` on `item/started` (commandExecution → command with `commandActions`; fileChange → edit
with hunks from `changes[].diff`, which for `add` is raw content), `.toolResult` on `item/completed` (`failed` or
`declined` → error or denied). `.assistantText` from deltas with the item id as `messageID`. `.checklist` from
`turn/plan/updated`, keyed by index, only if Shuttle enables `update_plan`. Render nothing for an empty reasoning item.

## C5. Token usage and context

**Verdict: works.** `thread/tokenUsage/updated` comes once per model call, the last about 15 ms before
`turn/completed`. `total` is the thread's running sum, across processes; `last` is the latest call, so it is the
current context size. `cachedInputTokens` is part of `inputTokens`, and `reasoningOutputTokens` part of
`outputTokens`.

```
{"threadId","turnId","tokenUsage":{
  "total":{"totalTokens":138168,"inputTokens":137643,"cachedInputTokens":116955,"cacheWriteInputTokens":0,
           "outputTokens":525,"reasoningOutputTokens":39},
  "last":{"totalTokens":21545,"inputTokens":21500,"cachedInputTokens":16093,…},"modelContextWindow":258400}}
```
- Each one is followed by `account/rateLimits/updated` (C13). `thread/resume` on a new process sends the old `total`
  at once, and the next turn continues it (`codex-resume-omitted-defaults.jsonl:9,22`,
  `codex-resume-token-usage.jsonl:10`).
- Turns in history carry `durationMs` but no tokens; per-turn numbers exist only in rollout files (C12).
  `account/usage/read {threadId}` returned `threadUsage: null`.

**Consequence:** context meter = `last.totalTokens / modelContextWindow`. Per-turn `TurnUsage` = `total` at
`turn/completed` minus `total` at `turn/started`, mapped as `inputTokens − cachedInputTokens` → `inputTokens`,
`cachedInputTokens` → `cacheReadTokens`, `cacheWriteInputTokens` → `cacheCreationTokens`. Without the subtraction
cached input counts twice. On reopen, session Tokens and Cache hit come from the resume replay; per-turn rows stay
unknown.

## C6. Steering, queueing, interrupt

**Verdict: works, with one trap.** `turn/steer` adds input to the running turn. A `turn/start` sent mid-turn does the
same and returns the running turn's id. `thread/queue/add` queues a message that the server starts as a new turn
itself. `turn/interrupt` ends the turn at once but does not stop a running command.

`codex-steer-midturn-queue.jsonl`:
```
18  >> turn/steer {expectedTurnId:"wrong-turn-id"} → -32600 "expected active turn id `wrong-turn-id` but found `…`"
20  >> turn/steer {expectedTurnId:<running>,input} → {"turnId":<same>}; the userMessage item follows in 3 ms
69  >> turn/steer after the turn ended → -32600 "no active turn to steer"
105 >> thread/queue/add {clientUserMessageId:"p6a-queued-1",input} → {queuedSubmission:{id,input,…}}
108 << thread/queue/changed; when the turn ends: turn/started (no request), userMessage {clientId:"p6a-queued-1"}
```
`clientUserMessageId` on `turn/start`, `turn/steer` or `thread/queue/add` comes back as `userMessage.clientId`.

Interrupt:
- `turn/interrupt` → `{}`, then `turn/completed {status:"interrupted",items:[]}` in ~15 ms. A wrong turn id or no
  turn is `-32600`. An interrupted message item never completes.
- A running command keeps running. `codex-interrupt-command-completes-late.jsonl`: `sleep 6` interrupted at 1.5 s,
  `turn/completed` at t=4177, then `item/completed {status:"completed",exitCode:0}` with the old `turnId` at t=8509.
  B saw the same (`codex-interrupt-foreground-continues.jsonl:22-23`). `thread/backgroundTerminals/list` shows the
  command before and after (`codex-interrupt-leaves-background-terminal.jsonl`), and `/clean` kills it. Stored history
  shows the interrupted command as `status:"failed"`.
- With an approval pending (`codex-interrupt-while-approval-pending.jsonl`): item `declined`, turn `interrupted`, then
  `serverRequest/resolved {requestId:0}`. A late answer draws nothing.

**Consequence:** `acceptsInputMidTurn: true`; send `turn/steer` with the running turn id and `clientUserMessageId =
UserInput.id`, so the echo maps to `.userMessage(id:)`. Queueing would need `MessageDelivery.queued` and a turn Shuttle
did not start. `canInterrupt: true`. On `turn/completed interrupted` the engine closes open message rows itself and
still accepts a late `item/completed` for the old turn. To make Stop stop a command, follow `turn/interrupt` with
`thread/backgroundTerminals/terminate` for that item's `processId` (C15).

## C7. Approvals

**Verdict: works.** Requests arrive for `item/commandExecution/requestApproval` (when the model asks to escalate),
`item/fileChange/requestApproval` (a patch outside the writable area) and, behind an off-by-default feature,
`item/permissions/requestApproval`. Each is a JSON-RPC request with an integer id from 0 per connection, preceded by
the item's `item/started`, answered `{"decision":…}`, and followed by `serverRequest/resolved`. The blocking
`item/tool/requestUserInput`, MCP elicitation and the legacy approval requests never arrived.

Command request (`codex-approval-command-accept.jsonl`):
```
{"method":"item/commandExecution/requestApproval","id":0,"params":{"kind":"command","itemId":"exec-…",
 "reason":"May I create the required a1.txt file in the workspace?","command":"/bin/zsh -lc 'touch a1.txt'","cwd",
 "commandActions":[…],"proposedExecpolicyAmendment":["touch","a1.txt"],"availableDecisions":["accept",
 {"acceptWithExecpolicyAmendment":{"execpolicy_amendment":["touch","a1.txt"]}},"cancel"],…}}
```
The file request has no diff (`{itemId,startedAtMs,reason:null,grantRoot:null}`,
`codex-approval-file-change-accept-held.jsonl:19`); the changes are in the `item/started` at line 17. The permissions
request (`codex-approval-permissions-request.jsonl:21`) asks for e.g. `{network:{enabled:true}}` and is answered
`{permissions:<granted subset>,scope:"turn"|"session"}`.

| Answer | Result |
|---|---|
| `accept` | runs; the same command in the next turn asks again (`codex-approval-command-accept-asks-again.jsonl`) |
| `acceptForSession` | not in `availableDecisions` but honoured; the same command later and next turn runs unasked |
| `decline` | not listed but honoured; item `declined`, turn continues (the model retried once) |
| `cancel` | item `declined`, then `turn/completed interrupted` |
| `acceptWithExecpolicyAmendment` | runs; appends a rule to `~/.codex/rules/default.rules`: persistent, all sessions |
| file `accept` / `acceptForSession` | held 2.5 s: written ~45 ms after the answer / the next patch runs unasked |
| file `decline` / `cancel` | item `declined`, turn continues / no `item/completed`, turn `interrupted` |

Auto-review (`codex-mode-auto-review.jsonl`, `-escalated.jsonl`): escalations go to a reviewer, never to the user.
`item/autoApprovalReview/started {targetItemId, action}`, then 3-7 s later a `guardianWarning` ("Automatic approval
review approved (risk: low, …)") and `item/autoApprovalReview/completed {review:{status:"approved",riskLevel,
rationale,…}}`. Every escalation seen was approved; one approved `rm -rf ../…` still failed in the sandbox.

**Consequence:** `toolCallID` = `itemId`, request id = the JSON-RPC id. `.allow` → `accept`, `.allowForSession` →
`acceptForSession`, `.deny(interrupt:false)` → `decline`, `.deny(interrupt:true)` → `cancel`. The engine keeps items by
id so a file request can show its diff. `serverRequest/resolved` for an unanswered request → `.approvalWithdrawn`. The
amendment is a persistent, global rule; the contract has no decision for that, and "for this session" wording belongs
only to `acceptForSession`. Auto-review progress has no contract event.

## C8. Plan mode and questions

**Verdict: works.** Plan mode is `collaborationMode:{mode:"plan",settings:{model,reasoning_effort,
developer_instructions:null}}` on `turn/start`, sticky; `settings.model` is required and overrides the turn's model.
The plan is a `type:"plan"` item streamed by `item/plan/delta`, and the turn ends normally. There is no approval
request. Questions arrive as an async `agentMessage`, not as a server request.

- `codex-plan-mode-answer-then-plan-item.jsonl:17-18`: `item/completed {type:"agentMessage",id:"call_…",
  delivery:"async",questions:[{title:"Greeting word",options:["Hello","Hi","Howdy"]},…],text:…}`, then
  `turn/completed completed`. The tool, `request_user_input_async`, returns `{"accepted":true}` to the model at once,
  so the turn is over when the question shows. The next turn (plain answer text) streamed `item/plan/delta` x108 and
  completed `{type:"plan",text:"# Add a Greeting Script\n\n## Summary…"}` (lines 52-161).
- Answer as a tool output (`codex-plan-question-answered-by-tool-output.jsonl`): `turn/start {input:[],
  toolOutput:{name:"request_user_input_async",output:"Greeting word: Howdy"}}` → a `functionCallOutput` item; the
  model used it. `toolOutput` cannot be combined with non-empty `input`.
- On astra the question was async too, and the plan followed in the same turn without waiting
  (`codex-astra-tools-and-plan-question.jsonl`). A turn without `collaborationMode` stays in plan mode;
  `{mode:"default"}` leaves it (`codex-plan-mode-async-questions-and-mode-switch.jsonl`).
- `thread/prepareApprovedPlan {threadId,markdown}` → `{"prompt":"Implement the plan."}`; empty markdown → `-32600`.
- The TUI's handoff choices ("Yes, implement this plan", "Yes, clear context and implement", "No, stay in Plan mode",
  …) are binary strings; their wiring is inferred, not observed.

**Consequence:** the engine builds `ApprovalRequest.Kind.plan` itself from a completed `plan` item, with three
choices: implement (switch to default and send "Implement the plan."), implement in a fresh thread
(`prepareApprovedPlan`), keep planning. Async questions map to `.questions` with the options as labels; the answer is
sent as `turn/start` with `toolOutput`. The question card must stay answerable after its turn ended, and a normal
message answers it too.

## C9. Lifecycle and errors

**Verdict: works.** Closing stdin ends the app-server in 20-40 ms, idle or mid-turn, and kills running commands and MCP
children with no `turn/completed` (`codex-stdin-close-mid-turn.jsonl`). B saw background terminals gone "within 3 s";
the two figures agree. `thread/unsubscribe` → `{status:"unsubscribed"}`; the thread stays loaded and a later turn
runs, but the connection then gets only `thread/status/changed`. `thread/closed` never came.

- Resume without `excludeTurns` returns full items and a `deprecationNotice` ("Full-history hydration is deprecated
  for paginated threads; use excludeTurns: true, then page with thread/turns/list and thread/items/list")
  (`codex-resume-turns-unsubscribe.jsonl`).
- Every request error is `{"code":-32600,"message":…}`, including `"thread not found: <id>"`, unknown methods and
  bad params.
- Unknown model: `thread/start` and `turn/start` accept it with a `warning` ("Model metadata for … not found"). The
  turn then fails: `thread/status/changed {type:"systemError"}`, `error {error:{message,codexErrorInfo:"modelNotFound"},
  willRetry:false}`, `turn/completed {status:"failed",error:{…}}` (`codex-interrupt-command-and-text-errors.jsonl`).
- The config's `notify` program runs as a child of the app-server ~150 ms after `turn/completed`.

**Consequence:** `close()` closes stdin and waits about a second; it stops all work, so the quit confirmation must cover
a running Codex turn and open background commands. `.failure` from `error` unless `willRetry`, and
`.turnFinished(.failed)` from `turn/completed`. Resume with `excludeTurns:true` and page history separately (C12).

## C10. Attachments and extra folders

**Verdict: works.** `{"type":"localImage","path":<absolute>}` next to a text item works (luna named the colour of a
test PNG), and the userMessage echoes the path (`codex-image-extra-folders-fast-tier.jsonl:8-16`). The schema's
`UserInput` also has `image`, `audio`, `localAudio`, `skill` and `mention` (not tried). Limits were not probed.
Extra folders work in place and stick: `runtimeWorkspaceRoots:[cwd, extra]` on `turn/start` (it also adds the folder
to `writableRoots`), or `sandboxPolicy:{type:"workspaceWrite",writableRoots:[…]}`. Line 26 showed both in
`thread/settings/updated`, and a sandboxed `touch` in each folder ran without a prompt.

**Consequence:** attachment kinds per model from `model/list.inputModalities`. `addsFoldersInPlace: true`;
`.extraFoldersChanged` from `environments[0].runtimeWorkspaceRoots` minus the cwd. A `sandboxPolicy` Shuttle sends for
a mode change must carry the extra roots, or it drops them.

## C11. Models

**Verdict: works, one gap.** `model/list` needs only `initialize`: 487 ms the first time, 1 ms after. It gives every
field the picker needs except "current versus older" and the context window.

- Pages with `limit` + an opaque `cursor`; `nextCursor:null` ends it (`codex-model-list.jsonl:10-13`). The default
  call returned all 9 visible models; `includeHidden:true` returns 13 (`:8-9`).
- Per model (`:5`): `id` (= `model`), `displayName`, `description`, `hidden`, `isDefault` (on `gpt-6.3-astra` only),
  `supportedReasoningEfforts:[{reasoningEffort,description}]` (`low` to `max`, `ultra` on most, `persistent` on
  6.3-astra only), `defaultReasoningEffort` (differs per model), `inputModalities`, `serviceTiers:[{id:"priority",
  name:"Fast",description:"2x speed, increased usage"}]`, `additionalSpeedTiers:["fast"]`, `upgradeInfo`
  (successor, migration note, `retirementAt`), `multiAgentVersion` (`v1`/`v2`).
- `serviceTier:"fast"` is an accepted alias, echoed as `"priority"` (`codex-service-tier.jsonl:2,4`). The context
  window is not here; it comes per thread as `thread/tokenUsage/updated.modelContextWindow`.
- No current/older flag. Two rules each give the spec's four current models: the newest version per family, parsed
  from the id; or every model whose description does not start with "Previous generation" or "Legacy".

**Consequence:** `ModelOption` from `model/list` (`summary` = `description`, effort levels from
`supportedReasoningEfforts`, `supportsFast` = non-empty `serviceTiers`, `isRecommended` = `isDefault`). The contract
lacks a per-model default effort, effort descriptions, input modalities and a retirement note. The current/older split
is the one rule left in code (C18).

## C12. History: listing, content, storage, delete and archive

**Verdict: works.** `thread/list {cwd}` is a complete sidebar source and `thread/turns/list {itemsView:"full"}` returns
the same `ThreadItem` objects `item/completed` delivered live (all 7 items of one thread compared equal). Archive is
Codex's reversible trash; delete is permanent.

- Listing (`codex-thread-list-by-cwd.jsonl:14-33`): `cwd` is exact (a trailing slash still matched); `sortKey`
  `created_at` (default) or `updated_at`; `limit` + opaque `cursor`; also `archived` and `sourceKinds`. Entries carry
  `id`, `preview` (first user message), `name`, `createdAt`/`updatedAt`, `cwd`, `path`, `status`, `model`,
  `reasoningEffort`, `gitInfo`, `source`, `originator`, `parentThreadId`.
- Threads Shuttle creates are `source:"vscode"`, so `sourceKinds:["appServer"]` returns nothing and the default list
  mixes them with the TUI's and the desktop app's.
- A thread with no turn is never written or listed (the rollout appears at the first turn); archiving one fails with
  "no rollout found". Subagent and review children are left out by default. `forkedFromId` is set in `thread/started`
  but null in the list (`codex-fork.jsonl:5,7`). `updatedAt` moves only with turns.
- Codex makes no titles. `thread/name/set` → `thread/name/updated`, stored in `~/.codex/session_index.jsonl`.
- Content (`codex-thread-read.jsonl`): `Turn {id, rootTurnId, status, error, startedAt, completedAt, durationMs, …}`,
  no tokens. The default `itemsView:"summary"` keeps only messages (`:10`). `thread/read {includeTurns:true}` works
  but sends the deprecation notice (`:7-8`).
- Storage: rollouts are `<codexHome>/sessions/YYYY/MM/DD/rollout-<ts>-<threadId>.jsonl`, by creation date, appended
  in place. Most older ones are `.jsonl.zst` (707 of 845 here), and Foundation has no zstd. State also lives in
  several sqlite files and `session_index.jsonl`. Nothing is stored per cwd.
- Archive (`codex-archive-delete.jsonl:16`): `{}` + `thread/archived`; the rollout moves to `archived_sessions/` and
  leaves the list, `thread/list {archived:true}` and `thread/read` still show it, its subagent children are archived
  too, and `thread/unarchive` moves it back.
- Delete (`:30`): `{}` + `thread/deleted`; no trace stays, and unarchive fails (`:38`). Moving a rollout aside by hand
  hides the thread, but `thread/read` still returns its sqlite row with `turns:[]` (`:10`).

**Consequence:** `sessions(in:)` = `thread/list {cwd, sortKey:"updated_at"}`, paged; `title` = `name ?? preview`.
`history(of:)` = `thread/turns/list {itemsView:"full", sortDirection:"asc"}`, paged, through the live item mapper.
`historyDirectories` = `<codexHome>/sessions` and `archived_sessions`, from `initialize.codexHome`. Stats: Tokens and
Cache hit from the resume replay, Active = sum of `durationMs`, Lines from fileChange hunks. Chris decided that Delete
archives a Codex session (`thread/archive`), and the confirmation says it is archived in Codex.

## C13. Plan usage

**Verdict: works.** `account/rateLimits/read` gives both windows, and `account/rateLimits/updated` arrives unprompted
after every model response with the same shape, so no polling is needed while a session is live.

`codex-rate-limits.jsonl:8` (trimmed):
```
{"rateLimits":{"limitId":"codex","limitName":null,
  "primary":{"usedPercent":20,"windowDurationMins":300,"resetsAt":<unix s>},
  "secondary":{"usedPercent":20,"windowDurationMins":10080,"resetsAt":<unix s>},
  "credits":{…},"planType":…,"rateLimitReachedType":null},"rateLimitsByLimitId":{"codex":…},…}
```
`account/read` gives the plan type. The captures moved the 5-hour window from 20 % to 21 %.

**Consequence:** one `UsageWindow` per window: `key` = `limitId` + `windowDurationMins`, `fraction` =
`usedPercent / 100`, critical when `rateLimitReachedType` is set, title from `windowDurationMins` (300 → "5-hour
limit", 10080 → "Weekly limit", else hours or days). Other `limitId`s would be more windows; only `codex` was seen.

## C14. Undo

**Verdict: partly.** `thread/revert {threadId, beforeTurnId}` rewrites history only: the hash and mtime of all 9 files
were unchanged. The `undo` feature flag reads `stage:"removed"`, so Codex has no file undo. A fileChange item carries
enough to reverse an `apply_patch` edit. Shell edits leave nothing to reverse.

- Revert (`codex-revert.jsonl`) → `{thread (turns:[]), turnsBackwardsCursor, itemsBackwardsCursor}` and
  `thread/reverted` (`:1,6`); `thread/turns/list` then lists only the earlier turns (`:8`). The original rollout keeps
  its bytes; each revert writes a 3-line segment file (`codex-history-revert-segment.jsonl`).
- What a fileChange carries (`codex-file-change-workspace-write.jsonl:17`): `add` → the full new content; `delete` →
  the full old content; `update` → a unified hunk with `move_path`.
- Shell edits (`printf >> sh.txt`) produce only a `commandExecution`, with no fileChange and no `turn/diff/updated`
  (`codex-shell-edit-no-diff.jsonl`).
- Edits made through the model's JS code-mode tool calling `apply_patch` still appear as fileChange items.

- Disk timing (10-20 ms poll): the first write landed 20 ms after `item/started` in workspace-write (A saw the same),
  in the same millisecond in danger-full-access, and 29 ms after the reply when an approval was held
  (`codex-file-change-approval.jsonl:17-19`).

**Consequence:** copying a file when `item/started` arrives is too late in full access. Undo reverse-applies the
turn's fileChange items in reverse order (delete → recreate, add → remove, update → reverse hunk); a hunk that no
longer applies means "changed since" and asks first. `canUndoFiles: true` for patch edits only; the card says so when
the turn also ran commands that may have written files.

## C15. Background work, stopping one, subagents

**Verdict: works.** A background command is a `commandExecution` item still `inProgress` at `turn/completed`; its
`item/completed` comes later, unprompted, with the original `turnId`, `exitCode` and `durationMs`. One background
command can be stopped with `thread/backgroundTerminals/terminate`. Subagents stream on the same connection under
their own thread id.

`codex-background-process.jsonl`: `item/started {command:"/bin/zsh -lc 'sleep 27.31; echo done > bg.txt'",
processId:"63164",status:"inProgress"}` (`:16`), `turn/completed` 0.9 s later, and ~26 s after that
`item/completed {status:"completed",exitCode:0,durationMs:27175}` (`:27`). No turn starts and no status changes.
`processId` is a unified-exec session id, not an OS pid. A model's detached `cmd &` was gone by the end of the turn.

Stopping one (controller check, `codex-background-terminal-terminate-one.jsonl`, two background commands running):
```
30  backgroundTerminals/list → {data:[{itemId:"exec-7ae5…",processId:"22206",osPid:null,…},{…"55670"…}]}
31  >> thread/backgroundTerminals/terminate {threadId,processId:"22206"}  → 32 << {"terminated":true}
33  << item/completed {id:"exec-7ae5…",status:"failed",exitCode:137}
35  terminate "22206" again → {"terminated":false}
37  processId "no-such-process" → -32600 "invalid background terminal process id: invalid digit found in string"
39  list → only "55670";  40  its item/completed {status:"completed",exitCode:0} when it ends on its own
```
The reports disagree, and this run settles it. B found no client stop: `command/exec/terminate` covers only the
client's own `command/exec`, and no method matched the TUI's `/stop` or `/ps`. A showed `/list` and `/clean` (which
kills every background terminal of the thread). `terminate` stops exactly one. It ran on model-started commands; a
command left running by an interrupt is in the same list (C6), so stopping one that way is inferred. The model can
also stop one when asked (`write_stdin` ^C, exit 130, `codex-background-process.jsonl:53-54`).

Subagents (`codex-subagent.jsonl`; `multi_agent` on, luna is `multiAgentVersion:"v2"`):
- The parent gets `subAgentActivity {kind:"started",agentThreadId,agentPath:"/root/child",model,reasoningEffort}`
  (`:16`), later `kind:"completed"` (`:30`), and `collabAgentToolCall {tool:"wait"}` items (`:23,34`).
- The child's whole stream (status, `turn/started` with `rootTurnId` = the parent's turn, items, token usage,
  `turn/completed`) arrives on the same connection under its own `threadId`, with no `thread/started`.
- `thread/read` of the child gives `source:{subAgent:{thread_spawn:{parent_thread_id,depth:1,…}}}` and
  `parentThreadId` (`:53`). The child is not in `thread/list`. `v1` models were not captured.

**Consequence:** `taskStarted` (kind command, background) for each commandExecution still open at `turn/completed`;
`taskFinished` from the late `item/completed`. `canStopTasks: true`: Stop on a task sends `terminate` with its
`processId`, and the `failed`/137 completion ends the row. Closing stdin kills background work, so the idle timeout must
not close a session with open background commands. Subagent tasks come from `subAgentActivity`; the child's events
are routed by `threadId` and kept out of the parent's thread. `TaskOutput` has only `.log(URL)` and `.transcript(URL)`;
a child's transcript is `thread/turns/list {threadId: child}`.

## C16. Commands and skills

**Verdict: no command list; skills are dynamic.** `initialize` returns no commands. `skills/list` is per cwd, and a
skill runs from a `skill` input item. A few TUI commands have methods; the rest are terminal UI.

- `skills/list {cwds, forceReload}` → `data[{cwd, skills[{name,description,path,scope,enabled,pluginId?}], errors}]`
  (`codex-skills.jsonl:5`). Scopes `user|repo|system|admin`; plugin skills are named `plugin:skill`. Repo skills load
  from `<cwd>/.agents/skills/` and `<cwd>/.codex/skills/`, even untrusted. The count depends on the folder (73 inside
  the Shuttle repo, 19 in `runs/p6b-cmds` with `forceReload`; cause unknown).
- Invoking (`codex-skill-invocation.jsonl:1`): `input:[{type:"text",text:"$shout-word"},{type:"skill",name,path}]`.
- Compact: `thread/compact/start` → `{}`, then its own turn with one `contextCompaction` item
  (`codex-compact.jsonl:5,8`).
- Review: `review/start {threadId, target:{type:"uncommittedChanges"|"baseBranch"|"commit"|"custom"}}` → a turn with
  `enteredReviewMode`, commands, `exitedReviewMode {review:<findings>}` and an agentMessage (`codex-review.jsonl:3,12`),
  plus a hidden `subAgent:"review"` thread.
- Shell: `thread/shellCommand {command,timeoutMs}` → a turn with a `userShell` command (`codex-shell-command.jsonl:5`).
- Others with methods: rename, fork, archive, delete, resume, `hooks/list`, `mcpServerStatus/list`, `app/list`,
  `plugin/list`, `experimentalFeature/list`, and stopping a background command (C15; B's table says none).
  No method: `/init` (the TUI sends a built-in prompt), recap, worktree, subagent switching.

**Consequence:** Codex's command list = Shuttle's own actions, a short table of method-backed commands (compact,
review, rename, fork, archive, shell), and `skills/list` for the session's own cwd, refreshed on `skills/changed`.
Chris decided each session loads its commands, skills and plugins from its own agent and folder. The contract needs a
way to send a command as something other than text (a skill input, `review/start`, `thread/compact/start`).

## C17. Other methods

- `thread/fork {ephemeral:true, excludeTurns:true}`: answers from the parent's full history, writes no rollout, is not
  listed and leaves the parent alone (`codex-fork-ephemeral.jsonl:4-6`). A candidate for Plan 7's side chat. Without
  `model`, a fork takes the config's default model, not the source thread's (`codex-fork.jsonl:5`).
- `experimentalFeature/list` (`codex-experimental-features.jsonl:5`): `multi_agent` on, `multi_agent_v2` off,
  `fast_mode` on, `undo` removed, `goals` on. Usable for capability checks.
- Not run: `thread/inject_items` (appends raw items to a thread's model history), `turn/settings/update` (the running
  turn), `thread/queue/{start,update,delete,reorder}`. `thread/goal/get` → `{goal:null}`; goals are for later.

## C18. What is still hard-coded and why

Defaults come from the thread's response and `config/read`, models from `model/list`, fast from `serviceTiers`,
profiles from `permissionProfile/list`, plan mode from `collaborationMode/list`, skills from `skills/list`, paths from
`codexHome` and `thread.path`. What the server does not report:
- **Mode descriptions and the approval half.** Profiles and modes come with `description: null`, and nothing pairs a
  profile with an approval policy or reviewer. One short table pairs the three built-in profile ids with an approval
  policy and a one-line description, plus "Auto-review" (`approvalsReviewer: auto_review`). User-defined profiles show
  with their `description` or id and the config's approval policy; anything else read back is "Custom".
- **Current versus "More models".** No field; one rule (newest version per family, from the id) decides. It breaks if
  the naming changes.
- **Usage window titles.** Derived from `windowDurationMins`; only the words "hour" and "Weekly" are code.
- **Method-backed commands.** The server has no command catalog, so compact, review, rename, fork, archive and shell
  map to methods in a table. Binary strings are not a reliable source for names.
- **Plan handoff labels.** The three choices and "Implement the plan." are binary strings; only the prompt text comes
  back from `prepareApprovedPlan`.
- **`/init`.** No method, and the TUI's prompt is not on the wire. Shuttle needs its own text or leaves it out.

## C19. Open questions

Closed:
- Delete archives (Chris). The two trust entries stay (Chris). Defaults, commands and skills are read from the agent
  per session and folder (Chris).
- Stopping one background command: `thread/backgroundTerminals/terminate` (controller check, C15). This also answers
  A's question about killing one command instead of `/clean`.
- B's fixtures carry no unredacted `accountId`.

Still open:
1. Reasoning summaries never came (luna, astra, `summary:"detailed"`). Account, model or config? Shuttle may show no
   thinking for Codex.
2. The blocking `item/tool/requestUserInput` never fired, even with `experimental_request_user_input` enabled; its
   shape is known only from the schema. Whether the TUI answers async questions with `toolOutput` is unknown.
3. Auto-review denial (`denied`/`timedOut`) was not observed, nor why an approved `rm -rf` still hit the sandbox.
4. Trust writes: which call writes the entry, and only for an untrusted git root? One controlled run would settle it.
5. Terminating a command left running by an interrupt (inferred from the shared list, not run).
6. Not exercised: `turn/settings/update`, the other queue methods, `mention` input, `thread/closed`.
7. Shell edits cannot be undone from fileChange items: say so in the card, or snapshot at turn start?
8. `clientInfo.name` is written into every thread's `originator`: use "shuttle"?
9. Subagent transcripts: add `TaskOutput.thread(id)`, or open the child as a read-only session?
10. Items from `multiAgentVersion: v1` models, and why the skill count differs by folder (73 versus 19).
