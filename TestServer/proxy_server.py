#!/usr/bin/env python3
import http.client
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlsplit


class ProxyHandler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def do_HEAD(self):
        self.forward(head_only=True)

    def do_GET(self):
        self.forward(head_only=False)

    def forward(self, head_only=False):
        target = urlsplit(self.path)
        if target.scheme not in ("http", "") or not target.netloc:
            self.send_error(400, "absolute URI required")
            return
        host = target.hostname or "127.0.0.1"
        port = target.port or 80
        path = target.path or "/"
        if target.query:
            path += "?" + target.query
        headers = {}
        for key, value in self.headers.items():
            if key.lower() not in ("host", "proxy-connection", "connection"):
                headers[key] = value
        headers["X-Proxy-Checked"] = "yes"
        connection = http.client.HTTPConnection(host, port, timeout=20)
        try:
            connection.request("HEAD" if head_only else "GET", path, headers=headers)
            response = connection.getresponse()
            body = response.read()
            self.send_response(response.status)
            for key, value in response.getheaders():
                if key.lower() not in ("transfer-encoding", "connection"):
                    self.send_header(key, value)
            self.end_headers()
            if not head_only:
                self.wfile.write(body)
        finally:
            connection.close()

    def log_message(self, fmt, *args):
        pass


def main():
    server = ThreadingHTTPServer(("127.0.0.1", 0), ProxyHandler)
    print(f"ready {server.server_address[1]}", flush=True)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    threading.Event().wait()


if __name__ == "__main__":
    main()
