# Changelog

All notable changes to SwiftLoad are documented here. The format is inspired by [Keep a Changelog](https://keepachangelog.com/).

## [0.4.0] - 2026-12-13

### Added

- Polished application icon, browser-extension icons and branded DMG installer.
- DMG packaging script with custom volume icon, background, Applications symlink and Finder layout.
- WebTorrent streaming API endpoint: `GET /downloads/<uuid>/stream`.
- Cinema bitrate/headroom hint when a configured speed limit is too close to the video bitrate.
- Far-seek integration coverage at 230 MiB.
- Magnet-link support through browser-extension context menus.
- Network diagnostics, connection statistics and expanded local API coverage.
- Configurable User-Agent presets, up to 64 HTTP range parts, tracker/network port settings and UPnP/NAT-PMP options.
- Multi-file torrent video selection, subtitle support, peer/buffer status and selective-file cleanup.
- Batch import of URL and magnet lists.

### Fixed

- WebTorrent playback watchdog no longer cancels pieces that are still making progress.
- WebTorrent watchdog timing now matches its 250 ms timer cadence.
- Cinema far seeks recover more reliably during incomplete torrent playback.
- Per-download speed-limit state is preserved and reflected correctly in the UI.

## [0.3.0] - 2026-12-13

### Added

- Embedded WebTorrent engine and cinema mode for watching video while a torrent downloads.
- Dynamic HTTP Range streaming server with piece prioritization and seek recovery.
- Direct YouTube/Vimeo/Archive.org playback through `yt-dlp` URL resolution.
- Live speed-limit changes for active WebTorrent downloads.
- Subtitle and thumbnail support for video downloads.

### Fixed

- Local release signing for embedded frameworks and native WebTorrent modules.
- Clipboard copy of stream URLs no longer triggers clipboard auto-add unintentionally.

## [0.2.0] - 2026-12-13

### Added

- Search, sorting, bulk pause/start/clear actions.
- Persistent traffic statistics and global/per-download speed graphs.
- Batch URL series generator.
- Per-download bandwidth limits.
- Post-completion actions.
- Browser-extension filtering, statistics and bulk controls.
- Torrent selective-file downloading.

### Fixed

- Bandwidth-limit burst behavior.
- Pause accounting consistency with bytes on disk.
- Sparse placeholder cleanup for selective torrent downloads.

## [0.1.0] - 2026-12-12

### Added

- Initial native Swift/SwiftUI download manager.
- Multi-segment HTTP/HTTPS downloads with pause/resume and checksum validation.
- Queue, priorities, scheduler, categories, speed limits and import/export.
- FTP, website copying, magnet/torrent and video-download integration.
- Menu-bar app, local HTTP API and Chrome browser extension.
- Integration test suite with local protocol fixtures.
