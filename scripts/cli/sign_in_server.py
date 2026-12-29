#!/usr/bin/env python3
"""An MCP server over HTTP that wants a sign-in, for the CLI checks. Prints its address, then serves until killed.

Usage: python3 -I scripts/cli/sign_in_server.py
Opening the authorization address approves at once. See docs/notes/implementation-notes.md#cli-checks
"""
import json
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlencode, urlsplit

TOKEN = "shuttle-check-token"
TOOL = {"name": "codeword", "description": "Returns the code word.",
        "inputSchema": {"type": "object", "properties": {}}}


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *_):
        pass

    @property
    def base(self):
        return f"http://127.0.0.1:{self.server.server_port}"

    def answer(self, status, body=None, **headers):
        data = b"" if body is None else json.dumps(body).encode()
        self.send_response(status)
        if body is not None:
            self.send_header("Content-Type", "application/json")
        for name, value in headers.items():
            self.send_header(name.replace("_", "-"), value)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        url = urlsplit(self.path)
        if url.path.startswith("/.well-known/oauth-protected-resource"):
            self.answer(200, {"resource": self.base + "/mcp", "authorization_servers": [self.base]})
        elif url.path.startswith("/.well-known/oauth-authorization-server"):
            self.answer(200, {
                "issuer": self.base, "authorization_endpoint": self.base + "/authorize",
                "token_endpoint": self.base + "/token", "registration_endpoint": self.base + "/register",
                "response_types_supported": ["code"], "grant_types_supported": ["authorization_code", "refresh_token"],
                "code_challenge_methods_supported": ["S256"], "token_endpoint_auth_methods_supported": ["none"]})
        elif url.path == "/authorize":
            query = {name: values[0] for name, values in parse_qs(url.query).items()}
            back = urlencode({"code": "shuttle-check-code", "state": query.get("state", "")})
            self.answer(302, Location=query["redirect_uri"] + "?" + back)
        else:
            self.answer(405 if url.path == "/mcp" else 404)

    def do_POST(self):
        body = self.rfile.read(int(self.headers.get("Content-Length") or 0))
        path = urlsplit(self.path).path
        if path == "/register":
            self.answer(201, {**json.loads(body), "client_id": "shuttle-check"})
        elif path == "/token":
            self.answer(200, {"access_token": TOKEN, "token_type": "Bearer", "expires_in": 3600})
        elif path != "/mcp":
            self.answer(404)
        elif self.headers.get("Authorization") != "Bearer " + TOKEN:
            metadata = self.base + "/.well-known/oauth-protected-resource"
            self.answer(401, {}, WWW_Authenticate=f'Bearer resource_metadata="{metadata}"')
        else:
            self.serve(json.loads(body))

    def serve(self, message):
        if "id" not in message:
            return self.answer(202)
        results = {
            "initialize": lambda: {"protocolVersion": message["params"]["protocolVersion"],
                                   "capabilities": {"tools": {}},
                                   "serverInfo": {"name": "sign-in-check", "version": "1"}},
            "tools/list": lambda: {"tools": [TOOL]},
            "tools/call": lambda: {"content": [{"type": "text", "text": "heron"}]},
        }
        result = results.get(message["method"], dict)()
        self.answer(200, {"jsonrpc": "2.0", "id": message["id"], "result": result})


if __name__ == "__main__":
    server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    print(f"http://127.0.0.1:{server.server_port}/mcp", flush=True)
    server.serve_forever()
