#!/usr/bin/env python3
"""A small caching HTTP proxy for apt in the test VMs.

  aptproxy.py PORT CACHE_DIR

Runs on the host as a normal user (nothing installed). The VM's apt uses
it as its HTTP proxy (Acquire::http::Proxy "http://10.0.2.2:PORT") with
http:// sources: package files (.deb, .udeb) are kept in CACHE_DIR and
served from there next time; everything else (InRelease, Packages, ...)
is passed through, so the lists are always fresh. apt checks the
signatures and hashes as usual, so a cached file cannot be swapped.
Only plain HTTP is proxied (CONNECT is refused).
"""
import http.server
import os
import shutil
import socketserver
import sys
import tempfile
import urllib.error
import urllib.parse
import urllib.request

PORT = int(sys.argv[1])
CACHE = os.path.abspath(sys.argv[2])
os.makedirs(CACHE, exist_ok=True)
HOP = {"connection", "keep-alive", "proxy-connection", "transfer-encoding",
       "te", "trailer", "upgrade", "proxy-authorization"}


# The guest reaches the host as 10.0.2.2 (QEMU user networking); the proxy
# runs on the host, where that address is 127.0.0.1.
GUEST_HOST = "10.0.2.2"


def host_url(url):
    u = urllib.parse.urlsplit(url)
    if u.hostname != GUEST_HOST:
        return url
    netloc = "127.0.0.1" + (f":{u.port}" if u.port else "")
    return urllib.parse.urlunsplit(u._replace(netloc=netloc))


def cache_path(url):
    u = urllib.parse.urlsplit(url)
    if u.query or not u.path.endswith((".deb", ".udeb")) or ".." in u.path:
        return None
    if u.hostname == GUEST_HOST:  # a test repository on the host: rebuilt often
        return None
    return os.path.join(CACHE, u.hostname or "_", u.path.lstrip("/"))


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):
        pass

    def do_CONNECT(self):
        self.send_error(405, "HTTPS is not proxied: use http:// sources")

    def send_file(self, path):
        size = os.path.getsize(path)
        self.send_response(200)
        self.send_header("Content-Length", str(size))
        self.send_header("Content-Type", "application/vnd.debian.binary-package")
        self.send_header("X-Cache", "HIT")
        self.end_headers()
        if self.command != "HEAD":
            with open(path, "rb") as f:
                shutil.copyfileobj(f, self.wfile, 1 << 16)

    def do_HEAD(self):
        self.do_GET()

    def do_GET(self):
        url = self.path
        if not url.startswith("http://"):
            self.send_error(400, "absolute http:// URL expected")
            return
        cp = cache_path(url)
        if cp and os.path.isfile(cp) and "Range" not in self.headers:
            self.send_file(cp)
            return
        hdrs = {k: v for k, v in self.headers.items() if k.lower() not in HOP | {"host"}}
        req = urllib.request.Request(host_url(url), headers=hdrs, method=self.command)
        try:
            up = urllib.request.urlopen(req, timeout=60)
        except urllib.error.HTTPError as e:
            up = e
        except Exception as e:  # network error
            self.send_error(502, str(e))
            return
        with up:
            self.send_response(up.status if hasattr(up, "status") else up.code)
            for k, v in up.headers.items():
                if k.lower() not in HOP:
                    self.send_header(k, v)
            if "Content-Length" not in up.headers:
                self.send_header("Connection", "close")
                self.close_connection = True
            self.end_headers()
            if self.command == "HEAD":
                return
            keep = cp and getattr(up, "status", 0) == 200 and "Range" not in self.headers
            tmp = None
            if keep:
                os.makedirs(os.path.dirname(cp), exist_ok=True)
                tmp = tempfile.NamedTemporaryFile(dir=os.path.dirname(cp), delete=False)
            try:
                while True:
                    chunk = up.read(1 << 16)
                    if not chunk:
                        break
                    self.wfile.write(chunk)
                    if tmp:
                        tmp.write(chunk)
                if tmp:
                    tmp.close()
                    os.replace(tmp.name, cp)
                    tmp = None
            finally:
                if tmp:
                    tmp.close()
                    os.unlink(tmp.name)


class Server(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True
    allow_reuse_address = True


if __name__ == "__main__":
    Server(("127.0.0.1", PORT), Handler).serve_forever()
