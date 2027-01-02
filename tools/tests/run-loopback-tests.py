"""Exercise the real URLSession Ollama transport using synthetic localhost fixtures."""
import json
import base64
import hashlib
from urllib.parse import parse_qs
import os
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import subprocess
import sys
from threading import Thread
import time

requests = []
remote = []



def mcp(data):
    method = data["method"]
    if method == "notifications/initialized":
        assert "id" not in data
        return None
    if method == "initialize":
        result = {"protocolVersion": "2025-06-18", "capabilities": {"tools": {}},
                  "serverInfo": {"name": "fixture", "version": "1"}}
    elif method == "tools/list":
        if not data["params"]:
            result = {"tools": [], "nextCursor": "page2"}
        else:
            assert data["params"]["cursor"] == "page2"
            result = {"tools": [{"name": "echo", "annotations": {"readOnlyHint": True}, "inputSchema": {"type": "object"}}]}
    else:
        assert method == "tools/call" and data["params"]["name"] == "echo"
        value = data["params"]["arguments"]["value"]
        result = {"content": [{"type": "text", "text": value}], "isError": value == "reject"}
    return {"jsonrpc": "2.0", "id": data["id"], "result": result}


class Endpoint(BaseHTTPRequestHandler):
    @property
    def root(self):
        return "http://127.0.0.1:" + str(self.server.server_port)

    def fixture(self, status, data, challenge=None):
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        if challenge:
            self.send_header("WWW-Authenticate", challenge)
        self.end_headers()
        self.wfile.write(json.dumps(data).encode())

    def do_GET(self):
        assert "Authorization" not in self.headers
        if self.path == "/bounded":
            self.send_response(200)
            self.send_header("Transfer-Encoding", "chunked")
            self.end_headers()
            self.wfile.write(b"3\r\nabc\r\n3\r\ndef\r\n0\r\n\r\n")
        elif self.path == "/.well-known/oauth-protected-resource/secure":
            self.fixture(200,dict(resource=self.root+"/secure",authorization_servers=[self.root+"/tenant"]))
        elif self.path == "/.well-known/oauth-authorization-server/tenant":
            self.fixture(200,dict(issuer=self.root+"/tenant",registration_endpoint=self.root+"/register",
                authorization_endpoint=self.root+"/authorize",token_endpoint=self.root+"/token",
                code_challenge_methods_supported=["S256"]))
        else:
            self.fixture(404,{})

    def do_POST(self):
        raw = self.rfile.read(int(self.headers["Content-Length"]))
        if self.path == "/token":
            form = parse_qs(raw.decode())
            assert form["client_id"] == ["public"] and form["resource"] == [self.root+"/secure"]
            assert "Authorization" not in self.headers
            if form["grant_type"] == ["authorization_code"]:
                digest = hashlib.sha256(form["code_verifier"][0].encode()).digest()
                assert form["code"] == [base64.urlsafe_b64encode(digest).decode().rstrip("=")]
                self.fixture(200,dict(access_token="expired",refresh_token="rotate",token_type="Bearer",expires_in=3600))
            else:
                assert form["refresh_token"] == ["rotate"]
                self.fixture(200,dict(access_token="fresh",refresh_token="next",token_type="bearer",expires_in=3600))
            return
        data = json.loads(raw)
        if self.path == "/async":
            method = data["method"]
            if method == "notifications/initialized":
                self.fixture(202, {})
                return
            if method == "initialize":
                result = {"protocolVersion":"2025-11-25","capabilities":{"tools":{},"tasks":{"requests":{"tools":{"call":{}}}}}}
            elif method == "tools/list":
                result = {"tools":[dict(name=name, inputSchema={"type":"object"},annotations={"readOnlyHint":True},
                           execution={"taskSupport":"optional" if name=="batch" else "forbidden"})
                            for name in ("ask_data_copilot","get_run","batch")]}
            elif method == "tasks/get":
                assert data["params"]["taskId"] == "test"
                result = {"taskId":"test","status":"completed"}
            elif method == "tasks/result":
                result = {"content":[{"type":"text","text":"standard result"}]}
            else:
                name = data["params"]["name"]
                remote.append(name)
                if name == "batch":
                    assert "task" in data["params"]
                    result = {"task":{"taskId":"test","status":"working","pollInterval":1000}}
                elif name == "ask_data_copilot":
                    result = {"structuredContent":{"run_id":"fixture","status":"queued"}}
                else:
                    assert data["params"]["arguments"] == {"run_id":"fixture"}
                    result = {"structuredContent":{"run_id":"fixture","status":["running","finalizing","complete"][remote.count(name)-1],"answer":"daily data","progress":[{"kind":"command","text":"private trace"}]}}
            self.fixture(200,{"jsonrpc":"2.0","id":data["id"],"result":result})
            return
        if self.path == "/register":
            assert data["redirect_uris"][0].startswith("http://127.0.0.1:")
            assert data["token_endpoint_auth_method"] == "none"
            self.fixture(201,dict(client_id="public"))
            return
        if self.path in ("/secure", "/mcp"):
            if self.path == "/secure" and (self.headers.get("Authorization") != "Bearer fresh" or data["method"] == "tools/call"):
                self.fixture(401,{},'Bearer resource_metadata="'+self.root+'/.well-known/oauth-protected-resource/secure", scope="read"')
                return
            if data["method"] != "initialize":
                assert self.headers["MCP-Session-Id"] == "fixture"
                assert self.headers["MCP-Protocol-Version"] == "2025-06-18"
            result = mcp(data)
            if result is None:
                self.send_response(202)
                self.end_headers()
                return
            self.send_response(200)
            self.send_header("MCP-Session-Id", "fixture")
            raw = json.dumps(result).encode()
            if data["method"] == "tools/call":
                self.send_header("Content-Type", "text/event-stream")
                raw = b': keepalive\r\n\r\ndata: {"method":"notifications/progress"}\n\ndata: ' + raw + b'\r\n\r\n'
            else:
                self.send_header("Content-Type", "application/json")
            self.end_headers()
            self.wfile.write(raw)
            return
        assert self.path == "/api/chat" and data["stream"] is True
        assert "Authorization" not in self.headers
        model = data["model"]
        requests.append(model)
        if model == "unavailable":
            self.send_error(503, "Offline fixture")
            return
        self.send_response(200)
        self.send_header("Content-Type", "application/x-ndjson")
        self.end_headers()
        parts = ["第一段", "第二段"]
        if model == "side-b":
            parts = [model]
        if model == "dialog":
            turn = requests.count("dialog")
            expected = ["Start", "Part 1", "Continue", "Part 2", "Shorten it"][:turn*2-1]
            rows = data["messages"][1:]
            for row in rows:
                if row["role"] == "assistant":
                    assert row["content"].startswith("[") and not row["content"].startswith("[Ended "), rows
                    row["content"] = row["content"].split("] ", 1)[1]
            assert [m["content"] for m in rows] == expected, rows
            assert [m["role"] for m in rows] == ["user", "assistant", "user", "assistant", "user"][:len(expected)]
            parts = ["<in", "put>", f"Part {turn}", "</inp", "ut>"]
        for part in parts:
            payload = {"message": {"content": part}, "done": part == parts[-1]}
            try:
                self.wfile.write((json.dumps(payload, ensure_ascii=False) + "\n").encode())
                self.wfile.flush()
            except (BrokenPipeError, ConnectionResetError):
                return
            time.sleep(0.3 if model == "slow" else 0.02)


if __name__ == "__main__":
    if sys.argv[1:] == ["--stdio"]:
        for line in sys.stdin:
            response = mcp(json.loads(line))
            if response:
                print(json.dumps(response), flush=True)
        sys.exit(0)
    with ThreadingHTTPServer(("127.0.0.1", 0), Endpoint) as server:
        Thread(target=server.serve_forever, daemon=True).start()
        try:
            env = dict(os.environ, RICHER_TEST_PORT=str(server.server_port), MCP_PYTHON=sys.executable, MCP_FIXTURE=str(Path(__file__).resolve()))
            subprocess.run([Path(__file__).with_name("run-agent-tests.sh"), *sys.argv[1:]],
                           env=env, check=True, timeout=180)
        finally:
            server.shutdown()
    assert remote == ["ask_data_copilot", "get_run", "get_run", "get_run", "batch"], remote
    print("PASS: one submission, running → finalizing → complete, one standard async task")
    assert sorted(requests) == ["dialog"] * 3 + ["side-b", "slow", "success", "unavailable"], requests
    print("PASS: loopback received exactly seven explicit model requests")
