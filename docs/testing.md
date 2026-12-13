# Testing

## Run the suite

```sh
./scripts/test.sh
```

Current local verification before the 0.4.0 release: **61 tests passed, 0 failed, 2 skipped by design**.

## What is covered

The XCTest suite starts controlled local services and covers:

- multi-segment range downloads and SHA-256 verification;
- pause/resume without file corruption;
- queue and simultaneous-download limits;
- persistence across application restart;
- `Content-Disposition` filenames and custom filenames;
- local API add/list/control operations;
- import/export;
- website copying;
- FTP downloads through `curl`;
- flaky, no-range, unknown-length, redirect, duplicate, proxy and custom-header cases;
- automatic retry/resume after interrupted connections;
- fallback to one connection when range responses are inconsistent;
- appearance/proxy/notification settings persistence;
- persistent statistics and per-download speed limits;
- batch URL expansion;
- torrent metadata parsing, multi-file video selection and subtitle parsing;
- up to 64 HTTP range segments;
- extended statistics/diagnostics API payloads;
- accurate pause accounting while throttled;
- smooth chunking without large bandwidth bursts;
- WebTorrent streaming of an active torrent, including early header, continuous first MiB, seek at 100 MiB and far seek at 230 MiB.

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
- exercise cinema startup and a seek if WebTorrent code changed.

## CI

GitHub Actions runs the build and test suite on macOS for pushes and pull requests. CI is a correctness gate, not a replacement for manual macOS UI testing.

## Debugging integration failures

- Confirm no stale test server occupies the fixture port.
- Do not kill WebTorrent helper processes while a test suite may still be using them.
- For torrent tests, inspect peer count and whether web seeds are present before treating slowness as a regression.
- Big Buck Bunny has an average bitrate high enough that a 512 KiB/s limit leaves little headroom for seek recovery; use 1 MiB/s for reliable manual cinema-seek testing.
