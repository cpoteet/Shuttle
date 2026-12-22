#!/usr/bin/env python3
"""Compare the structure of two recordings, ignoring values.

Usage: python3 -I scripts/cli/shape_diff.py [--added-only] OLD NEW
OLD may be a folder: every recording directly in it counts, without the `.sent.ndjson` side.
Prints `+` for what only NEW has and `-` for what only OLD has. Exit 1 when anything is printed.
A shape is one kind of line (Claude: type/subtype; Codex: direction and method, answers by the request they
answer) with the set of key paths seen under it. List indexes and keys that are ids are collapsed, and tool
input is not compared.
See scripts/cli/README.md
"""
import json
import os
import re
import sys

OPAQUE = {"input", "tool_use_result", "tool_result_meta", "wire_tool_inputs", "arguments", "structuredContent"}
ID_KEY = re.compile(r"^(?:[a-z]+_[A-Za-z0-9]{16,}|[0-9a-f]{12,}|[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f-]{22,})$")


def paths(value, prefix, found):
    if isinstance(value, dict):
        for key, inner in value.items():
            key = "<id>" if ID_KEY.match(key) else key
            path = f"{prefix}.{key}" if prefix else key
            if key in OPAQUE:
                found.add(path)
            else:
                paths(inner, path, found)
        if not value and prefix:
            found.add(prefix)
    elif isinstance(value, list):
        for inner in value:
            paths(inner, prefix + "[]", found)
        if not value:
            found.add(prefix)
    else:
        found.add(prefix)


def claude_name(line):
    kind = line.get("type")
    if kind == "stream_event":
        return f"stream_event/{(line.get('event') or {}).get('type')}"
    if kind == "control_request":
        return f"control_request/{(line.get('request') or {}).get('subtype')}"
    return f"{kind}/{line['subtype']}" if isinstance(line.get("subtype"), str) else str(kind)


def codex_name(line, asked):
    direction, message = line["dir"], line["msg"]
    method = message.get("method")
    if method is None:
        other = "client" if direction == "server" else "server"
        return f"{direction} answer to {asked.get((other, json.dumps(message.get('id'))), 'an unknown request')}"
    if "id" in message:
        asked[(direction, json.dumps(message["id"]))] = method
    if method in ("item/started", "item/completed"):
        return f"{direction} {method} ({((message.get('params') or {}).get('item') or {}).get('type')})"
    return f"{direction} {method}"


def recordings(path):
    if not os.path.isdir(path):
        return [path]
    return sorted(os.path.join(path, name) for name in os.listdir(path)
                  if name.endswith((".ndjson", ".jsonl")) and not name.endswith(".sent.ndjson"))


def shapes(path):
    found = {}
    for recording in recordings(path):
        read(recording, found)
    return found


def read(path, found):
    asked = {}
    with open(path) as file:
        for raw in file:
            try:
                line = json.loads(raw)
            except ValueError:
                continue
            if not isinstance(line, dict):
                continue
            if isinstance(line.get("msg"), dict) and "dir" in line:
                name, body = codex_name(line, asked), line["msg"]
            else:
                name, body = claude_name(line), line
            paths(body, "", found.setdefault(name, set()))


def main():
    arguments = [argument for argument in sys.argv[1:] if argument != "--added-only"]
    added_only = len(arguments) != len(sys.argv[1:])
    if len(arguments) != 2:
        print(__doc__.strip().splitlines()[2], file=sys.stderr)
        return 2
    old, new = shapes(arguments[0]), shapes(arguments[1])
    lines = []
    for name in sorted(set(old) | set(new)):
        if name not in old:
            lines.append(f"+ shape {name}")
        elif name not in new:
            if not added_only:
                lines.append(f"- shape {name}")
        else:
            lines += [f"+ {name}: {path}" for path in sorted(new[name] - old[name])]
            if not added_only:
                lines += [f"- {name}: {path}" for path in sorted(old[name] - new[name])]
    if lines:
        print("\n".join(lines))
    return 1 if lines else 0


if __name__ == "__main__":
    sys.exit(main())
