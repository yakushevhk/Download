# Testing

## Run the suite

```sh
./scripts/test.sh
```

The native suite currently contains **89 XCTest cases**. Exact pass/skip counts vary with host capabilities and optional external engines, so the CI badge is the authoritative current status. In the 2026-12-22 release verification run, the macOS suite passed with **0 failures**, the Linux Rust workspace suite passed, and the exact packaged cross-platform build also passed the broad manual regression described below.

## What is covered

The XCTest suite starts controlled local services and covers:

- multi-segment range downloads and SHA-256 verification;
- pause/resume without file corruption;
- queue ordering, simultaneous-download limits and high-priority preemption of queued work;
- persistence across application restart;
- `Content-Disposition` filenames and custom filenames;
- local API add/list/control operations;
- import/export;
- website copying;
- FTP downloads through `curl`, including correct and incorrect external-engine SHA-256 validation;
- flaky, no-range, byte-exact unknown-length pause/resume, empty unknown-length, redirect, duplicate, proxy and custom-header cases;
- automatic retry/resume after interrupted connections;
- replacement of an expired HTTP link with partial-segment reuse when size/range support match and clean reset when they do not;
- cancellation cleanup of temporary segment files and no retry loop for permanent HTTP errors;
- fallback to one connection when range responses are inconsistent;
- appearance/proxy/notification settings persistence;
- persistent statistics and per-download speed limits;
- batch URL expansion;
- torrent metadata parsing, multi-file video selection and subtitle parsing;
- up to 64 HTTP range segments;
- extended statistics/diagnostics API payloads;
- accurate pause accounting while throttled;
- smooth chunking without large bandwidth bursts;
- WebTorrent streaming of an active torrent from the deterministic local webseed fixture, including early header, continuous first MiB, seek at 100 MiB and far seek at 230 MiB;
- disk-space preflight calculations against real volume capacity;
- expanded video/audio domain detection, custom domain normalization and forwarding custom headers to `yt-dlp`;
- torrent path traversal/empty-component sanitization and selective-file cleanup containment;
- byte-identical preservation of pre-existing unselected torrent files through copy-on-write shadow storage during overlapping piece downloads;
- malformed media-range rejection, user-only state-file permissions and corrupted-state backup recovery;
- remote API custom-header forwarding with redacted list responses, safe request-length parsing and standards-compliant JSON decoding.

## Optional live-network tests

Some real-network tests are opt-in because torrent swarms and video platforms are inherently unstable.

Torrent E2E markers used by the suite:

```sh
touch /tmp/swiftload_torrent_e2e        # magnet E2E
touch /tmp/swiftload_torrent_file_e2e   # .torrent fixture E2E
./scripts/test.sh
```

Video platform behavior can change because of anti-bot protection. Tests should prefer stable direct-media fixtures such as Archive.org where possible.

## Manual/UI regression expectations

For UI-affecting changes, verify at least:

- add a normal HTTP download;
- pause/resume and confirm byte accounting;
- restart the app and confirm state restoration;
- check light/dark appearance if UI colors changed;
- check menu-bar behavior;
- exercise browser-extension handoff if API/extension code changed;
- exercise cinema startup and a seek if WebTorrent code changed;
- hover the speed graph, click segment/piece-map parts, copy external logs and exercise file-row Open/Reveal/Copy actions when interactive details changed.

For a release candidate, use the published DMG rather than the development build and run the broader checklist:

- verify the asset hash, DMG layout, copied-app launch, version/build and `/ping`;
- complete a small HTTP download and compare SHA-256;
- pause/resume a larger throttled download, verify stable byte accounting and final hash;
- interrupt the test server or network briefly, confirm automatic retry/resume, then verify a failed download can still resume without losing partial data;
- verify cancel removes temporary segment data while pause preserves it, and verify remove only deletes the completed file when explicitly requested;
- use `⌘L`/context-menu update link on a paused partial download, confirm the replacement URL and continued resume behavior;
- relaunch during an active download and verify automatic state recovery;
- batch import valid/invalid URLs, test queue ordering, priority, search, sorting, filters and bulk pause/start;
- manually exercise the shortcut table, especially direct ⌘V outside text fields, normal ⌘V inside text fields, arrows/shift-selection, Space preview, ⌘F search and sheet dismissal;
- inspect the details panel for an active segmented HTTP download and a real torrent: overview metadata, segment/piece map, per-file progress/selection and external log;
- verify image thumbnails plus interactive PDF page rendering, video/audio playback and selectable text previews, including on-demand SHA-256 calculation/copy/match display;
- test category folders, compact rows, light/dark appearance, persistence, export/import and menu-bar controls;
- run website copier and an FTP fixture where available;
- add a real magnet while incomplete, open cinema, verify frames, peers/buffer status, subtitles when present and a far seek;
- use the `.torrent` picker for multi-file selection and verify deselected sizes/indices;
- download a small Archive.org video through `yt-dlp` and probe the resulting media file;
- verify one or two newly routed video-site domains where network access permits, treating login/anti-bot/DRM failures as upstream constraints rather than app regressions;
- add a custom video domain in settings and confirm the pasted page is categorized as video and routed to `yt-dlp`;
- load the browser extension in a disposable profile, verify popup status/statistics, HTTP and magnet context-menu handoff, interception filters, bulk actions and scan-page-links/send-selected flow; when validating narrowed site permissions, also scan a fixture on another loopback address such as `127.0.0.2` so `activeTab` is not confused with the explicit localhost host permission;
- cross-check `/downloads`, actions, `/stats`, `/diagnostics` and ranged playback from `/downloads/<uuid>/stream`;
- visually spot-check the public README screenshots, CI badge and release assets.

For a cross-platform release candidate, additionally verify the exact portable package rather than only a development binary:

- confirm the artifact hash and that `/ping` reports the expected crate version;
- launch from a fresh user-data directory and confirm the first window renders;
- complete a small deterministic HTTP download, verify the completion notification and embedded preview;
- retry the completed download and confirm collision-safe output naming;
- open settings, reject one invalid value, close settings and confirm the detail UI still responds;
- exercise context-menu Copy URL, keyboard search/escape behavior and Open/Reveal actions;
- complete the deterministic `.torrent` webseed fixture with Node.js 22+ and confirm nested media preview renders where platform codecs are installed;
- exercise `swiftloadctl get`, `files`, `file ... on|off` and a human-readable speed limit such as `1.5M` against the running packaged app;
- if browser-extension UI changed, check the popup in both light and dark browser/system schemes and exercise scan select-all/clear-selection before sending selected links.

Merge-style imports intentionally deduplicate identical URLs; use replace-style import when the goal is to restore an exported list exactly.

## Runtime benchmark harness

Use the packaged-app benchmark harness when changing segment IO, merging, throttling or memory behavior:

```sh
./scripts/package.sh
python3 scripts/benchmark_runtime.py --throughput --output /tmp/swiftload-benchmark.json
```

It copies the app, isolates/restores Application Support state, starts the deterministic Range benchmark server and writes machine-readable memory/throughput JSON. See [benchmarks.md](benchmarks.md) for current measured values and interpretation.

## CI

GitHub Actions runs the native build/test/package suite on macOS and the Rust formatting, Clippy, test and native-package jobs on Ubuntu 22.04 and Windows for pushes and pull requests. The cross-platform macOS package is produced at the end of the primary macOS job, so runner-limited accounts do not need a second queued macOS job. The macOS job currently uses the standard Intel runner image because GitHub's arm64 macOS capacity can leave jobs unallocated; the cross-platform package itself is still built as a universal `arm64 + x86_64` binary. CI is a correctness gate, not a replacement for manual desktop UI testing.

## Debugging integration failures

- Confirm no stale test server occupies the fixture port.
- Do not kill WebTorrent helper processes while a test suite may still be using them.
- For torrent tests, inspect peer count and whether web seeds are present before treating slowness as a regression.
- Big Buck Bunny has an average bitrate high enough that a 512 KiB/s limit leaves little headroom for seek recovery; use 1 MiB/s for reliable manual cinema-seek testing.
