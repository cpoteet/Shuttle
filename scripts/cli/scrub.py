"""Remove what is private from a recording before it can become a fixture.

Free text gets the home folder, user name, email addresses and tokens replaced. Blocks that describe the
account or the user's own setup keep an approved list of fields and lose the rest, so a field the CLI adds
later is dropped until someone approves it. See scripts/cli/README.md
"""
import os
import re

HOME = os.path.expanduser("~")
USER = os.path.basename(HOME)
EMAIL = re.compile(r"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}")
TOKEN = re.compile(r"Bearer [A-Za-z0-9._~+/=-]{8,}|\b(?:gh[pousr]|github_pat)_[A-Za-z0-9_]{20,}|\b(?:sk|ctx7sk|xox[abp])-[A-Za-z0-9_-]{8,}")

CLAUDE_INIT = ["type", "subtype", "session_id", "uuid", "model", "cwd", "permissionMode", "claude_code_version",
               "fast_mode_state", "written_at"]
CLAUDE_NAMES_ONLY = ["type", "subtype", "session_id", "uuid", "written_at"]
CLAUDE_INITIALIZE = ["models", "current_permission_mode", "claude_code_version", "fast_mode_state",
                     "fast_mode_disabled_reason", "session_state", "work_in_flight"]
CLAUDE_CONTEXT = ["categories", "totalTokens", "maxTokens", "rawMaxTokens", "percentage", "model",
                  "autoCompactThreshold", "isAutoCompactEnabled", "apiUsage"]
CODEX_PRIVATE = ("account/", "config/", "configRequirements/")
CODEX_APPROVED = {
    "account/updated": ["authMode", "reason"],
    "account/rateLimits/updated": ["rateLimits.limitId", "rateLimits.limitName", "rateLimits.primary",
                                   "rateLimits.secondary", "rateLimits.rateLimitReachedType"],
}
CODEX_REPLACED = {
    "remoteControl/status/changed": {"serverName": "host.local",
                                     "installationId": "00000000-0000-0000-0000-000000000000"},
}


def text(value, scratch=None):
    if scratch:
        value = value.replace(os.path.realpath(scratch), "/work").replace(scratch, "/work")
        # Claude names its own folder for the project after the path, with dashes.
        dashed = re.sub(r"[^A-Za-z0-9]", "-", os.path.realpath(scratch))
        value = re.sub(r"/private/tmp/claude-\d+/" + re.escape(dashed), "/tmp/capture", value)
        value = value.replace(dashed, "-work")
    value = value.replace(HOME, "/Users/me").replace(f"-Users-{USER}-", "-Users-me-")
    value = value.replace(f"/Users/{USER}", "/Users/me")
    value = TOKEN.sub("REDACTED", value)
    value = EMAIL.sub("me@example.com", value)
    return re.sub(rf"\b{re.escape(USER)}\b", "me", value, flags=re.IGNORECASE)


def walk(value, scratch=None):
    if isinstance(value, str):
        return text(value, scratch)
    if isinstance(value, list):
        return [walk(inner, scratch) for inner in value]
    if isinstance(value, dict):
        return {text(key, scratch): walk(inner, scratch) for key, inner in value.items()}
    return value


def keep(block, fields):
    return {key: block[key] for key in fields if key in block}


def keep_paths(block, paths):
    """Only the dotted `paths` of `block`, each with everything under it."""
    kept = {}
    for path in paths:
        source, target = block, kept
        *parents, last = path.split(".")
        for key in parents:
            source = source.get(key) if isinstance(source, dict) else None
            if not isinstance(source, dict):
                break
            target = target.setdefault(key, {})
        else:
            if last in source:
                target[last] = source[last]
    return kept


def claude_line(line, scratch=None):
    kind, subtype = line.get("type"), line.get("subtype")
    if kind == "system" and subtype == "init":
        line = keep(line, CLAUDE_INIT)
    elif kind == "system" and isinstance(subtype, str) and (subtype.startswith("hook_")
                                                            or subtype == "commands_changed"):
        line = keep(line, CLAUDE_NAMES_ONLY)
    elif kind == "control_response":
        response = line.get("response") or {}
        inner = response.get("response")
        if isinstance(inner, dict):
            if "models" in inner and "commands" in inner:
                trimmed = keep(inner, CLAUDE_INITIALIZE)
            elif "categories" in inner and "totalTokens" in inner:
                trimmed = keep(inner, CLAUDE_CONTEXT)
            elif "mcpServers" in inner:
                trimmed = {"mcpServers": [keep(server, ["name", "status", "scope"])
                                          for server in inner["mcpServers"] if isinstance(server, dict)]}
            elif "effective" in inner and "applied" in inner:
                trimmed = {"applied": inner["applied"]}
            else:
                trimmed = None
            if trimmed is not None:
                trimmed["_trimmed"] = "only approved fields are kept"
                line = dict(line, response=dict(response, response=trimmed))
    elif kind == "stream_event":
        line = without_tool_input_pieces(line)
    return walk(line, scratch)


def without_tool_input_pieces(line):
    """A tool's input streams in pieces that split names and paths, so nothing private in them can be found."""
    event = line.get("event") or {}
    delta = event.get("delta")
    if not isinstance(delta, dict) or "partial_json" not in delta:
        return line
    return dict(line, event=dict(event, delta=dict(delta, partial_json="")))


def codex_line(line, requests, scratch=None):
    """`requests` maps the ids of the client's requests to their methods, so an answer can be recognized."""
    message = line.get("msg") or {}
    method = message.get("method")
    if method is None:
        method = requests.get(message.get("id"), "")
        if method.startswith(CODEX_PRIVATE) and "result" in message:
            line = dict(line, msg=dict(message, result={"_trimmed": True}))
    elif method in CODEX_APPROVED and isinstance(message.get("params"), dict):
        line = dict(line, msg=dict(message, params=keep_paths(message["params"], CODEX_APPROVED[method])))
    elif method in CODEX_REPLACED and isinstance(message.get("params"), dict):
        replaced = {key: value for key, value in CODEX_REPLACED[method].items() if key in message["params"]}
        line = dict(line, msg=dict(message, params=dict(message["params"], **replaced)))
    elif method.startswith(CODEX_PRIVATE) and "params" in message:
        line = dict(line, msg=dict(message, params={"_trimmed": True}))
    return walk(line, scratch)
