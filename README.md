<div align="center">

![SwiftLoad](docs/screenshots/social-preview.png)

# SwiftLoad

**Native macOS download manager written in Swift and SwiftUI**

[![Platform](https://img.shields.io/badge/platform-macOS%2014%2B-blue)](docs/installation.md)
[![Swift](https://img.shields.io/badge/Swift-5-orange)](https://www.swift.org/)
[![License](https://img.shields.io/badge/license-MIT-green)](LICENSE)
[![CI](https://github.com/yakushevhk/Download/actions/workflows/ci.yml/badge.svg)](https://github.com/yakushevhk/Download/actions/workflows/ci.yml)
[![Tests](https://img.shields.io/badge/tests-70%20passed%20%C2%B7%202%20skipped-brightgreen)](docs/testing.md)

[Download DMG](https://github.com/yakushevhk/Download/releases/latest) · [Documentation](docs/installation.md) · [Reliability](docs/reliability.md) · [Shortcuts](docs/shortcuts.md) · [Browser extension](docs/browser-extension.md) · [API](docs/api.md)

</div>

SwiftLoad is an open-source download manager for macOS in the spirit of Free Download Manager and Motrix. It combines a native segmented HTTP engine, torrents with cinema-style streaming, video-site downloads, browser integration, scheduling, traffic limits and a local automation API in one SwiftUI application.

> Русское резюме: нативный менеджер загрузок для macOS с многопоточным скачиванием, торрентами, просмотром видео из торрента во время докачки, YouTube/video downloads, браузерным расширением, лимитами скорости, планировщиком и локальным API. Готовый DMG лежит в [Releases](https://github.com/yakushevhk/Download/releases/latest).

## Screenshots

| Download list, status bar and details | Cinema mode |
| --- | --- |
| ![Main window with status bar and hash details](docs/screenshots/detail-map.png) | ![Cinema mode](docs/screenshots/cinema-mode.png) |

| Torrent files | File preview | Keyboard shortcuts |
| --- | --- | --- |
| ![Torrent files](docs/screenshots/torrent-files.png) | ![File preview](docs/screenshots/file-preview.png) | ![Keyboard shortcuts](docs/screenshots/shortcuts-help.png) |

| Settings | Browser extension | DMG installer |
| --- | --- | --- |
| ![Settings](docs/screenshots/settings.png) | ![Browser extension](docs/screenshots/browser-extension.png) | ![DMG installer](docs/screenshots/dmg-installer.png) |

## Features

### Downloads and queues

- Multi-connection HTTP/HTTPS downloads using byte-range segments, up to 64 parts.
- Pause, resume, restart, automatic retry and seamless state recovery after app relaunch.
- Refresh/replace an expired HTTP/HTTPS link through the context menu, details panel or ⌘L; partial segments are preserved when the replacement file has the same size and range support.
- Queue, priorities, simultaneous-download limit and time-of-day scheduler.
- Categories with automatic detection and per-category target folders.
- Search, sorting and bulk actions: start all, pause all, clear completed/failed.
- Keyboard-first control: direct ⌘V paste-to-download, navigation, selection, file actions, shortcut help and text-field-safe paste behavior.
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

- Download videos from YouTube, Vimeo, TikTok, Archive.org and other `yt-dlp`-supported sites.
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
- Localhost-only HTTP API for remote control and integrations.

See [the full API reference](docs/api.md) for endpoints and examples.

## Download

Current release: **SwiftLoad 0.6.1**

1. Open [GitHub Releases](https://github.com/yakushevhk/Download/releases/latest).
2. Download `SwiftLoad-0.6.1.dmg` (recommended) or `SwiftLoad-macOS.zip`.
3. Drag `SwiftLoad.app` into `Applications`.
4. On first launch, right-click the app and choose **Open**.

The distributed build is locally ad-hoc signed, not notarized. macOS Gatekeeper may require explicit approval on first launch. Release artifacts produced by the packaging script are universal macOS binaries (`arm64` + `x86_64`); see [docs/building.md](docs/building.md) for source builds.

## Optional engines

Native HTTP/HTTPS downloading works without external tools. For the complete feature set install:

```sh
brew install node aria2 yt-dlp ffmpeg
```

- `node` — embedded WebTorrent bridge and cinema mode. The JavaScript dependencies are already bundled in the app; no `npm install` is needed.
- `aria2c` — fallback torrent engine.
- `yt-dlp` — video-site downloads and direct playback resolution.
- `ffmpeg` — merging video/audio and media conversion performed by `yt-dlp`.

## Quick start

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
# dist/SwiftLoad-0.6.1.dmg
# dist/SwiftLoad-macOS.zip
```

More details: [installation](docs/installation.md), [building](docs/building.md), [keyboard shortcuts](docs/shortcuts.md), [testing](docs/testing.md).

## Repository layout

```text
Sources/SwiftLoadCore/       Download engine, queue, persistence, API, torrent/video backends
Sources/SwiftLoad/           Native SwiftUI application
Resources/WebTorrentBridge/  Embedded WebTorrent bridge and vendored node_modules archive
Resources/Branding/          Master app icon and DMG artwork
BrowserExtension/            Manifest V3 browser extension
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
