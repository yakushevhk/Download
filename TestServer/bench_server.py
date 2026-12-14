#!/usr/bin/env python3
"""Large deterministic Range-server fixture used by scripts/benchmark_runtime.py."""
import argparse
from http.server import ThreadingHTTPServer

import range_server


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--port", type=int, default=48333)
    parser.add_argument("--size-mib", type=int, default=512)
    args = parser.parse_args()

    size = args.size_mib * 1024 * 1024
    block = range_server.BLOCK
    repeats, tail = divmod(size, len(block))
    range_server.FILES["/bench.bin"] = block * repeats + block[:tail]

    server = ThreadingHTTPServer(("127.0.0.1", args.port), range_server.Handler)
    print(f"ready {server.server_address[1]}", flush=True)
    server.serve_forever()


if __name__ == "__main__":
    main()
