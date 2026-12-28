"""Exercise the real URLSession Ollama transport using synthetic localhost fixtures."""
import json
import os
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import subprocess
import sys
from threading import Thread
import time

requests = []


class Endpoint(BaseHTTPRequestHandler):
    def do_POST(self):
        data = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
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
        for part in ["第一段", "第二段"]:
            payload = {"message": {"content": part}, "done": part == "第二段"}
            try:
                self.wfile.write((json.dumps(payload, ensure_ascii=False) + "\n").encode())
                self.wfile.flush()
            except (BrokenPipeError, ConnectionResetError):
                return
            time.sleep(0.3 if model == "slow" else 0.02)


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), Endpoint) as server:
        Thread(target=server.serve_forever, daemon=True).start()
        try:
            env = dict(os.environ, RICHER_TEST_PORT=str(server.server_port))
            subprocess.run([Path(__file__).with_name("run-agent-tests.sh"), *sys.argv[1:]],
                           env=env, check=True, timeout=90)
        finally:
            server.shutdown()
    assert sorted(requests) == ["slow", "success", "unavailable"], requests
    print("PASS: loopback received exactly three explicit requests")
