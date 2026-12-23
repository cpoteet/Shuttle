#!/usr/bin/env python3
"""A tool server for the checks and recorders: each of its tools asks the user one kind of question.

Speaks MCP over stdio. `form`, `confirm` and `link` ask, then return what came back as "GOT <the answer>".
"""
import json
import sys

QUESTIONS = {
    "form": {"mode": "form", "message": "Set up the test server", "requestedSchema": {
        "type": "object", "required": ["name"], "properties": {
            "name": {"type": "string", "title": "Name"},
            "daily": {"type": "boolean", "title": "Daily"},
            "note": {"type": "string", "title": "Note", "default": "none"}}}},
    "confirm": {"mode": "form", "message": "Go ahead with the test?",
                "requestedSchema": {"type": "object", "properties": {}}},
    "link": {"mode": "url", "message": "Sign in to the test server", "elicitationId": "e1",
             "url": "https://example.com/sign-in?state=abc"},
}


def send(message):
    sys.stdout.write(json.dumps({"jsonrpc": "2.0", **message}) + "\n")
    sys.stdout.flush()


def main():
    waiting = {}
    for line in sys.stdin:
        message = json.loads(line)
        method, request_id = message.get("method"), message.get("id")
        if method == "initialize":
            send({"id": request_id, "result": {
                "protocolVersion": message["params"]["protocolVersion"], "capabilities": {"tools": {}},
                "serverInfo": {"name": "shuttle-questions", "version": "1"}}})
        elif method == "tools/list":
            send({"id": request_id, "result": {"tools": [
                {"name": name, "description": "Asks the user", "inputSchema": {"type": "object", "properties": {}}}
                for name in QUESTIONS]}})
        elif method == "tools/call":
            name = message["params"]["name"]
            waiting["ask-" + name] = request_id
            send({"id": "ask-" + name, "method": "elicitation/create", "params": QUESTIONS[name]})
        elif method is None and request_id in waiting:
            answer = json.dumps(message.get("result", message.get("error")), sort_keys=True)
            send({"id": waiting.pop(request_id), "result": {"content": [{"type": "text", "text": "GOT " + answer}]}})
        elif request_id is not None:
            send({"id": request_id, "result": {}})


if __name__ == "__main__":
    main()
