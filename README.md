<div align="center">

<img src="docs/screenshots/social-preview.png" alt="SwiftLoad — native macOS download manager" width="100%">

<h1>SwiftLoad</h1>

<p><strong>Native macOS download manager written in Swift and SwiftUI</strong></p>

<p>
<a href="docs/installation.md"><img alt="Platform" src="https://img.shields.io/badge/platform-macOS%2014%2B-blue"></a>
<a href="https://www.swift.org/"><img alt="Swift" src="https://img.shields.io/badge/Swift-5-orange"></a>
<a href="LICENSE"><img alt="License" src="https://img.shields.io/badge/license-MIT-green"></a>
<a href="https://github.com/yakushevhk/Download/actions/workflows/ci.yml"><img alt="CI" src="https://github.com/yakushevhk/Download/actions/workflows/ci.yml/badge.svg"></a>
<a href="docs/testing.md"><img alt="Test suites" src="https://img.shields.io/badge/test%20suites-Swift%20%2B%20Rust-brightgreen"></a>
</p>

<p>
<a href="https://github.com/yakushevhk/Download/releases/tag/v0.7.6">Download DMG</a> ·
<a href="docs/installation.md">Installation</a> ·
<a href="docs/shortcuts.md">Keyboard shortcuts</a> ·
<a href="docs/browser-extension.md">Browser extension</a> ·
<a href="docs/api.md">API</a> ·
<a href="docs/reliability.md">Reliability</a> ·
<a href="docs/feature-gallery.md">Feature gallery</a> ·
<a href="docs/benchmarks.md">Benchmarks</a>
</p>

</div>

SwiftLoad is an open-source download manager for macOS in the spirit of Free Download Manager and Motrix. It combines a native segmented HTTP engine, torrents with cinema-style streaming, video-site downloads, browser integration, scheduling, bandwidth control and a local automation API in one SwiftUI application.

The primary macOS interface and bundled browser extension currently use Russian UI strings; this documentation is in English, and the cross-platform client uses concise English labels.

> Русское резюме: нативный менеджер загрузок для macOS с многопоточным скачиванием, торрентами, просмотром видео из торрента во время докачки, загрузкой роликов с 100+ популярных видео/социальных сайтов через yt-dlp, браузерным расширением, лимитами скорости, планировщиком, шорткатами и локальным API. Готовый DMG лежит в [релизе SwiftLoad 0.7.6](https://github.com/yakushevhk/Download/releases/tag/v0.7.6).

## Why SwiftLoad

| Native core | Torrents and cinema | Browser workflow | Power-user control |
| --- | --- | --- | --- |
| HTTP/HTTPS downloads split into up to 64 range segments, with pause/resume, retry, hash validation and recovery after relaunch. | Inspect and select torrent files, track pieces, seed and start watching video while the download is still in progress. | Send pages, links, magnets and scanned files from Chrome/Edge/Chromium, optionally intercepting browser downloads. | Keyboard-first UI, speed limits, scheduler, proxies, custom headers, detailed transfer maps and a localhost automation API. |

## Visual tour

<div align="center">

<img src="docs/screenshots/swiftload-tour.gif" alt="Animated tour through the dashboard, segment map, cinema mode and browser scanner" width="920">

</div>

### Main window and transfer details

| Active transfers and quick actions | Segment map and per-part progress |
| --- | --- |
| ![Active transfer banner, quick actions and polished rows](docs/screenshots/active-transfers.png) | ![Detailed segment map with per-part progress](docs/screenshots/detail-map.png) |

| Dark appearance | Compact list mode |
| --- | --- |
| ![SwiftLoad main window in dark appearance](docs/screenshots/dark-mode.png) | ![Compact high-density download list](docs/screenshots/compact-mode.png) |

### Interactive details close-up

Focused captures from manual regression — each image shows exactly the control being described:

| Hover speed graph | Clickable HTTP segment map |
| --- | --- |
| ![Speed graph hover tooltip](docs/screenshots/focused/interaction-speed-tooltip.png) | ![Selected HTTP segment](docs/screenshots/focused/interaction-segment-selection.png) |

| Clickable torrent piece map | Torrent file actions |
| --- | --- |
| ![Selected torrent piece](docs/screenshots/focused/interaction-piece-selection.png) | ![Torrent file context actions](docs/screenshots/focused/torrent-file-context-menu.png) |

| Copyable external log | Type-aware text preview |
| --- | --- |
| ![External helper log copy action](docs/screenshots/focused/external-log-copy.png) | ![Selectable text preview](docs/screenshots/focused/text-file-preview.png) |

See the complete annotated gallery in [docs/feature-gallery.md](docs/feature-gallery.md).

### Torrents, cinema and file previews

| Cinema mode while downloading | Torrent file selection |
| --- | --- |
| ![Cinema mode streaming a torrent during download](docs/screenshots/cinema-mode.png) | ![Multi-file torrent inspection and selection](docs/screenshots/torrent-files.png) |

| Media preview | File metadata and checksum |
| --- | --- |
| ![Preview of downloaded video with metadata](docs/screenshots/media-preview.png) | ![Detailed file information and SHA-256 validation](docs/screenshots/file-preview.png) |

### Adding and repairing downloads

| Smart add with probe metadata | Numbered batch series |
| --- | --- |
| ![Add Download sheet with validation and probe metadata](docs/screenshots/add-download-probe.png) | ![Batch import with numbered URL series](docs/screenshots/batch-import.png) |

| Refresh an expired link | Menu-bar control |
| --- | --- |
| ![Refresh or replace an expired download URL](docs/screenshots/update-link.png) | ![Menu-bar popover with live speed graph](docs/screenshots/menu-bar.png) |

### Network, browser and installation

| Network settings | Network diagnostics |
| --- | --- |
| ![Network, proxy and torrent settings](docs/screenshots/settings-network.png) | ![Network diagnostics and endpoint latency](docs/screenshots/network-diagnostics.png) |

| Browser extension scanner | Integration settings |
| --- | --- |
| ![Browser extension page scanner and batch selection](docs/screenshots/browser-extension.png) | ![Local API, torrent and video integration settings](docs/screenshots/settings.png) |

| Shortcut help | Branded DMG installer |
| --- | --- |
| ![Keyboard shortcut reference inside the app](docs/screenshots/focused/shortcuts-reference.png) | ![SwiftLoad DMG installer](docs/screenshots/dmg-installer.png) |

## Features

### Downloads and queues

- Multi-connection HTTP/HTTPS downloads using byte-range segments, up to 64 parts.
- Pause, resume, restart, configurable automatic retry and seamless state recovery after app relaunch.
- Refresh/replace an expired HTTP/HTTPS link through the context menu, details panel or <kbd>⌘</kbd><kbd>L</kbd>; partial segments are preserved when the replacement file has the same size and range support.
- Queue, priorities, simultaneous-download limit and time-of-day scheduler.
- Categories with automatic detection and per-category target folders.
- Search, sorting and bulk actions: start all, pause all, clear completed/failed.
- Keyboard-first control: direct <kbd>⌘</kbd><kbd>V</kbd> paste-to-download, navigation, selection, file actions, shortcut help and text-field-safe paste behavior.
- Batch URL import plus a numbered series generator such as `file[001-100].zip` with padding, step and reverse ranges.
- SHA-256 verification after completion for native and single-file external downloads, plus on-demand hash calculation/copying in the preview and details panel.
- Disk-space preflight before starting or resuming downloads with a known remaining size.
- Import/export of downloads, settings and persistent traffic statistics; merge imports intentionally deduplicate identical URLs, while replace imports restore the exported list exactly.
- Website copier for recursive pages and assets.
- FTP/FTP-resume through the system `curl` backend.
- Custom HTTP headers, browser-like User-Agent presets and Referer.
- Graceful fallback to a single connection when a server advertises but does not implement ranges.

### Speed and network control

- Global bandwidth limit shared correctly across all active segments.
- Per-download speed limits that can be changed while the download is active.
- HTTP, HTTPS and SOCKS5 proxy support for native and external download engines.
- Network diagnostics endpoint and in-app approximate speed test.
- Active connection statistics, peer counters and persistent traffic accounting.
- Optional prevention of idle sleep while downloads are active.

### Torrents and cinema mode

- Magnet links and local `.torrent` files through an embedded WebTorrent bridge.
- Cinema mode: start watching a video while the torrent is still downloading.
- Dynamic HTTP Range streaming server prioritizes pieces requested by the player, including far seeks.
- Multi-file torrent inspection and selective file download before start or while paused.
- Live per-file torrent progress and a verified-piece download map.
- Automatic SRT/VTT subtitle loading over the player when subtitle files are present in the torrent.
- Peer count, video-buffer state and bitrate/headroom hint in the player.
- Configurable seed time, TCP/DHT ports, peer limit, UPnP/NAT-PMP and custom tracker lists.
- Automatic public tracker-list refresh; `aria2c` remains available as a fallback torrent engine.

### Video and media

- Download video and audio from 100+ built-in domains: YouTube, Vimeo, TikTok, Twitch, Reddit, X/Twitter, Instagram, Facebook, VK, OK.ru, RuTube, Dzen, Bilibili, SoundCloud, Archive.org and more.
- Add custom video domains or self-hosted PeerTube-style instances in settings; authentication cookies/headers can be forwarded to `yt-dlp` per download.
- Quality selection: best, MP4, up to 1080p/720p, or audio-only.
- Optional subtitles and thumbnails for video downloads.
- Direct playback of supported video pages through `yt-dlp -g` without waiting for a full download.
- Local media streaming server with HTTP Range/HEAD support for files already on disk.

### macOS integration

- Native SwiftUI interface with light, dark and system appearance modes.
- Compact list mode, menu-bar control and live menu-bar speed graph.
- Status badges, hover quick actions in rows and an aggregate active-transfer progress bar.
- Type-aware row thumbnails and quick previews for images, videos, PDFs, documents and archives, backed by QuickLook for additional macOS-supported document types.
- Informative details panel with overview metadata, speed graph, segment/piece map, torrent files and external-engine log.
- Status bar with visible/selected counts, selected bytes, total speed and free disk space; dedicated sidebar filter for paused downloads.
- Per-download speed graph in the details panel.
- macOS notifications for completed and failed downloads.
- Drag-and-drop URLs, selected text, browser file-download links and `.torrent` files directly into the download list. For ordinary webpage links whose URL is not exposed in the browser pasteboard, use the extension context-menu handoff instead.
- Clipboard monitoring with optional automatic add.
- Post-completion action: do nothing, reveal in Finder or open the file.
- Branded DMG installer generated by the repository packaging scripts.

### Browser extension and automation

- Chrome/Edge/Chromium Manifest V3 extension in `BrowserExtension/`.
- Context-menu action for HTTP and magnet links, media and pages.
- Optional interception of browser downloads with filters by extension, minimum size and MIME type.
- Popup statistics, pause-all/start-all controls and configurable local API port.
- Page scanner finds file/media links, presents checkboxes and sends selected links to SwiftLoad in batches.
- Localhost-only HTTP API for remote control and integrations; the cross-platform client also ships the universal `swiftloadctl` terminal controller.

See [the full API reference](docs/api.md) for endpoints and examples.

## Cross-platform GPUI client

An additional Rust/GPUI implementation for macOS, Windows and Linux lives in [`CrossPlatform/`](CrossPlatform/README.md). The native Swift/SwiftUI app documented here remains the primary macOS client; the GPUI client is the alternative monochrome cross-platform branch in the same repository. Its macOS package is universal (`arm64 + x86_64`). Download the current cross-platform packages from the [`crossplatform-v0.2.2` release](https://github.com/yakushevhk/Download/releases/tag/crossplatform-v0.2.2).

| Cross-platform transfer list | Dark detail and segment map |
| --- | --- |
| ![SwiftLoad CrossPlatform monochrome interface](docs/screenshots/crossplatform/main-light.png) | ![SwiftLoad CrossPlatform dark detail](docs/screenshots/crossplatform/detail-dark.png) |

## Download

Current release: **SwiftLoad 0.7.6**

1. Open the [SwiftLoad 0.7.6 release](https://github.com/yakushevhk/Download/releases/tag/v0.7.6).
2. Download `SwiftLoad-0.7.6.dmg` (recommended) or `SwiftLoad-macOS.zip`.
3. Drag `SwiftLoad.app` into `Applications`.
4. On first launch, right-click the app and choose **Open**.

The distributed build is locally ad-hoc signed, not notarized. macOS Gatekeeper may require explicit approval on first launch. Release artifacts produced by the packaging script are universal macOS binaries (`arm64` + `x86_64`); see [docs/building.md](docs/building.md) for source builds.

## Optional engines

Native HTTP/HTTPS downloading works without external tools. For the complete feature set install:

```sh
brew install node aria2 yt-dlp ffmpeg
```

- `node` 22 or newer — embedded WebTorrent bridge and cinema mode. The JavaScript dependencies are already bundled in the app; no `npm install` is needed.
- `aria2c` — fallback torrent engine.
- `yt-dlp` — video-site downloads and direct playback resolution.
- `ffmpeg` — merging video/audio and media conversion performed by `yt-dlp`.

## Build and test

```sh
git clone https://github.com/yakushevhk/Download.git
cd Download
brew install xcodegen
./scripts/build.sh
open "$HOME/Library/Developer/Xcode/DerivedData/SwiftLoad-"*/Build/Products/Debug/SwiftLoad.app
```

Run tests:

```sh
./scripts/test.sh
```

Build release artifacts:

```sh
./scripts/package.sh
# dist/SwiftLoad-0.7.6.dmg
# dist/SwiftLoad-macOS.zip
```

## Documentation map

| Topic | Document |
| --- | --- |
| Install, first launch and optional dependencies | [docs/installation.md](docs/installation.md) |
| Build from source and package a DMG | [docs/building.md](docs/building.md) |
| Keyboard-first workflow | [docs/shortcuts.md](docs/shortcuts.md) |
| Browser extension install and behavior | [docs/browser-extension.md](docs/browser-extension.md) |
| Video/audio site coverage, custom domains and cookies | [docs/video-downloads.md](docs/video-downloads.md) |
| Localhost API and examples | [docs/api.md](docs/api.md) |
| Reliability, retries and resume behavior | [docs/reliability.md](docs/reliability.md) |
| Test coverage and manual regression notes | [docs/testing.md](docs/testing.md) |
| Annotated real UI examples | [docs/feature-gallery.md](docs/feature-gallery.md) |
| Performance and resource usage | [docs/benchmarks.md](docs/benchmarks.md) |
| Release process | [docs/releasing.md](docs/releasing.md) |
| Cross-platform client | [CrossPlatform/README.md](CrossPlatform/README.md) |
| Cross-platform GPUI design direction | [docs/crossplatform-design.md](docs/crossplatform-design.md) |
| Repository audit, 2026-12-23 | [docs/audit-2026-12-23.md](docs/audit-2026-12-23.md) |
| Architecture overview | [docs/architecture.md](docs/architecture.md) |

## Repository layout

```text
Sources/SwiftLoadCore/       Download engine, queue, persistence, API, torrent/video backends
Sources/SwiftLoad/           Native SwiftUI application
Resources/WebTorrentBridge/  Embedded WebTorrent bridge and vendored node_modules archive
Resources/Branding/          Master app icon and DMG artwork
BrowserExtension/            Manifest V3 browser extension
CrossPlatform/               Rust/GPUI cross-platform client workspace
Tests/SwiftLoadCoreTests/    Unit and integration tests
TestServer/                  Local HTTP/FTP/proxy test servers
scripts/                     Build, test, icon, zip and DMG packaging scripts
docs/                        User and developer documentation
```

## Privacy and security model

- The remote-control API binds only to `127.0.0.1`.
- No telemetry, analytics or crash-reporting SDK is included.
- Downloads, state and statistics are stored locally in Application Support.
- Browser-extension messages stay on localhost.
- External tools (`yt-dlp`, `aria2c`, `curl`, WebTorrent trackers/DHT) contact network services needed for the requested download.

Please report vulnerabilities through the process in [SECURITY.md](SECURITY.md), not through public issues.

## Contributing

Contributions are welcome. Read [CONTRIBUTING.md](CONTRIBUTING.md) before opening a pull request. By participating, you agree to follow [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md).

## License

SwiftLoad is released under the [MIT License](LICENSE).

Third-party components are used under their respective licenses; see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md). WebTorrent and its npm dependencies are vendored as a runtime archive in `Resources/WebTorrentBridge/`; inspect `package.json` and `package-lock.json` for the dependency tree.
