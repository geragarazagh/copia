#!/usr/bin/env python3
# A local stand-in for web sites, for `copia-tests icons`: serves the folder given as its argument on 127.0.0.1 (a free
# port, printed first), sets a cookie on every answer, and writes each request's path and headers to <folder>/log.jsonl,
# so the test can see exactly what Copia sent: which pages and icons it asked for, and that no cookie went back.
import http.server
import json
import os
import sys

root = sys.argv[1]
log = os.path.join(root, "log.jsonl")


class Handler(http.server.SimpleHTTPRequestHandler):
    def __init__(self, *a, **k):
        super().__init__(*a, directory=root, **k)

    def do_GET(self):
        with open(log, "a") as f:
            f.write(json.dumps({"path": self.path, "headers": dict(self.headers.items())}) + "\n")
        super().do_GET()

    def end_headers(self):
        self.send_header("Set-Cookie", "tracker=1; Path=/")
        super().end_headers()

    def log_message(self, *a):
        pass


srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
print(srv.server_address[1], flush=True)
srv.serve_forever()
