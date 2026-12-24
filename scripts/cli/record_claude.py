#!/usr/bin/env python3
"""Record one situation with the real claude, scrubbed and checked, for use as a fixture.

Usage: python3 -I scripts/cli/record_claude.py --claude PATH --scenario NAME --out DIR
Writes claude-NAME.ndjson (what the CLI printed) and claude-NAME.sent.ndjson (what was sent to it).
Every scenario but `initialize` sends a message to haiku and so uses the plan. See scripts/cli/README.md
"""
import argparse
import json
import os
import queue
import subprocess
import sys
import threading
import time
import uuid

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import record_common  # noqa: E402
import scrub  # noqa: E402

WRITE = ("Use the Write tool to create note.txt containing exactly the text: hello. "
         "Then reply with the single word done.")
STARTED = []


def close_all(grace=15):
    """Stops every process this run started, whether or not its scenario finished."""
    for session in STARTED:
        session.close(grace)


def is_expected_write(request, folder):
    """True only for the Write of note.txt in the scratch folder; anything else the model asks for is denied."""
    tool_input = request.get("input")
    if request.get("tool_name") != "Write" or not isinstance(tool_input, dict):
        return False
    path = tool_input.get("file_path")
    if not isinstance(path, str):
        return False
    return os.path.realpath(os.path.join(folder, path)) == os.path.join(os.path.realpath(folder), "note.txt")


class Session:
    """One claude process started with Shuttle's arguments; every line in either direction is kept."""

    def __init__(self, claude, folder, mode=None, extra=(), resume=None, model="haiku", environment=None):
        self.session_id = resume or str(uuid.uuid4())
        arguments = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                     "--include-partial-messages", "--thinking-display", "summarized",
                     "--resume" if resume else "--session-id", self.session_id, "--model", model]
        if mode:
            arguments += ["--permission-mode", mode]
        arguments += ["--permission-prompt-tool", "stdio", "--allow-dangerously-skip-permissions", *extra]
        self.process = subprocess.Popen([claude, *arguments], cwd=folder,
                                        env={**record_common.clean_environment(), **(environment or {})},
                                        stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                                        start_new_session=True)
        self.received, self.sent, self.incoming = [], [], queue.Queue()
        STARTED.append(self)
        threading.Thread(target=self._read, daemon=True).start()

    def _read(self):
        for raw in self.process.stdout:
            try:
                line = json.loads(raw)
            except ValueError:
                continue
            if isinstance(line, dict):
                self.received.append(line)
                self.incoming.put(line)
        self.incoming.put(None)

    def send(self, line):
        self.sent.append(line)
        self.process.stdin.write((json.dumps(line) + "\n").encode())
        self.process.stdin.flush()

    def user(self, text):
        self.send({"type": "user", "message": {"role": "user", "content": text}, "uuid": str(uuid.uuid4())})

    def control(self, request_id, **request):
        self.send({"type": "control_request", "request_id": request_id, "request": request})

    def wait(self, matches, timeout=120, on_line=None):
        """The first line `matches` accepts; `on_line` sees every line on the way. Raises when time runs out."""
        deadline = time.time() + timeout
        while True:
            try:
                line = self.incoming.get(timeout=max(0.05, deadline - time.time()))
            except queue.Empty:
                raise TimeoutError(f"nothing matched within {timeout} s")
            if line is None:
                raise TimeoutError("the CLI ended before anything matched")
            if on_line:
                on_line(line)
            if matches(line):
                return line

    def wait_result(self, timeout=180, on_line=None):
        return self.wait(lambda line: line.get("type") == "result", timeout, on_line)

    def wait_control(self, request_id, timeout=60):
        return self.wait(lambda line: line.get("type") == "control_response"
                         and (line.get("response") or {}).get("request_id") == request_id, timeout)

    def close(self, grace=15):
        record_common.stop(self.process, grace)


def initialize(claude, folder):
    session = Session(claude, folder)
    session.control("i1", subtype="initialize")
    session.wait_control("i1")
    return [session]


def edit(claude, folder):
    session = Session(claude, folder, mode="acceptEdits")
    session.control("i1", subtype="initialize")
    session.wait_control("i1")
    session.user(WRITE)
    session.wait_result()
    return [session]


def approval(claude, folder):
    session = Session(claude, folder, mode="manual")
    session.control("i1", subtype="initialize")
    session.wait_control("i1")

    def allow(line):
        request = line.get("request") or {}
        if line.get("type") == "control_request" and request.get("subtype") == "can_use_tool":
            if is_expected_write(request, folder):
                answer = {"behavior": "allow", "updatedInput": request["input"]}
            else:
                answer = {"behavior": "deny", "message": "Not part of this recording."}
            session.send({"type": "control_response", "response": {
                "subtype": "success", "request_id": line["request_id"], "response": answer}})

    session.user(WRITE)
    session.wait_result(on_line=allow)
    return [session]


def background_task(claude, folder):
    session = Session(claude, folder, mode="auto", extra=["--allowedTools", "Bash"])
    session.control("i1", subtype="initialize")
    session.wait_control("i1")
    session.user("Use the Bash tool with run_in_background=true to run: sleep 8 && echo bg-done. "
                 "Then immediately reply with the single word started. Do not wait for it.")
    session.wait_result()
    session.wait(lambda line: line.get("type") == "system" and line.get("subtype") == "task_notification", 60)
    session.wait_result()
    return [session]


def interrupt(claude, folder):
    session = Session(claude, folder, mode="auto", extra=["--allowedTools", "Bash"])
    session.control("i1", subtype="initialize")
    session.wait_control("i1")
    session.user("Use the Bash tool to run exactly: sleep 60. Then reply with the single word done.")
    session.wait(lambda line: line.get("type") == "assistant" and any(
        block.get("type") == "tool_use" for block in (line.get("message") or {}).get("content") or []
        if isinstance(block, dict)), 120)
    time.sleep(2)
    session.control("x1", subtype="interrupt")
    session.wait_result(60)
    return [session]


def resume(claude, folder):
    first = Session(claude, folder, mode="auto")
    first.user("Reply with exactly: one")
    first.wait_result()
    first.close()
    second = Session(claude, folder, mode="auto", resume=first.session_id)
    second.control("i1", subtype="initialize")
    second.wait_control("i1")
    second.user("Reply with exactly: two")
    second.wait_result()
    return [first, second]


def questions(claude, folder):
    """A tool server's form, confirmation and link, called directly: no model is asked."""
    server = os.path.join(os.path.dirname(os.path.abspath(__file__)), "question_server.py")
    config = {"mcpServers": {"questions": {"command": "/usr/bin/python3", "args": ["-I", server]}}}
    session = Session(claude, folder, extra=["--strict-mcp-config", "--mcp-config", json.dumps(config)])
    session.control("i1", subtype="initialize")
    session.wait_control("i1")
    for attempt in range(40):
        session.control(f"s{attempt}", subtype="mcp_status")
        servers = session.wait_control(f"s{attempt}")["response"]["response"]["mcpServers"]
        if any(server["name"] == "questions" and server["status"] == "connected" for server in servers):
            break
        time.sleep(0.25)
    session.received = [line for line in session.received if line.get("type") != "control_response"]
    session.sent = [line for line in session.sent if line["request"]["subtype"] != "mcp_status"]
    for tool, answer in (("form", {"action": "accept", "content": {"name": "Ann", "daily": False}}),
                         ("confirm", {"action": "accept", "content": {}}), ("link", {"action": "accept"})):
        session.control(tool, subtype="mcp_call", server="questions", tool=f"mcp__questions__{tool}", arguments={})
        asked = session.wait(lambda line: line.get("type") == "control_request")
        session.send({"type": "control_response", "response": {
            "subtype": "success", "request_id": asked["request_id"], "response": answer}})
        session.wait_control(tool)
    return [session]


def send_now(claude, folder):
    """A message that waits behind a command, and the request that moves the command to the background.

    Sonnet, since haiku writes no progress updates."""
    with open(os.path.join(folder, "a.txt"), "w") as file:
        file.write("one\ntwo\n")
    for command in (["init", "-q"], ["add", "-A"],
                    ["-c", "user.name=t", "-c", "user.email=t@example.com", "commit", "-qm", "first"]):
        subprocess.run(["git", *command], cwd=folder, check=True)
    session = Session(claude, folder, mode="auto", extra=["--allowedTools", "Bash", "--effort", "low"], model="sonnet",
                      environment={"CLAUDE_CODE_BASH_EDIT_DIFF": "1"})
    session.control("i1", subtype="initialize")
    session.wait_control("i1")
    session.user("Run these with Bash, one call at a time, never in the background yourself, and before each call tell "
                 "me in three or more sentences what you found and what comes next: 1) sed -i '' 's/one/uno/' a.txt "
                 "2) python3 -c 'import time; time.sleep(20); print(5)' 3) cat a.txt. Then reply done.")
    session.wait(lambda line: line.get("subtype") == "task_started" and line.get("is_backgrounded") is False)
    session.user("how are you doing?")
    time.sleep(1)
    session.control("n1", subtype="background_tasks")
    session.wait_control("n1")
    session.wait_result()
    return [session]


SCENARIOS = {"initialize": initialize, "edit": edit, "approval": approval, "background-task": background_task,
             "interrupt": interrupt, "resume": resume, "questions": questions,
             "send-now": send_now}


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--claude", required=True)
    parser.add_argument("--scenario", required=True, choices=sorted(SCENARIOS))
    parser.add_argument("--out", required=True)
    options = parser.parse_args()

    folder = record_common.scratch_project(options.scenario)
    sessions = []
    try:
        sessions = SCENARIOS[options.scenario](options.claude, folder)
    except TimeoutError as error:
        print(f"FAIL {options.scenario}: {error}")
        return 1
    finally:
        close_all()

    files = {}
    for index, session in enumerate(sessions):
        suffix = "" if index == len(sessions) - 1 else f"-part{index + 1}"
        base = os.path.join(options.out, f"claude-{options.scenario}{suffix}")
        files[base + ".ndjson"] = [scrub.claude_line(line, folder) for line in session.received]
        files[base + ".sent.ndjson"] = [scrub.walk(line, folder) for line in session.sent]
    found = record_common.write_checked(files)
    for finding in found:
        print(f"PRIVATE {finding}")
    if found:
        print("FAIL nothing was written: extend scripts/cli/scrub.py, then record again")
    return 1 if found else 0


if __name__ == "__main__":
    sys.exit(main())
