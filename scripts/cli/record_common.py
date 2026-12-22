"""What both recorders share: a clean environment, a scratch project, and a checked write."""
import json
import os
import signal
import subprocess
import tempfile

import private_check

FOREIGN = ("CLAUDE", "ANTHROPIC", "MCP_", "CODEX_", "OPENAI_")


def clean_environment():
    return {key: value for key, value in os.environ.items() if not key.startswith(FOREIGN)}


def scratch_project(scenario):
    """A new folder of its own, so the recording's paths can be replaced by one fixed path."""
    return os.path.realpath(tempfile.mkdtemp(prefix=f"shuttle-record-{scenario}-"))


def stop(process, grace=15):
    """Closes stdin, waits, then kills only the process group this recorder started."""
    try:
        process.stdin.close()
    except OSError:
        pass
    try:
        process.wait(grace)
    except subprocess.TimeoutExpired:
        try:
            os.killpg(process.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        process.wait(5)


def write_checked(files):
    """Writes each `path: lines` only when no line of any file holds something private; returns the findings."""
    found = []
    encoded = {}
    for path, lines in files.items():
        encoded[path] = [json.dumps(line, separators=(",", ":"), ensure_ascii=False) for line in lines]
        for number, line in enumerate(encoded[path], 1):
            found += [f"{os.path.basename(path)}:{number}: {label}" for label in private_check.findings(line)]
    if found:
        return found
    for path, lines in encoded.items():
        os.makedirs(os.path.dirname(os.path.abspath(path)), exist_ok=True)
        with open(path, "w") as file:
            file.write("".join(line + "\n" for line in lines))
        print(f"wrote {path} ({len(lines)} lines)")
    return []
