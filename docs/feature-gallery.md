# SwiftLoad feature gallery

This gallery uses real captures from manual regression runs. Focused crops show the exact control being described rather than decorative full-screen screenshots.

## Transfer list and daily workflow

| Focused capture | What it demonstrates |
| --- | --- |
| ![Rows with status badges and quick actions](screenshots/focused/download-rows-statuses.png) | Type-aware rows, completion/cancellation badges, exact size/progress metadata, source host and hover quick actions. |
| ![Active transfers](screenshots/active-transfers.png) | Active-transfer summary, aggregate speed/remaining bytes, per-row speed/ETA and bulk toolbar state. |
| ![Compact mode](screenshots/compact-mode.png) | High-density list mode for large libraries. |
| ![Dark mode](screenshots/dark-mode.png) | Native dark appearance with the same information density. |

## Interactive transfer details

| Focused capture | What it demonstrates |
| --- | --- |
| ![Interactive speed graph tooltip](screenshots/focused/interaction-speed-tooltip.png) | Hovering the speed graph shows a scrubber, exact point speed and timestamp. |
| ![Clickable HTTP segment map](screenshots/focused/interaction-segment-selection.png) | Clicking a segment selects it, highlights the corresponding part and shows exact bytes plus temporary part-file identity. Clicking again deselects it. |
| ![Clickable torrent piece map](screenshots/focused/interaction-piece-selection.png) | Torrent pieces are individually inspectable; the selected piece line shows the piece number and verified percentage. |
| ![Packaged segment selection](screenshots/focused/packaged-segment-selection.png) | The same interaction was smoke-tested in the exact packaged release build, not only in a Debug build. |

## Torrents and cinema mode

| Capture | What it demonstrates |
| --- | --- |
| ![Torrent file quick actions](screenshots/focused/torrent-file-quick-actions.png) | Per-file progress plus quick Open/Reveal actions for files that already exist, including files completed before the whole torrent finishes. |
| ![Torrent file context menu](screenshots/focused/torrent-file-context-menu.png) | Per-file context menu: open, reveal in Finder and copy path. |
| ![Torrent file selection](screenshots/torrent-files.png) | Multi-file torrent inspection and selective download before start or while paused. |
| ![Cinema mode](screenshots/cinema-mode.png) | Watching video while the torrent is still incomplete, with piece-prioritized seeking. |
| ![External engine log copy](screenshots/focused/external-log-copy.png) | Live external-engine log with one-click copy for diagnostics. |

## Type-aware previews and file information

| Capture | What it demonstrates |
| --- | --- |
| ![Selectable text preview](screenshots/focused/text-file-preview.png) | Text-like files render selectable content inside the preview instead of a generic icon only. |
| ![Media preview](screenshots/media-preview.png) | Video/audio preview uses an AVKit player with metadata and file actions. |
| ![File metadata and checksum](screenshots/file-preview.png) | File type, timestamps, size, path, SHA-256 calculation/copying, Open/Reveal/Copy actions. |

## Adding, repairing and automating downloads

| Capture | What it demonstrates |
| --- | --- |
| ![Smart Add Download probe](screenshots/add-download-probe.png) | URL validation, file-name/category/parts controls and live probe metadata such as size/range support. |
| ![Batch numbered series](screenshots/batch-import.png) | Batch import and numbered URL series generation such as `file[001-100].zip`. |
| ![Refresh expired link](screenshots/update-link.png) | Replacing an expired URL while preserving compatible partial segment data. |
| ![Browser extension scanner](screenshots/browser-extension.png) | Scanning a page for downloadable files/media and sending selected links to the app. |
| ![Menu bar control](screenshots/menu-bar.png) | Menu-bar speed graph and quick control surface. |

## Settings, diagnostics and reference

| Capture | What it demonstrates |
| --- | --- |
| ![Network settings](screenshots/settings-network.png) | Global/per-download bandwidth behavior, proxy, torrent network ports and tracker configuration. |
| ![Integration settings](screenshots/settings.png) | Local API, external engines, video-site and browser-integration settings. |
| ![Network diagnostics](screenshots/network-diagnostics.png) | Endpoint latency, approximate speed test and connection diagnostics. |
| ![Shortcut reference](screenshots/focused/shortcuts-reference.png) | In-app keyboard shortcut reference; the full matrix is in [shortcuts.md](shortcuts.md). |
| ![DMG installer](screenshots/dmg-installer.png) | Branded release DMG with drag-to-Applications installation. |

## Verification behind the captures

The interactive crops above come from recorded manual regression sessions in which the tester also verified controlled HTTP hashes, torrent completion, file-path copying, Finder reveal behavior, log copying, segment/piece select-deselect behavior and packaged-app process ownership. See [testing.md](testing.md) for the manual matrix and [benchmarks.md](benchmarks.md) for performance/resource measurements.
