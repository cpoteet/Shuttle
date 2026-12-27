#!/usr/bin/env python3
"""Summarize the methods in the installed Codex app-server schema and compare them with a baseline.

Usage: python3 -I scripts/cli/codex_schema.py --codex PATH --out FILE [--baseline FILE] [--update]
Exit 0: the summary was written. Exit 2: the schema could not be generated; the baseline is left alone.
See docs/notes/implementation-notes.md#cli-checks
"""
import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile

FOREIGN = ("CLAUDE", "ANTHROPIC", "MCP_", "CODEX_", "OPENAI_")
LISTS = {"clientRequests": "ClientRequest", "serverRequests": "ServerRequest",
         "serverNotifications": "ServerNotification"}
KEYS = (*LISTS, "itemTypes", "commandApproval", "historyCuts")


def methods(path):
    with open(path) as file:
        schema = json.load(file)
    found = set()
    for choice in schema.get("oneOf", []):
        found.update((choice.get("properties") or {}).get("method", {}).get("enum") or [])
    return sorted(found)


def item_types(path):
    with open(path) as file:
        schema = json.load(file)
    found = set()
    for choice in schema["definitions"]["ThreadItem"]["oneOf"]:
        found.update(choice["properties"]["type"]["enum"])
    return sorted(found)


def command_approval(path):
    """The fields of a command approval, those of its network part, and its kinds."""
    with open(path) as file:
        schema = json.load(file)
    network = schema["definitions"]["NetworkApprovalContext"]["properties"]
    kinds = [kind for choice in schema["definitions"]["CommandExecutionApprovalKind"]["oneOf"]
             for kind in choice["enum"]]
    return sorted([*schema["properties"], *(f"networkApprovalContext.{name}" for name in network),
                   *(f"kind={kind}" for kind in kinds)])


def history_cuts(folder):
    """The parameters of a fork and a revert that say where the history ends."""
    found = []
    for method, name in (("thread/fork", "ThreadForkParams"), ("thread/revert", "ThreadRevertParams")):
        with open(os.path.join(folder, "v2", name + ".json")) as file:
            found += [f"{method}.{key}" for key in json.load(file)["properties"] if key.endswith("TurnId")]
    return sorted(found)


def summarize(codex, environment):
    folder = tempfile.mkdtemp(prefix="shuttle-codex-schema-")
    try:
        version = subprocess.run([codex, "--version"], env=environment, capture_output=True, text=True, timeout=10)
        match = re.match(r"codex-cli (\d+\.\d+\.\d+)", version.stdout.strip())
        generated = subprocess.run([codex, "app-server", "generate-json-schema", "--experimental", "--out", folder],
                                   env=environment, capture_output=True, text=True, timeout=120)
        if generated.returncode != 0 or not os.path.exists(os.path.join(folder, "ServerNotification.json")):
            return None
        summary = {"version": match.group(1) if match else None}
        for key, name in LISTS.items():
            summary[key] = methods(os.path.join(folder, name + ".json"))
        summary["itemTypes"] = item_types(os.path.join(folder, "ServerNotification.json"))
        summary["commandApproval"] = command_approval(
            os.path.join(folder, "CommandExecutionRequestApprovalParams.json"))
        summary["historyCuts"] = history_cuts(folder)
        return summary
    except (OSError, subprocess.TimeoutExpired, ValueError, KeyError):
        return None
    finally:
        shutil.rmtree(folder, ignore_errors=True)


def write(path, summary):
    with open(path, "w") as file:
        json.dump(summary, file, indent=2)
        file.write("\n")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--codex", required=True)
    parser.add_argument("--out", required=True)
    parser.add_argument("--baseline")
    parser.add_argument("--update", action="store_true")
    options = parser.parse_args()

    environment = {key: value for key, value in os.environ.items() if not key.startswith(FOREIGN)}
    summary = summarize(options.codex, environment)
    if summary is None:
        print("FAIL codex schema generation failed (did the command change?)")
        return 2
    write(options.out, summary)
    counts = ", ".join(f"{len(summary[key])} {key}" for key in KEYS)
    print(f"codex schema: {summary['version'] or 'version not readable'}, {counts}")

    if options.baseline and os.path.exists(options.baseline):
        with open(options.baseline) as file:
            baseline = json.load(file)
        if baseline.get("version") != summary["version"]:
            print(f"  baseline is from {baseline.get('version')}")
        for key in KEYS:
            before, after = set(baseline.get(key) or []), set(summary[key])
            for method in sorted(after - before):
                print(f"  + {key}: {method}")
            for method in sorted(before - after):
                print(f"  - {key}: {method}")
    if options.update and options.baseline:
        write(options.baseline, summary)
        print(f"  baseline updated: {options.baseline}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
