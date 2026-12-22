#!/usr/bin/env python3
"""Start Claude the way Shuttle does, send no message, and check what it reports.

Usage: python3 -I scripts/cli/claude_startup.py --claude PATH [--extra-arg ARG]... [--timeout 60]
Exit 0: every required fact holds. Exit 1: one is missing. Exit 2: the CLI did not start or answer.
See docs/notes/implementation-notes.md#cli-checks
"""
import argparse
import json
import os
import select
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import uuid

FOREIGN = ("CLAUDE", "ANTHROPIC", "MCP_", "CODEX_", "OPENAI_")
SKILL = "shuttle-check"
COMMAND = "shuttle-check-command"


def shuttle_arguments():
    """The arguments ClaudeArguments.build gives a new session with nothing chosen."""
    return ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
            "--include-partial-messages", "--thinking-display", "summarized", "--session-id", str(uuid.uuid4()),
            "--permission-prompt-tool", "stdio", "--allow-dangerously-skip-permissions"]


def make_project():
    project = tempfile.mkdtemp(prefix="shuttle-startup-")
    skill = os.path.join(project, ".claude", "skills", SKILL)
    commands = os.path.join(project, ".claude", "commands")
    os.makedirs(skill)
    os.makedirs(commands)
    with open(os.path.join(skill, "SKILL.md"), "w") as file:
        file.write(f"---\nname: {SKILL}\ndescription: Scratch skill for the Shuttle startup check.\n---\nSay ok.\n")
    with open(os.path.join(commands, COMMAND + ".md"), "w") as file:
        file.write("---\ndescription: Scratch command for the Shuttle startup check.\n---\nSay ok.\n")
    with open(os.path.join(project, "CLAUDE.md"), "w") as file:
        file.write("Scratch project for the Shuttle startup check.\n")
    return project


def read_answers(process, wanted, deadline):
    """The `response` of each control_response in `wanted`, by request id, until all arrive or time runs out."""
    answers = {}
    buffer = b""
    while time.time() < deadline and len(answers) < len(wanted):
        ready, _, _ = select.select([process.stdout], [], [], 0.5)
        if not ready:
            if process.poll() is not None:
                break
            continue
        chunk = os.read(process.stdout.fileno(), 65536)
        if not chunk:
            break
        buffer += chunk
        while b"\n" in buffer:
            line, buffer = buffer.split(b"\n", 1)
            try:
                message = json.loads(line)
            except ValueError:
                continue
            if not isinstance(message, dict) or message.get("type") != "control_response":
                continue
            response = message.get("response") or {}
            if response.get("request_id") in wanted:
                answers[response["request_id"]] = response
    return answers


def stop(process):
    try:
        process.stdin.close()
    except OSError:
        pass
    try:
        process.wait(5)
    except subprocess.TimeoutExpired:
        try:
            os.killpg(process.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        process.wait(5)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--claude", required=True)
    parser.add_argument("--extra-arg", action="append", default=[])
    parser.add_argument("--timeout", type=float, default=60)
    options = parser.parse_args()

    environment = {key: value for key, value in os.environ.items() if not key.startswith(FOREIGN)}
    project = make_project()
    try:
        try:
            process = subprocess.Popen([options.claude] + shuttle_arguments() + options.extra_arg, cwd=project,
                                       env=environment, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                       stderr=subprocess.DEVNULL, start_new_session=True)
        except OSError as error:
            print(f"FAIL claude did not start: {error.strerror}")
            return 2
        requests = {"start": "initialize", "context": "get_context_usage", "servers": "mcp_status"}
        try:
            for request_id, subtype in requests.items():
                line = {"type": "control_request", "request_id": request_id, "request": {"subtype": subtype}}
                process.stdin.write((json.dumps(line) + "\n").encode())
            process.stdin.flush()
        except OSError:
            pass
        answers = read_answers(process, set(requests), time.time() + options.timeout)
        stop(process)
    finally:
        shutil.rmtree(project, ignore_errors=True)

    start = answers.get("start")
    if start is None or start.get("subtype") != "success":
        print(f"FAIL claude did not answer initialize within {options.timeout:g} s")
        return 2
    return report(start.get("response") or {}, answers, project)


def report(start, answers, project):
    failures = []

    def fact(label, value, required=True):
        print(f"  {label}: {value}")
        if required and value in ("no", 0):
            failures.append(label)

    account = start.get("account") or {}
    names = {entry.get("name") for entry in start.get("commands") or [] if isinstance(entry, dict)}
    print(f"claude startup: {start.get('claude_code_version', 'version not reported')}")
    signed_in = isinstance(account.get("subscriptionType"), str) and account["subscriptionType"] != ""
    fact("signed in with a subscription", "yes" if signed_in else "no")
    fact("models", len(start.get("models") or []))
    fact("scratch skill found", "yes" if SKILL in names else "no")
    fact("scratch command found", "yes" if COMMAND in names else "no")

    context = (answers.get("context") or {}).get("response")
    if isinstance(context, dict):
        paths = [entry.get("path", "") for entry in context.get("memoryFiles") or [] if isinstance(entry, dict)]
        personal = os.path.join(os.path.expanduser("~"), ".claude", "CLAUDE.md")
        real_project = os.path.realpath(project)
        fact("personal CLAUDE.md loaded", "yes" if personal in paths else "no", required=False)
        in_project = any(os.path.realpath(path).startswith(real_project + os.sep) for path in paths)
        fact("project CLAUDE.md loaded", "yes" if in_project else "no", required=False)
    else:
        fact("memory files", "not reported", required=False)
    servers = (answers.get("servers") or {}).get("response")
    count = len(servers.get("mcpServers") or []) if isinstance(servers, dict) else "not reported"
    fact("MCP servers", count, required=False)

    for label in failures:
        print(f"FAIL {label}")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
