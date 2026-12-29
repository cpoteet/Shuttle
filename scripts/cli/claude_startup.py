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
SERVER = "shuttle"
NO_MODS = {"pluginConfigs": {"cc-plugin-sec-default@builtin": {"options": {"allowManagedModsOnly": True}}}}
TOOL = {"name": "family", "description": "Scratch tool.", "inputSchema": {"type": "object", "properties": {}}}


def shuttle_arguments():
    """The arguments ClaudeArguments.build gives a new session that may start others."""
    return ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
            "--include-partial-messages", "--thinking-display", "summarized", "--replay-user-messages",
            "--session-id", str(uuid.uuid4()), "--permission-prompt-tool", "stdio",
            "--managed-settings", json.dumps(NO_MODS), "--allow-dangerously-skip-permissions",
            "--allowedTools", "mcp__" + SERVER, "--name", "Shuttle startup check"]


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


def send(process, line):
    process.stdin.write((json.dumps(line) + "\n").encode())
    process.stdin.flush()


def ask(process, request_id, subtype, **fields):
    send(process, {"type": "control_request", "request_id": request_id, "request": {"subtype": subtype, **fields}})


def serve(process, line):
    """Answers for a tool server of one tool, which the CLI asks for over the control channel."""
    request = line.get("request") or {}
    message = request.get("message") or {}
    if request.get("subtype") != "mcp_message":
        return
    method = message.get("method")
    result = {}
    if method == "initialize":
        result = {"protocolVersion": message["params"]["protocolVersion"], "capabilities": {"tools": {}},
                  "serverInfo": {"name": SERVER, "version": "1"}}
    elif method == "tools/list":
        result = {"tools": [TOOL]}
    answer = {"mcp_response": {"jsonrpc": "2.0", "id": message.get("id", 0), "result": result}}
    send(process, {"type": "control_response", "response": {"subtype": "success", "request_id": line.get("request_id"),
                                                            "response": answer}})


def shuttle_server(response):
    """Shuttle's entry in an mcp_status answer; empty when there is none."""
    servers = (response.get("response") or {}).get("mcpServers") or []
    return next((entry for entry in servers if isinstance(entry, dict) and entry.get("name") == SERVER), {})


def read_answers(process, wanted, deadline):
    """The `response` of each control_response in `wanted`, by request id, until all arrive or time runs out."""
    # Shuttle's own server is missing from the first answers.
    server_deadline = min(deadline, time.time() + 10)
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
            if isinstance(message, dict) and message.get("type") == "control_request":
                serve(process, message)
                continue
            if not isinstance(message, dict) or message.get("type") != "control_response":
                continue
            response = message.get("response") or {}
            request_id = response.get("request_id")
            if (request_id == "servers" and time.time() < server_deadline
                    and shuttle_server(response).get("status") != "connected"):
                time.sleep(0.1)
                ask(process, "servers", "mcp_status")
            elif request_id in wanted:
                answers[request_id] = response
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
    environment["ENABLE_CLAUDEAI_MCP_SERVERS"] = "false"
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
                ask(process, request_id, subtype, **({"sdkMcpServers": [SERVER]} if request_id == "start" else {}))
        except OSError:
            pass
        try:
            answers = read_answers(process, set(requests), time.time() + options.timeout)
        except OSError:
            answers = {}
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
    own = shuttle_server(answers.get("servers") or {})
    offered = [tool.get("name") for tool in own.get("tools") or [] if isinstance(tool, dict)]
    connected = own.get("status") == "connected" and TOOL["name"] in offered
    fact("Shuttle's own tools connected", "yes" if connected else "no")

    for label in failures:
        print(f"FAIL {label}")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
