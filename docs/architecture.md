# Architecture

## Repository clients

This repository contains two desktop implementations that share the WebTorrent bridge and browser-extension API concepts:

- the primary native macOS client in `Sources/` (SwiftUI + `SwiftLoadCore`), described below;
- the alternative Rust/GPUI client in `CrossPlatform/`, split into `swiftload-core` (portable engine/API) and `swiftload-crossplatform` (desktop shell); its reference-based interface contract is documented in [the GPUI design direction](crossplatform-design.md).

The Swift implementation is the feature reference. The Rust implementation reuses the same `Resources/WebTorrentBridge` helper but has its own persistence, queue and UI code. Its packaged `swiftloadctl` executable is deliberately thin: it translates terminal commands into loopback API calls against the already running desktop client rather than embedding a second download backend.

## High-level shape

```text
┌──────────────────────────── SwiftUI app ────────────────────────────┐
│ RootView / rows / details / settings / menu bar / streaming player  │
└──────────────────────────────┬──────────────────────────────────────┘
                               │ ObservableObject / Combine
┌──────────────────────────────▼──────────────────────────────────────┐
│ SwiftLoadCore                                                       │
│ DownloadManager                                                     │
│ ├─ segmented HTTP/HTTPS engine                                      │
│ ├─ queue, priorities, scheduler and persistence                     │
│ ├─ proxy/header/User-Agent handling                                 │
│ ├─ website copier                                                   │
│ ├─ media streaming server                                           │
│ ├─ localhost remote-control API                                     │
│ └─ external engine adapters                                         │
└───────┬──────────────┬──────────────┬──────────────┬────────────────┘
        │              │              │              │
   URLSession       curl         yt-dlp/ffmpeg   WebTorrent bridge
   range segments   FTP          video sites     node helper process
                                                aria2c fallback
```

## Native segmented downloads

HTTP/HTTPS downloads are implemented in Swift. A download is split into byte-range segments, each segment persists progress independently, and a bandwidth limiter coordinates throughput across active segments. On completion the parts are merged and optionally verified against SHA-256.

Important behavior covered by tests:

- resume after pause/application restart;
- retry after network failure;
- unknown content length;
- servers without range support;
- servers that incorrectly claim range support;
- redirects, duplicate URLs, proxies and custom headers;
- throttled pause accounting matching bytes on disk.

## DownloadManager

`DownloadManager` is the central actor-facing application model. It owns queue state, persistence, settings, statistics, external processes and the localhost API handlers. UI code observes it through Combine/`ObservableObject` rather than mutating downloader internals directly.

## Persistence

Application state is stored locally in Application Support. Export/import can carry downloads, settings and statistics. Repository source control must not contain real user state.

## WebTorrent cinema mode

Cinema mode uses an embedded Node.js helper (`Resources/WebTorrentBridge/helper.mjs`) and the vendored WebTorrent dependency archive. The helper runs inside the user's machine locally and exposes a local streaming endpoint.

The important design point is dynamic piece prioritization:

1. The player issues HTTP Range requests.
2. The bridge maps the byte range to torrent pieces.
3. Required pieces are prioritized over ordinary sequential download.
4. Seek recovery cancels/reorders stale work when playback position changes.
5. The watchdog avoids cancelling pieces while they are still making progress.

This makes incomplete-torrent playback possible, but it cannot defeat bandwidth math: if average video bitrate is close to the configured download limit, startup and seek recovery remain slow. The player therefore shows a bitrate/headroom hint.

## Video-site downloads

Video-page integration is delegated to `yt-dlp`; `ffmpeg` is used when media merging/transcoding is required. Direct playback resolution uses `yt-dlp -g` and then plays the resolved URL in AVPlayer.

## Browser integration

The browser extension talks to the localhost API. It does not implement downloading itself and does not send browsing data anywhere else.

## Testing philosophy

The project favors integration tests against real local protocol fixtures over shallow mocks. `TestServer/` implements controlled HTTP range behavior, failure modes, FTP and proxy behavior. Torrent streaming/packaging tests use a deterministic local webseed fixture; only slow public-swarm cases remain explicitly opt-in.
