#!/usr/bin/env python3
"""Serves pages with a Set-Cookie field and logs each request's path and fields as JSON lines."""
import http.server, json, sys, threading

log_path = sys.argv[2]
lock = threading.Lock()

# The page asks for /script-visible by XMLHttpRequest and by fetch, reports whether either shows it a
# Set-Cookie field, then names itself loaded.
PAGE = b"""<!doctype html><title>loading</title><img src=/image><script>
function exposes(text) { return /set-cookie/i.test(text) ? 1 : 0; }
function report(xhr, fetched) {
    var request = new XMLHttpRequest();
    request.open("GET", "/report?xhr=" + xhr + "&fetch=" + fetched, true);
    request.onload = function() { document.title = "loaded"; };
    request.send();
}
var request = new XMLHttpRequest();
request.open("GET", "/script-visible", true);
request.onload = function() {
    var xhr = exposes(request.getAllResponseHeaders() + " " + request.getResponseHeader("Set-Cookie"));
    if (!window.fetch)
        return report(xhr, 0);
    fetch("/script-visible").then(function(response) {
        var names = [];
        response.headers.forEach(function(value, name) { names.push(name + ": " + value); });
        report(xhr, exposes(names.join(" ") + " " + response.headers.get("Set-Cookie")));
    });
};
request.send();
</script>"""

class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def do_GET(self):
        with lock, open(log_path, "a") as log:
            log.write(json.dumps({"path": self.path, "fields": dict(self.headers.items())}) + "\n")
        page = self.path.startswith("/page")
        body = PAGE if page else b"ok"
        self.send_response(200)
        self.send_header("Content-Type", "text/html" if page else "text/plain")
        self.send_header("Content-Length", str(len(body)))
        if page or self.path == "/script-visible":
            self.send_header("Set-Cookie", "server_cookie=1; Path=/; Max-Age=600")
        self.end_headers()
        self.wfile.write(body)
    def log_message(self, *arguments):
        pass

http.server.ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), Handler).serve_forever()
