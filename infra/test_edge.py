"""Loopback-only Nginx routing test with disposable TLS and a recording upstream."""
import http.client
import json
import os
from pathlib import Path
import socket
import ssl
import subprocess
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, HTTPServer

ROOT = Path(__file__).resolve().parent
API, EDITOR = "api.example.org", "editor.example.org"
LOCAL = "127.0.0.1"
seen = []


class Upstream(BaseHTTPRequestHandler):
    def do_GET(self):
        seen.append((self.path, self.headers))
        self.send_response(304 if self.headers.get("If-None-Match") else 200)
        self.send_header("Set-Cookie", "test=1")
        self.end_headers()

    do_HEAD = do_GET

    def log_message(self, *args):
        pass


def free_port():
    with socket.socket() as sock:
        sock.bind((LOCAL, 0))
        return sock.getsockname()[1]


def request(port, path, host=API, sni=API, method="GET", tag=False):
    with socket.create_connection((LOCAL, port), timeout=3) as raw:
        ctx = context if sni else ssl.create_default_context(cafile=str(cert))
        if not sni:
            ctx.check_hostname = False
        with ctx.wrap_socket(raw, server_hostname=sni) as conn:
            extra = 'If-None-Match: "test"\r\n' if tag else ""
            conn.sendall((f"{method} {path} HTTP/1.1\r\nHost: {host}\r\n"
                          "Cookie: test=1\r\nAuthorization: test\r\n"
                          f"X-Forwarded-For: bad\r\n{extra}Connection: close\r\n\r\n").encode())
            response = http.client.HTTPResponse(conn)
            response.begin()
            if port == edge:
                assert not response.getheader("Set-Cookie")
            return response.status


def tests():
    paths = json.loads((ROOT.parent / "backend/openapi.json").read_text())["paths"]
    for path in paths:
        path = path.replace("{id}", "00000000-0000-4000-8000-000000000001")
        assert request(edge, path) == 200
        route, headers = seen[-1]
        assert route == path and headers["Host"] == API
        assert headers["X-Forwarded-For"] == LOCAL and headers["X-Forwarded-Proto"] == "https"
        assert not headers.get("Authorization") and not headers.get("Cookie")
    assert request(edge, "/v2/schedules?since=1", tag=True) == 304
    assert seen[-1][0].endswith("?since=1")
    assert request(edge, "/v1/catalog", method="HEAD") == 200
    assert request(private, "/editor/login/", EDITOR, EDITOR) == 200
    count = len(seen)
    for path in ("/", "/editor/login/", "/static/a", "/v1/../editor/", "/v1/%2e%2e/editor/",
                 "//v1/catalog", "/v1/catalog/invalid", "/v1/private", "/v2/catalog", "/v1/catalog/"):
        assert request(edge, path) == 404, path
    for method in ("POST", "PUT", "DELETE", "OPTIONS", "PATCH"):
        assert request(edge, "/v1/catalog", method=method) == 405
    for sni, host in ((EDITOR, EDITOR), (EDITOR, API), (API, EDITOR), (None, API)):
        try:
            status = request(edge, "/v1/catalog", host, sni)
        except (ssl.SSLError, http.client.RemoteDisconnected, ConnectionResetError):
            pass
        else:
            assert status in (400, 421)
    assert len(seen) == count
    print("PASS: OpenAPI, HEAD, ETag, headers, editor isolation, Host/SNI, paths and methods")


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Assertions required")
    with tempfile.TemporaryDirectory() as tmp, HTTPServer((LOCAL, 0), Upstream) as app:
        d = Path(tmp)
        edge, private, health = free_port(), free_port(), free_port()
        assert len({edge, private, health}) == 3
        cert = d / "fullchain.pem"
        subprocess.run(["openssl", "req", "-x509", "-nodes", "-newkey", "ec",
                        "-pkeyopt", "ec_paramgen_curve:prime256v1", "-days", "1",
                        "-subj", "/CN=" + API, "-addext", f"subjectAltName=DNS:{API},DNS:{EDITOR}",
                        "-keyout", d / "key.pem", "-out", cert], check=True)
        context = ssl.create_default_context(cafile=str(cert))
        config = (ROOT / "nginx.conf.in").read_text().replace("@DOMAIN@", "example.org")
        for old, new in [("include /etc/nginx/mime.types;", ""), ("/tmp/", tmp + "/"),
                         ("/tls/", tmp + "/"), ("app:8000", f"{LOCAL}:{app.server_port}"),
                         ("127.0.0.1:8080", f"{LOCAL}:{health}"), ("listen 9443", f"listen {LOCAL}:{edge}"),
                         ("listen 8443", f"listen {LOCAL}:{private}")]:
            config = config.replace(old, new)
        (d / "test.conf").write_text(config)
        threading.Thread(target=app.serve_forever, daemon=True).start()
        proc = subprocess.Popen([os.getenv("NGINX_BIN", "nginx"), "-p", tmp, "-e", "stderr",
                                 "-c", str(d / "test.conf"), "-g", "daemon off;"])
        try:
            for _ in range(60):
                if proc.poll() is not None:
                    raise RuntimeError("nginx failed")
                try:
                    with socket.create_connection((LOCAL, health), timeout=1):
                        break
                except OSError:
                    time.sleep(.05)
            tests()
        finally:
            proc.terminate()
            proc.wait(timeout=5)
            app.shutdown()
