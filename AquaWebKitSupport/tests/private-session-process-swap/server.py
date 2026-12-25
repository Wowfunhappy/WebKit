#!/usr/bin/env python3
"""/start sets a cookie and redirects by script to /destination, which carries Cross-Origin-Opener-Policy; /isolated is cross-origin isolated; /redirect answers 302 to /third on 127.0.0.1. Logs each request's path and Cookie field."""
import http.server, json, sys, threading

log_path = sys.argv[2]
lock = threading.Lock()
PAGES = {
    "/start": (b"<!doctype html><title>start</title><script>setTimeout(function() { location.href = '/destination'; }, 200);</script>",
        {"Set-Cookie": "session=persistent; Path=/; Max-Age=600"}),
    "/first": (b"<!doctype html><title>first</title>", {}),
    "/second": (b"<!doctype html><title>second</title>", {}),
    "/third": (b"<!doctype html><title>third</title>", {}),
    "/destination": (b"<!doctype html><title>destination</title>", {"Cross-Origin-Opener-Policy": "same-origin"}),
    "/isolated": (b"<!doctype html><title>isolated</title>", {"Cross-Origin-Opener-Policy": "same-origin", "Cross-Origin-Embedder-Policy": "require-corp"}),
}

class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def do_GET(self):
        with lock, open(log_path, "a") as log:
            log.write(json.dumps({"path": self.path, "cookie": self.headers.get("Cookie", "")}) + "\n")
        body, fields = PAGES.get(self.path, (b"", {}))
        if self.path == "/redirect":
            self.send_response(302)
            self.send_header("Location", "http://127.0.0.1:%s/third" % sys.argv[1])
        else:
            self.send_response(200 if self.path in PAGES else 404)
        self.send_header("Content-Type", "text/html")
        self.send_header("Content-Length", str(len(body)))
        for name, value in fields.items():
            self.send_header(name, value)
        self.end_headers()
        self.wfile.write(body)
    def log_message(self, *arguments):
        pass

http.server.ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), Handler).serve_forever()
