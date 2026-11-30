"""Exercise the shipped libcurl adapter against a loopback TLS server. Trust the fixture CA only on the test handle."""
from pathlib import Path
import ssl
import subprocess
import tempfile
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

module = Path(__file__).resolve().parents[1] / "packages/CPinnedHTTPS/Sources"


class Page(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        self.server.requests.append((self.headers["Host"], self.path))
        if self.path == "/redirect":
            self.send_response(302)
            self.send_header("Location", "/next")
        else:
            self.send_response(200)
        self.send_header("Content-Type", "text/html")
        self.end_headers()
        self.wfile.write(b"first bytes of a long title")
        self.wfile.flush()
        if self.path == "/slow":
            self.server.stop_waiting.wait(2)


with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp)

    def run(*args, **kwargs):
        return subprocess.run(args, cwd=root, check=True, capture_output=True, text=True, **kwargs).stdout

    # No trust-store changes. Only curl_easy_init in this test object is redirected to a constructor
    # that supplies the temporary CA. Routing, certificate hostname checks, TLS and reads use system libcurl.
    run("openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1", "-subj", "/CN=Fixture CA",
        "-keyout", "ca.key", "-out", "ca.crt")
    run("openssl", "req", "-newkey", "rsa:2048", "-nodes", "-subj", "/CN=preview.example",
        "-keyout", "server.key", "-out", "req")
    (root / "ext").write_text("subjectAltName=DNS:preview.example\nextendedKeyUsage=serverAuth\n")
    run("openssl", "x509", "-req", "-in", "req", "-CA", "ca.crt", "-CAkey", "ca.key", "-CAcreateserial",
        "-days", "1", "-extfile", "ext", "-out", "server.crt")
    (root / "test.c").write_text("""
#include <curl/curl.h>
#include <stdio.h>
#include <stdlib.h>
#include "CPinnedHTTPS.h"
CURL *fixture_init(void) {
    CURL *h = curl_easy_init();
    if (h) curl_easy_setopt(h, CURLOPT_CAINFO, "ca.crt");
    return h;
}
int main(int argc, char **argv) {
    unsigned char body[256];
    GnomeHTTPResult r = gnome_https_get(argv[1], "127.0.0.1", atoi(argv[2]), atol(argv[3]), body, atoi(argv[4]));
    printf("%ld\\n%s\\n%s\\n", r.status, r.content_type ? r.content_type : "", r.redirect ? r.redirect : "");
    fwrite(body, 1, r.count, stdout);
    gnome_http_free(r);
}
""")
    run("xcrun", "clang", "-I", str(module / "include"), "-Dcurl_easy_init=fixture_init", "-c",
        str(module / "PinnedHTTPS.c"), "-o", "adapter.o")
    run("xcrun", "clang", "-I", str(module / "include"), "adapter.o", "test.c", "-lcurl", "-o", "reader")
    with ThreadingHTTPServer(("127.0.0.1", 0), Page) as server:
        server.requests = []
        server.stop_waiting = threading.Event()
        tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        tls.load_cert_chain(root / "server.crt", root / "server.key")
        sni = []
        tls.set_servername_callback(lambda sock, name, context: sni.append(name))
        server.socket = tls.wrap_socket(server.socket, server_side=True)
        thread = threading.Thread(target=server.serve_forever)
        thread.start()
        try:
            def read(path, budget=3000, size=256, host="preview.example"):
                return run("./reader", "https://" + host + path, str(server.server_port), str(budget), str(size),
                           timeout=5).split("\n", 3)

            assert read("/large", size=5) == ["200", "text/html", "", "first"]
            assert read("/redirect")[2] == "https://preview.example/next"
            assert read("/slow", budget=500)[3] == "first bytes of a long title"
            assert read("/wrong-name", host="wrong.example")[0] == "0"
            assert server.requests == [("preview.example", "/large"), ("preview.example", "/redirect"), ("preview.example", "/slow")]
            assert sni == ["preview.example"] * 3 + ["wrong.example"]
        finally:
            server.stop_waiting.set()
            server.shutdown()
            thread.join()
print("Pinned TLS peer, SNI, certificate name, redirect, byte and time limits passed")
