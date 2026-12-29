#!/usr/bin/env python3
"""Tests for the recording tools. Run: python3 -I scripts/cli/test_tools.py"""
import json
import os
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
FIXTURES = os.path.join(HERE, "..", "..", "Packages", "Tests")
CLAUDE_FIXTURE = os.path.join(FIXTURES, "ClaudeEngineTests", "Fixtures", "claude-permission-prompt-write.ndjson")
CODEX_FIXTURE = os.path.join(FIXTURES, "CodexEngineTests", "Fixtures", "codex-approval-command-accept.jsonl")


def run(script, *arguments):
    return subprocess.run([sys.executable, "-I", os.path.join(HERE, script), *arguments], capture_output=True,
                          text=True)


def write_lines(folder, name, lines):
    path = os.path.join(folder, name)
    with open(path, "w") as file:
        for line in lines:
            file.write(json.dumps(line) + "\n")
    return path


def read_lines(path):
    with open(path) as file:
        return [json.loads(line) for line in file if line.strip()]


class ShapeDiffTests(unittest.TestCase):
    def test_a_file_against_itself_is_silent(self):
        for fixture in (CLAUDE_FIXTURE, CODEX_FIXTURE):
            result = run("shape_diff.py", fixture, fixture)
            self.assertEqual((result.returncode, result.stdout), (0, ""))

    def test_an_added_key_is_reported_with_its_path(self):
        with tempfile.TemporaryDirectory() as folder:
            lines = read_lines(CLAUDE_FIXTURE)
            for line in lines:
                if line.get("type") == "result":
                    line["usage"] = dict(line.get("usage") or {}, brand_new={"inner": 1})
            changed = write_lines(folder, "changed.ndjson", lines)
            result = run("shape_diff.py", CLAUDE_FIXTURE, changed)
            self.assertEqual(result.returncode, 1)
            self.assertEqual(result.stdout.splitlines(), ["+ result/success: usage.brand_new.inner"])

    def test_a_removed_key_is_reported_unless_only_additions_count(self):
        with tempfile.TemporaryDirectory() as folder:
            lines = read_lines(CLAUDE_FIXTURE)
            for line in lines:
                if line.get("type") == "result":
                    line.pop("num_turns")
            changed = write_lines(folder, "changed.ndjson", lines)
            result = run("shape_diff.py", CLAUDE_FIXTURE, changed)
            self.assertEqual((result.returncode, result.stdout.splitlines()), (1, ["- result/success: num_turns"]))
            self.assertEqual(run("shape_diff.py", "--added-only", CLAUDE_FIXTURE, changed).returncode, 0)

    def test_a_new_kind_of_line_is_reported_as_a_shape(self):
        with tempfile.TemporaryDirectory() as folder:
            lines = read_lines(CLAUDE_FIXTURE) + [{"type": "system", "subtype": "brand_new", "text": "x"}]
            changed = write_lines(folder, "changed.ndjson", lines)
            result = run("shape_diff.py", CLAUDE_FIXTURE, changed)
            self.assertEqual(result.stdout.splitlines(), ["+ shape system/brand_new"])

    def test_a_folder_stands_for_every_recording_in_it(self):
        with tempfile.TemporaryDirectory() as folder:
            write_lines(folder, "claude-a.ndjson", [{"type": "result", "subtype": "success", "a": 1}])
            write_lines(folder, "claude-b.ndjson", [{"type": "result", "subtype": "success", "b": 1}])
            write_lines(folder, "claude-b.sent.ndjson", [{"type": "user", "sent": 1}])
            new = write_lines(tempfile.mkdtemp(dir=folder), "new.ndjson",
                              [{"type": "result", "subtype": "success", "a": 1, "b": 2, "c": 3}])
            result = run("shape_diff.py", "--added-only", folder, new)
            self.assertEqual(result.stdout.splitlines(), ["+ result/success: c"])

    def test_values_and_list_lengths_do_not_matter(self):
        with tempfile.TemporaryDirectory() as folder:
            old = write_lines(folder, "old.ndjson", [{"type": "result", "subtype": "success", "list": [{"a": 1}]}])
            new = write_lines(folder, "new.ndjson", [{"type": "result", "subtype": "success",
                                                      "list": [{"a": 2}, {"a": "text"}]}])
            self.assertEqual(run("shape_diff.py", old, new).returncode, 0)

    def test_keys_that_are_ids_are_collapsed(self):
        with tempfile.TemporaryDirectory() as folder:
            def line(tool, scope):
                return {"type": "stream_event", "event": {"type": "message_delta", "uses": {tool: {"outcome": 1}},
                                                          "scopes": {scope: {"at_limit": False}}}}
            old = write_lines(folder, "old.ndjson", [line("toolu_012aR17z6HLSrzcyWLhN7PXr", "264d05e766ec")])
            new = write_lines(folder, "new.ndjson", [line("toolu_01VLKdPQhs7hAScZbvGw5ofo", "0f3a99c1d2e4"),
                                                      line("01a29542-1262-7ca1-9176-2a83919c6cb2", "0f3a99c1d2e4")])
            self.assertEqual(run("shape_diff.py", old, new).returncode, 0)

    def test_tool_input_is_not_compared(self):
        with tempfile.TemporaryDirectory() as folder:
            def line(tool_input):
                return {"type": "assistant", "message": {"content": [{"type": "tool_use", "input": tool_input}]}}
            old = write_lines(folder, "old.ndjson", [line({"command": "ls"})])
            new = write_lines(folder, "new.ndjson", [line({"file_path": "a.txt", "content": "x"})])
            self.assertEqual(run("shape_diff.py", old, new).returncode, 0)

    def test_codex_answers_are_grouped_by_the_request_they_answer(self):
        with tempfile.TemporaryDirectory() as folder:
            lines = read_lines(CODEX_FIXTURE)
            first = next(line for line in lines if line["dir"] == "client" and line["msg"].get("method") == "initialize")
            for line in lines:
                if line["dir"] == "server" and line["msg"].get("id") == first["msg"]["id"] and "result" in line["msg"]:
                    line["msg"]["result"]["brandNew"] = True
            changed = write_lines(folder, "changed.jsonl", lines)
            result = run("shape_diff.py", CODEX_FIXTURE, changed)
            self.assertEqual(result.stdout.splitlines(), ["+ server answer to initialize: result.brandNew"])


class ScrubTests(unittest.TestCase):
    def setUp(self):
        import scrub
        self.scrub = scrub
        self.home = os.path.expanduser("~")
        self.user = os.path.basename(self.home)

    def test_home_user_email_and_tokens_are_replaced(self):
        text = (f"{self.home}/project and -Users-{self.user}-project by {self.user}, someone@example.org, "
                "Bearer abc.def-123 and sk-ant-REDACTME0123456789")
        cleaned = self.scrub.text(text)
        self.assertNotIn(self.user, cleaned)
        self.assertNotIn("someone@example.org", cleaned)
        self.assertNotIn("abc.def-123", cleaned)
        self.assertNotIn("REDACTME", cleaned)
        self.assertIn("/Users/me/project", cleaned)

    def test_github_tokens_are_replaced(self):
        cleaned = self.scrub.text("token ghp_" + "a1B2" * 9 + " and github_pat_" + "a1B2_" * 8)
        self.assertEqual(cleaned, "token REDACTED and REDACTED")

    def test_the_scratch_folder_becomes_a_fixed_path(self):
        cleaned = self.scrub.text("cwd is /private/tmp/shuttle-record-x/edit here", scratch="/private/tmp/shuttle-record-x/edit")
        self.assertEqual(cleaned, "cwd is /work here")

    def test_the_scratch_folders_dashed_name_goes_too(self):
        scratch = "/private/var/folders/aa/x_y/T/shuttle-record-send-now-ab_1"
        dashed = "-private-var-folders-aa-x-y-T-shuttle-record-send-now-ab-1"
        self.assertEqual(self.scrub.text(f"/private/tmp/claude-502/{dashed}/s/tasks/b.output", scratch),
                         "/tmp/capture/s/tasks/b.output")
        self.assertEqual(self.scrub.text(f"projects/{dashed}/s.jsonl", scratch), "projects/-work/s.jsonl")

    def test_pieces_of_tool_input_are_blanked(self):
        line = {"type": "stream_event", "event": {"type": "content_block_delta", "index": 1,
                                                  "delta": {"type": "input_json_delta", "partial_json": "var-fol"}}}
        self.assertEqual(self.scrub.claude_line(line)["event"]["delta"], {"type": "input_json_delta", "partial_json": ""})
        words = {"type": "stream_event", "event": {"delta": {"type": "text_delta", "text": "hi"}}}
        self.assertEqual(self.scrub.claude_line(words), words)

    def test_claude_account_block_keeps_only_approved_fields(self):
        answer = {"type": "control_response", "response": {"subtype": "success", "request_id": "i1", "response": {
            "models": [{"value": "haiku"}], "commands": [{"name": "mine"}], "agents": [{"name": "mine"}],
            "account": {"email": "someone@example.org", "organization": "Org", "subscriptionType": "Max"},
            "pid": 1, "stored_login_organization_uuid": "x", "claude_code_version": "2.1.352"}}}
        cleaned = self.scrub.claude_line(answer)
        inner = cleaned["response"]["response"]
        self.assertEqual(sorted(inner), ["_trimmed", "claude_code_version", "models"])

    def test_claude_hook_lines_keep_their_names_only(self):
        line = {"type": "system", "subtype": "hook_response", "session_id": "s", "uuid": "u", "stdout": "secret",
                "hook_name": "SessionStart:startup"}
        self.assertEqual(self.scrub.claude_line(line), {"type": "system", "subtype": "hook_response",
                                                         "session_id": "s", "uuid": "u"})

    def test_claude_init_keeps_only_approved_fields(self):
        line = {"type": "system", "subtype": "init", "session_id": "s", "model": "haiku", "tools": ["Bash"],
                "mcp_servers": [{"name": "mine"}], "claude_code_version": "2.1.352", "cwd": "/work"}
        self.assertEqual(sorted(self.scrub.claude_line(line)),
                         ["claude_code_version", "cwd", "model", "session_id", "subtype", "type"])

    def test_codex_account_notifications_keep_only_approved_fields(self):
        note = {"dir": "server", "t": 1, "msg": {"method": "account/updated", "params": {
            "authMode": "chatgpt", "planType": "pro", "reason": "ready", "email": "a@b.co"}}}
        self.assertEqual(self.scrub.codex_line(note, {})["msg"]["params"], {"authMode": "chatgpt", "reason": "ready"})
        limits = {"dir": "server", "t": 2, "msg": {"method": "account/rateLimits/updated", "params": {"rateLimits": {
            "primary": {"usedPercent": 12, "resetsAt": 1}, "planType": "pro", "credits": {"balance": "9.00"},
            "limitId": "codex", "brandNew": {"anything": 1}}}}}
        self.assertEqual(self.scrub.codex_line(limits, {})["msg"]["params"], {"rateLimits": {
            "primary": {"usedPercent": 12, "resetsAt": 1}, "limitId": "codex"}})

    def test_codex_account_and_config_answers_lose_their_content(self):
        requests = {7: "account/read", 8: "config/read"}
        for request_id in requests:
            answer = {"dir": "server", "t": 2, "msg": {"id": request_id, "result": {"account": {"email": "a@b.co"}}}}
            self.assertEqual(self.scrub.codex_line(answer, requests)["msg"]["result"], {"_trimmed": True})
        asked = {"dir": "server", "t": 3, "msg": {"method": "account/login/completed", "params": {"token": "x"}}}
        self.assertEqual(self.scrub.codex_line(asked, requests)["msg"]["params"], {"_trimmed": True})

    def test_codex_remote_control_loses_the_mac_it_names(self):
        line = {"dir": "server", "t": 3, "msg": {"method": "remoteControl/status/changed", "params": {
            "status": "disabled", "serverName": "Anns-MacBook.local", "installationId": "12ab34cd-1", "environmentId": None}}}
        self.assertEqual(self.scrub.codex_line(line, {})["msg"]["params"], {
            "status": "disabled", "serverName": "host.local",
            "installationId": "00000000-0000-0000-0000-000000000000", "environmentId": None})

    def test_other_codex_messages_keep_their_shape(self):
        line = {"dir": "server", "t": 3, "msg": {"method": "turn/started", "params": {"turn": {"id": "t1"}}}}
        self.assertEqual(self.scrub.codex_line(line, {}), line)


class RecorderTests(unittest.TestCase):
    def test_claude_approves_only_the_expected_write_in_its_folder(self):
        import record_claude
        folder = os.path.realpath(tempfile.mkdtemp())
        inside = {"subtype": "can_use_tool", "tool_name": "Write",
                  "input": {"file_path": os.path.join(folder, "note.txt"), "content": "hello"}}
        self.assertTrue(record_claude.is_expected_write(inside, folder))
        relative = dict(inside, input={"file_path": "note.txt", "content": "hello"})
        self.assertTrue(record_claude.is_expected_write(relative, folder))
        for other in (dict(inside, tool_name="Bash", input={"command": "rm -rf ~"}),
                      dict(inside, input={"file_path": "/etc/hosts", "content": "x"}),
                      dict(inside, input={"file_path": os.path.join(folder, "..", "out.txt"), "content": "x"}),
                      dict(inside, input={"file_path": os.path.join(folder, "other.txt"), "content": "x"}),
                      dict(inside, input="not an object")):
            self.assertFalse(record_claude.is_expected_write(other, folder), other)

    def test_codex_approves_only_the_expected_command_in_its_folder(self):
        import record_codex
        folder = os.path.realpath(tempfile.mkdtemp())
        asked = {"command": "/bin/zsh -lc 'touch a1.txt'", "cwd": folder}
        self.assertTrue(record_codex.is_expected_command(asked, folder, "touch a1.txt"))
        for other in (dict(asked, command="/bin/zsh -lc 'rm -rf ~'"),
                      dict(asked, command="/bin/zsh -lc 'touch a1.txt && curl example.org'"),
                      dict(asked, cwd="/tmp"), {"command": None, "cwd": folder}, {}):
            self.assertFalse(record_codex.is_expected_command(other, folder, "touch a1.txt"), other)

    def test_a_started_process_is_stopped_even_when_the_scenario_fails(self):
        import record_claude
        folder = tempfile.mkdtemp()
        stub = os.path.join(folder, "claude")
        with open(stub, "w") as file:
            file.write("#!/bin/sh\nexec sleep 300\n")
        os.chmod(stub, 0o755)
        session = record_claude.Session(stub, folder)
        self.assertIsNone(session.process.poll())
        self.assertIn(session, record_claude.STARTED)
        record_claude.close_all(grace=1)
        self.assertIsNotNone(session.process.poll())


class PrivateCheckTests(unittest.TestCase):
    def check(self, text):
        with tempfile.TemporaryDirectory() as folder:
            path = os.path.join(folder, "capture.ndjson")
            with open(path, "w") as file:
                file.write(text + "\n")
            return run("private_check.py", path)

    def test_clean_text_passes(self):
        result = self.check('{"cwd":"/Users/me/project","mail":"me@example.com"}')
        self.assertEqual((result.returncode, result.stdout), (0, ""))

    def test_the_home_folder_fails_and_names_the_line(self):
        result = self.check('{"cwd":"' + os.path.expanduser("~") + '/project"}')
        self.assertEqual(result.returncode, 1)
        self.assertIn("capture.ndjson:1: home folder", result.stdout)

    def test_the_user_name_fails(self):
        self.assertEqual(self.check("written by " + os.path.basename(os.path.expanduser("~"))).returncode, 1)

    def test_the_temporary_folder_fails(self):
        self.assertIn("temporary folder", self.check("/tmp/-private-var-folders-aa-b/x").stdout)
        self.assertIn("temporary folder", self.check("/private/var/folders/aa/" + "b" * 30 + "/T").stdout)
        self.assertIn("temporary folder", self.check("/var/folders/aa/" + "b" * 30 + "/T").stdout)

    def test_an_email_address_fails(self):
        self.assertIn("email address", self.check('{"email":"someone@example.org"}').stdout)

    def test_a_token_fails(self):
        self.assertIn("token", self.check('{"key":"sk-ant-api03-abcdefghijklmnop"}').stdout)
        self.assertIn("token", self.check('{"auth":"Bearer abcdef0123456789abcdef"}').stdout)

    def test_github_tokens_fail(self):
        for token in ("ghp_" + "a1B2" * 9, "github_pat_" + "a1B2_" * 8, "gho_" + "Z9y8" * 9):
            self.assertIn("token", self.check('{"key":"' + token + '"}').stdout, token[:8])

    def test_the_macs_name_and_installation_fail(self):
        self.assertIn("computer", self.check('{"serverName":"Anns-MacBook.local"}').stdout)
        self.assertIn("computer", self.check('{"installationId": "12ab34cd-0000-0000-0000-000000000000"}').stdout)
        clean = '{"serverName":"host.local","installationId":"00000000-0000-0000-0000-000000000000"}'
        self.assertEqual(self.check(clean).returncode, 0)

    def test_the_output_never_repeats_what_it_found(self):
        result = self.check('{"email":"someone@example.org"}')
        self.assertNotIn("someone@example.org", result.stdout)

    def test_every_committed_fixture_passes(self):
        paths = []
        for target in ("ClaudeEngineTests", "CodexEngineTests"):
            for folder, _, names in os.walk(os.path.join(FIXTURES, target, "Fixtures")):
                paths += [os.path.join(folder, name) for name in names if name.endswith((".ndjson", ".jsonl", ".json"))]
        self.assertGreater(len(paths), 200)
        result = run("private_check.py", *paths)
        self.assertEqual((result.returncode, result.stdout), (0, ""))


if __name__ == "__main__":
    unittest.main()
