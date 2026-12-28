"""Exercise the real URLSession Ollama transport using synthetic localhost fixtures."""
import json
import os
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import subprocess
import sys
from threading import Thread, Barrier
import time

requests = []
parallel = Barrier(2, timeout=5)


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
    def do_POST(self):
        data = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        if self.path == "/mcp":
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
        if model in ("side-a", "side-b"):
            parallel.wait()
            parts = [model]
        if model == "dialog":
            turn = requests.count("dialog")
            expected = ["Start", "Part 1", "Continue", "Part 2", "Shorten it"][:turn*2-1]
            rows = data["messages"][1:]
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
                           env=env, check=True, timeout=90)
        finally:
            server.shutdown()
    assert sorted(requests) == ["dialog"] * 3 + ["side-a", "side-b", "slow", "success", "unavailable"], requests
    print("PASS: loopback received exactly eight explicit model requests")
