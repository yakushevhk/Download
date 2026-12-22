#!/usr/bin/env python3
import argparse
import hashlib
import os
import random
import re
import sys
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import unquote, urlparse

from make_webseed_torrent import FILES as TORRENT_FILES, pattern_slice

BLOCK_SIZE = 64 * 1024
rng = random.Random(1234)
BLOCK = bytes(rng.randrange(0, 256) for _ in range(BLOCK_SIZE))
FILE_SIZE = 6 * 1024 * 1024
SMALL_SIZE = 512 * 1024


def content(length):
    repeats, tail = divmod(length, BLOCK_SIZE)
    return BLOCK * repeats + BLOCK[:tail]


FILES = {
    "/file.bin": content(FILE_SIZE),
    "/slow.bin": content(FILE_SIZE),
    "/small.bin": content(SMALL_SIZE),
    "/small.mp4": content(SMALL_SIZE),
    "/norange.bin": content(SMALL_SIZE),
    "/unknown.bin": content(SMALL_SIZE),
    "/slowunknown.bin": content(SMALL_SIZE),
    "/emptyunknown.bin": b"",
    "/flaky.bin": content(SMALL_SIZE),
    "/uagent.bin": content(SMALL_SIZE),
}

flaky_lock = threading.Lock()
flaky_failures = {"count": 0}

WEB = {
    "/index.html": (b'<html><head><link href="/style.css" rel="stylesheet"><script src="/script.js"></script></head><body><a href="/about.html">About</a><img src="/pixel.png"></body></html>', "text/html"),
    "/about.html": (b'<html><body><a href="/index.html">Home</a></body></html>', "text/html"),
    "/style.css": (b'body { color: black }', "text/css"),
    "/script.js": (b'console.log("ok")', "application/javascript"),
    "/pixel.png": (bytes.fromhex("89504e470d0a1a0a0000000d49484452000000010000000108060000001f15c4890000000a49444154789c6360010000020001e221bc330000000049454e44ae426082"), "image/png"),
}

print("file.bin sha256", hashlib.sha256(FILES["/file.bin"]).hexdigest(), file=sys.stderr)
print("small.bin sha256", hashlib.sha256(FILES["/small.bin"]).hexdigest(), file=sys.stderr)


class Handler(BaseHTTPRequestHandler):
    server_version = "SwiftLoadRangeTest/1.0"

    def log_message(self, fmt, *args):
        pass

    def do_HEAD(self):
        self._respond(head_only=True)

    def do_GET(self):
        self._respond(head_only=False)

    def _respond(self, head_only=False):
        path = urlparse(self.path).path
        if path == "/ping":
            body = b"ok"
            self.send_response(200)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            if not head_only:
                self.wfile.write(body)
            return
        if path == "/redirect":
            self.send_response(302)
            self.send_header("Location", "/file.bin")
            self.end_headers()
            return
        if path == "/liedrange.bin":
            data = FILES["/small.bin"]
            self.send_response(200)
            self.send_header("Accept-Ranges", "bytes")
            self.send_header("Content-Length", str(len(data)))
            self.send_header("Content-Type", "application/octet-stream")
            self.end_headers()
            if not head_only:
                self.wfile.write(data)
            return
        if path == "/headrefusedliedrange.bin":
            data = FILES["/small.bin"]
            if head_only:
                self.send_response(405)
                self.send_header("Content-Length", "0")
                self.end_headers()
                return
            self.send_response(200)
            self.send_header("Accept-Ranges", "bytes")
            self.send_header("Content-Length", str(len(data)))
            self.send_header("Content-Type", "application/octet-stream")
            self.end_headers()
            self.wfile.write(data)
            return
        if path == "/proxyonly.bin":
            if self.headers.get("X-Proxy-Checked") != "yes":
                self.send_response(403)
                self.send_header("Content-Length", "0")
                self.end_headers()
                return
            data = FILES["/small.bin"]
            total = len(data)
            start = 0
            end = total - 1
            range_header = self.headers.get("Range")
            if range_header:
                match = re.fullmatch(r"bytes=(\d+)-(\d*)", range_header.strip())
                if match:
                    start = int(match.group(1))
                    end = int(match.group(2)) if match.group(2) else total - 1
                    end = min(end, total - 1)
            chunk = data[start:end + 1]
            self.send_response(206 if range_header else 200)
            self.send_header("Accept-Ranges", "bytes")
            if range_header:
                self.send_header("Content-Range", f"bytes {start}-{end}/{total}")
            self.send_header("Content-Length", str(len(chunk)))
            self.send_header("Content-Type", "application/octet-stream")
            self.end_headers()
            if not head_only:
                self.wfile.write(chunk)
            return
        if path == "/uagent.bin":
            if self.headers.get("User-Agent") != "SwiftLoad-Test-Agent/9.9":
                self.send_response(403)
                self.send_header("Content-Length", "0")
                self.end_headers()
                return
            data = FILES["/small.bin"]
            total = len(data)
            start = 0
            end = total - 1
            range_header = self.headers.get("Range")
            if range_header:
                match = re.fullmatch(r"bytes=(\d+)-(\d*)", range_header.strip())
                if match:
                    start = int(match.group(1))
                    end = int(match.group(2)) if match.group(2) else total - 1
                    end = min(end, total - 1)
            chunk = data[start:end + 1]
            self.send_response(206 if range_header else 200)
            self.send_header("Accept-Ranges", "bytes")
            if range_header:
                self.send_header("Content-Range", f"bytes {start}-{end}/{total}")
            self.send_header("Content-Length", str(len(chunk)))
            self.send_header("Content-Type", "application/octet-stream")
            self.end_headers()
            if not head_only:
                self.wfile.write(chunk)
            return
        if path == "/protected.bin":
            if self.headers.get("X-Test-Auth") != "secret" or self.headers.get("Referer") != "https://example.test/page":
                self.send_response(403)
                self.send_header("Content-Length", "0")
                self.end_headers()
                return
            data = FILES["/small.bin"]
            total = len(data)
            start = 0
            end = total - 1
            range_header = self.headers.get("Range")
            if range_header:
                match = re.fullmatch(r"bytes=(\d+)-(\d*)", range_header.strip())
                if match:
                    start = int(match.group(1))
                    end = int(match.group(2)) if match.group(2) else total - 1
                    end = min(end, total - 1)
            chunk = data[start:end + 1]
            self.send_response(206 if range_header else 200)
            self.send_header("Accept-Ranges", "bytes")
            if range_header:
                self.send_header("Content-Range", f"bytes {start}-{end}/{total}")
            self.send_header("Content-Length", str(len(chunk)))
            self.send_header("Content-Type", "application/octet-stream")
            self.end_headers()
            if not head_only:
                self.wfile.write(chunk)
            return
        if path in WEB:
            data, content_type = WEB[path]
            self.send_response(200)
            self.send_header("Accept-Ranges", "bytes")
            self.send_header("Content-Length", str(len(data)))
            self.send_header("Content-Type", content_type)
            self.end_headers()
            if not head_only:
                self.wfile.write(data)
            return

        if path.startswith("/webseed/"):
            name = unquote(path[len("/webseed/"):])
            if name.startswith("Big Buck Bunny/"):
                name = name[len("Big Buck Bunny/"):]
            sizes = dict(TORRENT_FILES)
            if name not in sizes:
                self.send_response(404)
                self.send_header("Content-Length", "0")
                self.end_headers()
                return
            total = sizes[name]
            start = 0
            end = total - 1
            range_header = self.headers.get("Range")
            if range_header:
                match = re.fullmatch(r"bytes=(\d+)-(\d*)", range_header.strip())
                if match:
                    start = int(match.group(1))
                    end = int(match.group(2)) if match.group(2) else total - 1
                    end = min(end, total - 1)
            if start >= total or start > end:
                self.send_response(416)
                self.send_header("Content-Range", f"bytes */{total}")
                self.send_header("Content-Length", "0")
                self.end_headers()
                return
            length = end - start + 1
            self.send_response(206 if range_header else 200)
            self.send_header("Accept-Ranges", "bytes")
            if range_header:
                self.send_header("Content-Range", f"bytes {start}-{end}/{total}")
            self.send_header("Content-Length", str(length))
            self.send_header("Content-Type", "application/octet-stream")
            self.end_headers()
            if not head_only:
                cursor = start
                while cursor <= end:
                    chunk_end = min(cursor + 1024 * 1024 - 1, end)
                    self.wfile.write(pattern_slice(name, cursor, chunk_end))
                    self.wfile.flush()
                    cursor = chunk_end + 1
            return

        if path not in FILES:
            self.send_response(404)
            self.send_header("Content-Length", "0")
            self.end_headers()
            return

        data = FILES[path]
        total = len(data)
        range_header = self.headers.get("Range")
        supports_ranges = path not in ("/norange.bin", "/unknown.bin", "/slowunknown.bin", "/emptyunknown.bin")

        if path in ("/unknown.bin", "/slowunknown.bin", "/emptyunknown.bin"):
            start = 0
            ranged = False
            if range_header and path != "/emptyunknown.bin":
                match = re.fullmatch(r"bytes=(\d+)-(\d*)", range_header.strip())
                if match:
                    start = min(int(match.group(1)), total)
                    ranged = start < total
            self.send_response(206 if ranged else 200)
            if ranged:
                self.send_header("Content-Range", f"bytes {start}-{total - 1}/*")
            self.send_header("Content-Type", "application/octet-stream")
            self.end_headers()
            if not head_only and start < total:
                write_size = 16 * 1024 if path == "/slowunknown.bin" else 64 * 1024
                for offset in range(start, total, write_size):
                    self.wfile.write(data[offset:offset + write_size])
                    self.wfile.flush()
                    if path == "/slowunknown.bin":
                        time.sleep(0.02)
            self.close_connection = True
            return

        if path == "/flaky.bin" and not head_only and range_header:
            match = re.fullmatch(r"bytes=(\d+)-(\d*)", range_header.strip())
            start = int(match.group(1)) if match else -1
            if start == 0:
                with flaky_lock:
                    failure_count = flaky_failures["count"]
                    flaky_failures["count"] += 1
                if failure_count < 2:
                    self.send_response(206)
                    self.send_header("Accept-Ranges", "bytes")
                    self.send_header("Content-Range", f"bytes 0-{total - 1}/{total}")
                    self.send_header("Content-Length", str(total))
                    self.send_header("Content-Type", "application/octet-stream")
                    self.end_headers()
                    self.wfile.write(data[:64 * 1024])
                    self.wfile.flush()
                    self.close_connection = True
                    return

        if range_header and supports_ranges:
            match = re.fullmatch(r"bytes=(\d+)-(\d*)", range_header.strip())
            if match:
                start = int(match.group(1))
                end = int(match.group(2)) if match.group(2) else total - 1
                end = min(end, total - 1)
                if start >= total or start > end:
                    self.send_response(416)
                    self.send_header("Content-Range", f"bytes */{total}")
                    self.send_header("Content-Length", "0")
                    self.end_headers()
                    return
                chunk = data[start:end + 1]
                self.send_response(206)
                self.send_header("Accept-Ranges", "bytes")
                self.send_header("Content-Range", f"bytes {start}-{end}/{total}")
                self.send_header("Content-Length", str(len(chunk)))
                self.send_header("Content-Type", "application/octet-stream")
                if path == "/file.bin":
                    self.send_header("Content-Disposition", 'attachment; filename="swiftload-test.bin"')
                self.end_headers()
                if not head_only:
                    write_size = 128 * 1024 if path != "/slow.bin" else 32 * 1024
                    for offset in range(0, len(chunk), write_size):
                        self.wfile.write(chunk[offset:offset + write_size])
                        self.wfile.flush()
                        if path == "/slow.bin":
                            time.sleep(0.025)
                return

        self.send_response(200)
        if supports_ranges:
            self.send_header("Accept-Ranges", "bytes")
        self.send_header("Content-Length", str(total))
        self.send_header("Content-Type", "application/octet-stream")
        if path == "/file.bin":
            self.send_header("Content-Disposition", 'attachment; filename="swiftload-test.bin"')
        self.end_headers()
        if not head_only:
            # Write in chunks so pause/resume tests have time to observe progress.
            chunk_size = 128 * 1024 if path != "/slow.bin" else 32 * 1024
            for offset in range(0, total, chunk_size):
                self.wfile.write(data[offset:offset + chunk_size])
                self.wfile.flush()
                if path == "/slow.bin":
                    time.sleep(0.025)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--port", type=int, default=48231)
    args = parser.parse_args()
    server = ThreadingHTTPServer(("127.0.0.1", args.port), Handler)
    print(f"ready {server.server_address[1]}", flush=True)
    server.serve_forever()


if __name__ == "__main__":
    main()
