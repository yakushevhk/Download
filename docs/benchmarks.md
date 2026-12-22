# SwiftLoad benchmarks and resource usage

These measurements are reproducible engineering data, not marketing promises. They were collected on the exact packaged release build with controlled local fixtures. Network servers, disk speed, torrent peer availability and macOS memory-management behavior vary across machines.

## Benchmark environment

| Item | Value |
| --- | --- |
| Machine | Apple M4 Pro (Virtual), 16 GB RAM |
| macOS | 26.6.2, arm64 |
| Xcode | 26.6 |
| Node.js used by WebTorrent bridge | v24.21.0 |
| Test payload | deterministic 512 MiB binary from a local Python Range-capable server |
| Memory metric | macOS `footprint` |
| CPU metric | `top` percentage; 100% roughly means one CPU core |

## Artifact size

The sizes below are the measured 0.7.4 reference artifacts used for the original benchmark. SwiftLoad 0.7.6 contains a larger multi-platform WebTorrent runtime archive, so use the current release page for exact current artifact sizes; the performance comparison itself remains tied to 0.7.3 versus 0.7.4.

| Artifact | Size |
| --- | ---: |
| `SwiftLoad-0.7.4.dmg` | 15.2 MiB |
| `SwiftLoad-macOS.zip` | 16.1 MiB |
| Unpacked `SwiftLoad.app` | 57.6 MiB |

The unpacked app is larger than the DMG because it contains the SwiftUI application, `SwiftLoadCore.framework`, the vendored WebTorrent runtime and universal `arm64` + `x86_64` slices.

## Launch and idle cost

| Metric | Measured |
| --- | ---: |
| First launch after copying the packaged app | 0.721 s |
| Warm launches | 0.141 s / 0.116 s |
| Idle memory footprint | about 46–50 MB |
| Idle CPU | about 0–3% |

Launch time is measured from `open -na SwiftLoad.app` until the localhost control API answers `/ping`; visible-window timing can differ slightly because macOS compositing and first-run dialogs are outside the app's control.

## Segmented HTTP throughput

Payload: 512 MiB, loopback server, two runs per segment count. The time includes the complete end-to-end lifecycle: range requests, segment writes, merge and completion bookkeeping.

| Connections | Run 1 | Run 2 | Median |
| ---: | ---: | ---: | ---: |
| 1 | 708.8 MiB/s | 767.6 MiB/s | 738.2 MiB/s |
| 4 | 742.8 MiB/s | 789.7 MiB/s | 766.2 MiB/s |
| 8 | 521.7 MiB/s | 356.2 MiB/s | 439.0 MiB/s |
| 16 | 215.1 MiB/s | 357.7 MiB/s | 286.4 MiB/s |

Interpretation:

- Loopback is already extremely fast, so extra connections mostly measure scheduler/copying overhead rather than Internet throughput.
- On real networks, multiple range connections are useful when a server throttles each connection or when latency is high.
- The best local result does not mean every server can sustain it; remote bandwidth, TLS, proxies and server-side limits dominate real downloads.

## Memory improvement in 0.7.4

Same scenario for both builds: fresh copied app, fresh state, 512 MiB file, 8 range connections, 32 MiB/s per-download limit. `post-completion` is measured five seconds after completion.

| Build | Idle | Peak while active | After completion |
| --- | ---: | ---: | ---: |
| SwiftLoad 0.7.3 | 46 MB | 224 MB | 622 MB |
| SwiftLoad 0.7.4 | 46 MB | 151 MB | 130 MB |

Result: peak active footprint is about **73 MB lower**, and post-completion footprint is about **492 MB lower** after the same 512 MiB transfer.

Why it changed:

1. Native range requests now bypass `URLSession` response caching.
2. Segment merging and SHA-256 reading use reusable POSIX buffers instead of autoreleased `Data` chunks.

The remaining active memory is mostly transient network/IO buffering across simultaneous connections plus normal SwiftUI/application overhead. The loopback benchmark intentionally stresses this path harder than a typical Internet download.

## CPU observations

| Scenario | Observation |
| --- | --- |
| Idle | about 0–3% |
| 8-connection loopback transfer at 32 MiB/s limit | peaks around 100% of one core in both 0.7.3 and 0.7.4 |
| WebTorrent helper | peer/network dependent; see below |

The high loopback CPU number is an upper-bound stress case: the local server can deliver hundreds of MiB/s, so the app continuously validates, throttles, writes and merges data. Slower real networks normally produce lower CPU usage.

## Torrent/WebTorrent resource usage

WebTorrent runs in an embedded Node.js helper process, so memory is split between the native app and the helper. Measurements vary with peer count, encryption, DHT/tracker activity, piece size and whether cinema streaming is active.

| Component | Typical bounded local observation |
| --- | ---: |
| Native SwiftLoad app while torrent engine active | 47 MB peak in the sampled run |
| WebTorrent Node.js helper | 131 MB peak in the sampled run |
| Helper CPU | 19.2% peak in the sampled run |
| Reported torrent speed during sampling | 2.2 MiB/s |

The sampled run used Big Buck Bunny with a 2 MiB/s configured limit and remained in active downloading state during measurement. Cinema streaming adds player/server work only while the video is actually being watched or probed. Torrent measurements are inherently less deterministic than HTTP loopback tests because public peer availability changes minute to minute.

## Reproducing the HTTP memory benchmark

```sh
./scripts/package.sh
python3 scripts/benchmark_runtime.py --throughput --output /tmp/swiftload-benchmark.json
```

The harness:

1. starts `TestServer/bench_server.py` with a deterministic large `bench.bin` payload;
2. copies the packaged app to a temporary directory and never benchmarks the original `dist/` app in place;
3. temporarily moves aside `~/Library/Application Support/SwiftLoad` and restores it in a `finally` block;
4. adds the benchmark URL through the local API with `parts: 8` and `speedLimitBytesPerSecond: 33554432` for the memory run;
5. samples `footprint`/`top` during the transfer and five seconds after completion;
6. writes machine-readable JSON to the requested output path.

For a quick smoke run with a smaller payload, use `--size-mib 128`. For the numbers in this document the payload was 512 MiB.

The manual regression environment and API authentication header are documented in [testing.md](testing.md).

## What these numbers do not mean

- They are not a guarantee for Internet servers.
- They are not a measurement of macOS compressed-memory or page-cache behavior outside the app process.
- Torrent numbers are not stable across different swarms.
- A locally ad-hoc signed build may behave differently from a future notarized distribution in first-launch security checks.
