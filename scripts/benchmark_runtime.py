#!/usr/bin/env python3
"""Controlled runtime benchmark for a packaged SwiftLoad app.

The benchmark temporarily moves aside ~/Library/Application Support/SwiftLoad so
the app starts with a clean state, then restores that state in a finally block.
It only launches a copied app under a temporary directory, never the original.
"""
import argparse
import json
import re
import shutil
import statistics
import subprocess
import sys
import tempfile
import time
import urllib.parse
import urllib.request
from pathlib import Path

API = "http://127.0.0.1:46123"
CLIENT_HEADER = {"X-SwiftLoad-Client": "swiftload-macos"}
ROOT = Path(__file__).resolve().parents[1]


def run(cmd):
    return subprocess.run(cmd, text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE)


def api(path, data=None, method=None, timeout=5):
    headers = dict(CLIENT_HEADER)
    body = None
    if data is not None:
        body = json.dumps(data).encode()
        headers["Content-Type"] = "application/json"
    request = urllib.request.Request(API + path, data=body, headers=headers, method=method)
    with urllib.request.urlopen(request, timeout=timeout) as response:
        return json.load(response)


def footprint(pid):
    result = run(["footprint", "-p", str(pid)]).stdout
    match = re.search(r"Footprint:\s*([0-9.]+)\s*(MB|GB|KB)", result)
    if not match:
        return None
    value = float(match.group(1))
    unit = match.group(2)
    if unit == "GB":
        return value * 1024
    if unit == "KB":
        return value / 1024
    return value


def cpu_percent(pid):
    result = run(["top", "-l", "2", "-pid", str(pid), "-stats", "pid,cpu"]).stdout
    matches = re.findall(r"^\s*" + str(pid) + r"\s+([0-9.]+)", result, re.M)
    return float(matches[-1]) if matches else None


def copied_app_pid(copied_app):
    result = run(["pgrep", "-f", str(copied_app) + "/Contents/MacOS/SwiftLoad"]).stdout.split()
    return int(result[0]) if result else None


def kill_copied_app(copied_app):
    pid = copied_app_pid(copied_app)
    if pid:
        subprocess.run(["kill", str(pid)], check=False)
        for _ in range(50):
            if not copied_app_pid(copied_app):
                break
            time.sleep(0.05)


def wait_for_api(timeout=8):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        try:
            with urllib.request.urlopen(API + "/ping", timeout=0.2) as response:
                if response.status == 200:
                    return True
        except Exception:
            pass
        time.sleep(0.05)
    return False


def launch(copied_app):
    kill_copied_app(copied_app)
    start = time.monotonic()
    subprocess.run(["open", "-na", str(copied_app)], check=True)
    if not wait_for_api():
        raise RuntimeError("copied app did not open the local API")
    return time.monotonic() - start


def download_item(download_id):
    for item in api("/downloads"):
        if item.get("id", "").lower() == download_id.lower():
            return item
    return None


def add_download(url, filename, parts, limit=None):
    payload = {"url": url, "fileName": filename, "parts": parts}
    if limit:
        payload["speedLimitBytesPerSecond"] = limit
    return api("/downloads", payload, "POST")["id"]


def wait_terminal(download_id, timeout=60):
    start = time.monotonic()
    while time.monotonic() - start < timeout:
        item = download_item(download_id)
        if item and item.get("status") in {"completed", "failed", "canceled"}:
            return time.monotonic() - start, item
        time.sleep(0.02)
    raise RuntimeError(f"download did not finish within {timeout} seconds")


def measure_memory(copied_app, bench_url, size_bytes, parts, limit):
    launch_seconds = launch(copied_app)
    time.sleep(2)
    pid = copied_app_pid(copied_app)
    idle = footprint(pid)
    download_id = add_download(bench_url + "?memory=1", "swiftload-bench-memory.bin", parts, limit)
    start = time.monotonic()
    peak = 0.0
    peak_cpu = 0.0
    final = None
    while time.monotonic() - start < max(60, size_bytes // max(1, limit) + 30):
        peak = max(peak, footprint(pid) or 0)
        peak_cpu = max(peak_cpu, cpu_percent(pid) or 0)
        final = download_item(download_id)
        if final and final.get("status") in {"completed", "failed", "canceled"}:
            break
        time.sleep(1)
    elapsed = time.monotonic() - start
    time.sleep(5)
    post = footprint(pid)
    final_path = (final or {}).get("finalPath")
    if isinstance(final_path, str) and final_path.startswith("file://"):
        candidate = Path(urllib.parse.unquote(urllib.parse.urlparse(final_path).path))
        if candidate.name.startswith("swiftload-bench-memory"):
            try:
                candidate.unlink()
            except FileNotFoundError:
                pass
    return {
        "launch_seconds": round(launch_seconds, 3),
        "idle_mb": round(idle or 0, 1),
        "peak_active_mb": round(peak, 1),
        "peak_cpu_percent": round(peak_cpu, 1),
        "post_completion_mb": round(post or 0, 1),
        "seconds": round(elapsed, 2),
        "status": (final or {}).get("status"),
    }


def measure_throughput(copied_app, bench_url, parts_values, runs):
    launch(copied_app)
    time.sleep(1)
    result = {}
    downloads_dir = Path.home() / "Downloads" / "Прочее"
    for parts in parts_values:
        measurements = []
        for run_index in range(runs):
            name = f"swiftload-bench-p{parts}-r{run_index + 1}.bin"
            download_id = add_download(f"{bench_url}?parts={parts}&run={run_index + 1}", name, parts)
            elapsed, item = wait_terminal(download_id)
            size = item.get("totalBytes") or 0
            measurements.append({
                "seconds": round(elapsed, 3),
                "mib_s": round(size / 1024 / 1024 / elapsed, 1),
                "status": item.get("status"),
            })
            for candidate in downloads_dir.glob(name + "*"):
                try:
                    candidate.unlink()
                except FileNotFoundError:
                    pass
        result[str(parts)] = {
            "runs": measurements,
            "median_mib_s": round(statistics.median(x["mib_s"] for x in measurements), 1),
        }
    return result


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--app", default=str(ROOT / "dist" / "SwiftLoad.app"), help="packaged SwiftLoad.app to copy and benchmark")
    parser.add_argument("--port", type=int, default=48333)
    parser.add_argument("--size-mib", type=int, default=512)
    parser.add_argument("--parts", type=int, default=8)
    parser.add_argument("--limit-mib", type=int, default=32)
    parser.add_argument("--throughput", action="store_true", help="also benchmark 1/4/8/16 connection throughput")
    parser.add_argument("--runs", type=int, default=2)
    parser.add_argument("--output", default="benchmark-runtime.json")
    args = parser.parse_args()

    source_app = Path(args.app).resolve()
    if not (source_app / "Contents" / "MacOS" / "SwiftLoad").exists():
        raise SystemExit(f"not a SwiftLoad.app: {source_app}")
    try:
        urllib.request.urlopen(API + "/ping", timeout=0.2)
    except Exception:
        pass
    else:
        raise SystemExit("local API port 46123 is already in use; quit SwiftLoad before benchmarking")

    state_dir = Path.home() / "Library" / "Application Support" / "SwiftLoad"
    backup_dir = state_dir.with_name("SwiftLoad.benchmark-backup")
    if backup_dir.exists():
        raise SystemExit(f"backup already exists: {backup_dir}")

    server = None
    moved_state = False
    result = {"server": {}, "memory": {}, "throughput": {}}
    with tempfile.TemporaryDirectory(prefix="swiftload-benchmark-") as temp:
        copied_app = Path(temp) / "SwiftLoad.app"
        shutil.copytree(source_app, copied_app, symlinks=True)
        try:
            server = subprocess.Popen(
                [sys.executable, str(ROOT / "TestServer" / "bench_server.py"), "--port", str(args.port), "--size-mib", str(args.size_mib)],
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
            )
            deadline = time.monotonic() + 8
            while time.monotonic() < deadline:
                try:
                    urllib.request.urlopen(f"http://127.0.0.1:{args.port}/ping", timeout=0.2).read()
                    break
                except Exception:
                    time.sleep(0.05)
            else:
                raise RuntimeError("benchmark server did not start")

            if state_dir.exists():
                shutil.move(str(state_dir), str(backup_dir))
                moved_state = True

            bench_url = f"http://127.0.0.1:{args.port}/bench.bin"
            size_bytes = args.size_mib * 1024 * 1024
            result["server"] = {"url": bench_url, "size_mib": args.size_mib}
            if args.throughput:
                result["throughput"] = measure_throughput(copied_app, bench_url, (1, 4, 8, 16), args.runs)
                kill_copied_app(copied_app)
                shutil.rmtree(state_dir, ignore_errors=True)
            result["memory"] = measure_memory(copied_app, bench_url, size_bytes, args.parts, args.limit_mib * 1024 * 1024)
        finally:
            kill_copied_app(copied_app)
            if server:
                server.terminate()
                try:
                    server.wait(timeout=3)
                except subprocess.TimeoutExpired:
                    server.kill()
            shutil.rmtree(state_dir, ignore_errors=True)
            if moved_state:
                shutil.move(str(backup_dir), str(state_dir))

    Path(args.output).write_text(json.dumps(result, indent=2) + "\n")
    print(json.dumps(result, indent=2))
    print(f"wrote {args.output}")


if __name__ == "__main__":
    main()
