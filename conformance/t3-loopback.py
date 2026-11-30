"""Test the production T3 bridge over real loopback sockets with a disposable runtime and a fake CLI."""
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


class IPv6Server(ThreadingHTTPServer):
    address_family = socket.AF_INET6


class Catalog(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        self.server.calls.append("unexpected GET")
        self.send_error(404)

    def do_POST(self):
        if self.path != "/mcp":
            self.server.calls.append("unexpected redirect destination")
            self.send_error(404)
            return
        if self.headers.get("Authorization") != "Bearer test-only":
            self.send_error(401)
            return
        msg = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        name = msg.get("params", {}).get("name", msg["method"])
        self.server.calls.append(name)
        if self.server.redirect:
            self.send_response(307)
            self.send_header("Location", "/other")
            self.end_headers()
            return
        if name == "notifications/initialized":
            self.send_response(202)
            self.end_headers()
            return
        if name == "initialize":
            result = {"protocolVersion": "2025-06-18", "capabilities": {}, "serverInfo": {"name": "local", "version": "1"}}
        else:
            content = {"projects": [], "nextCursor": None} if name == "t3_project_list" else {"providers": []}
            result = {"structuredContent": content, "content": [{"type": "text", "text": json.dumps(content)}]}
        body = json.dumps({"jsonrpc": "2.0", "id": msg["id"], "result": result}).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


def exercise(binary, root, ip, server_type, redirect):
    with server_type((ip, 0), Catalog) as server:
        server.calls = []
        server.redirect = redirect
        host = "[::1]" if ip == "::1" else ip
        (root / "userdata/server-runtime.json").write_text(json.dumps({"origin": f"http://{host}:{server.server_port}"}))
        log = root / "calls"
        log.write_text("")
        thread = threading.Thread(target=server.serve_forever)
        thread.start()
        try:
            result = subprocess.run([binary, "t3-bridge", "catalog"], capture_output=True, text=True, timeout=15,
                                    env={"PATH": "/usr/bin:/bin", "HOME": str(root), "T3CODE_HOME": str(root),
                                         "T3_BIN": str(root / "t3"), "TEST_LOG": str(log)})
        finally:
            server.shutdown()
            thread.join()
        assert log.read_text().splitlines() == ["issue", "revoke"]
        if redirect:
            assert result.returncode == 1 and "HTTP 307" in result.stderr, result.stderr
            assert server.calls == ["initialize"], server.calls
        else:
            assert result.returncode == 0, result.stderr
            assert json.loads(result.stdout)["projects"] == []
            assert server.calls == ["initialize", "notifications/initialized", "t3_project_list", "orchestrator_capabilities"]


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        (root / "userdata").mkdir()
        fake = root / "t3"
        fake.write_text("""#!/bin/sh
echo "$3" >> "$TEST_LOG"
case "$3" in
  issue) echo '{"token":"test-only","sessionId":"temporary"}' ;;
  revoke) exit 0 ;;
  *) exit 1 ;;
esac
""")
        fake.chmod(0o755)
        exercise(sys.argv[1], root, "127.0.0.1", ThreadingHTTPServer, False)
        exercise(sys.argv[1], root, "::1", IPv6Server, False)
        exercise(sys.argv[1], root, "127.0.0.1", ThreadingHTTPServer, True)
    print("T3 IPv4, IPv6 and authenticated redirect checks passed")
