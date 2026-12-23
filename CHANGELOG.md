# Changelog

All notable changes to SwiftLoad are documented here. The format is inspired by [Keep a Changelog](https://keepachangelog.com/).

## [Unreleased]

### Security

- Hardened cross-platform media preview: downloaded HTML is no longer rendered in the embedded browser and JavaScript is disabled in the remaining media/PDF WebView, preventing untrusted downloaded markup from executing or making script-driven network requests merely because a file was selected.
- Pinned and verified the SHA-256 hashes of the six cross-platform `node-datachannel` prebuilt binaries when regenerating the vendored WebTorrent archive, so a changed upstream binary cannot be repackaged silently. The archive script now also codifies the existing intentional pruning of optional native accelerators instead of producing a larger, different layout on regeneration.

### Fixed

- Windows completion notifications now initialize the process-wide application identity required by the Windows toast platform integration.
- Keyboard shortcut hints in the cross-platform status bar now show platform-native `Ctrl` or `⌘` modifiers instead of the ambiguous combined `Ctrl/⌘` label.
- Browser-extension pause-all/resume-all controls now target the exact core transfer statuses; queued/scheduled downloads are no longer skipped by pause-all and queued downloads are no longer sent invalid resume requests.
- `.htm` downloads now use the same safe source/text preview as `.html` downloads instead of falling through to the generic Open fallback.
- Native DMG packaging now retries bounded transient `hdiutil` failures, clears partial outputs, prints failing-stage diagnostics, uses BSD/macOS-compatible temporary-file templates, and no longer exits through `pipefail` when the already-exited Finder process disappears during state polling.
- The primary macOS CI timeout now covers a cold-cache universal Rust build instead of canceling the cross-platform package step at 45 minutes.

### Added

- Added `swiftloadctl`, a universal cross-platform command-line controller packaged with the Rust/GPUI client. It can ping the running app, add/list downloads, show stats, pause/resume/retry/cancel/remove items by full or unique-prefix ID, run mass pause/resume and clear completed entries, change speed and priority, print stream URLs and replace expired HTTP links, with numeric batch expansion, `--json` output and validated configurable localhost-port support for scripting.
- Polished `swiftloadctl` with per-item detail output, selective torrent-file listing/inclusion control, and human-readable binary speed suffixes such as `512K` and `1.5M` in addition to raw bytes per second.
- The cross-platform status bar now persistently shows the actual bound local API port, including the ephemeral fallback port used when the configured port is busy, plus explicit API off/unavailable states.
- Browser-extension page scans now include a clear-selection control, and popup colors follow the browser/system light or dark color scheme.

### Changed

- Corrected the documented cross-platform build requirement to Rust 1.100 or newer, matching the locked GPUI dependency tree verified on macOS.
- Upgraded the cross-platform GPUI Kit and WebView stack to 1.1.0, matching the current upstream GPUI Kit reference documentation.
- Added Lucide iconography to primary GPUI actions and a live aggregate progress/speed strip in the transfer status bar, following the information-dense desktop UX direction of GPUI Kit and Spotifast without changing the monochrome design language.
- Corrected public cross-platform download links to the published 0.2.2 release; the in-tree 0.2.3 line was never tagged or released.
- CI now treats the native macOS test action as the debug build instead of compiling the same debug app twice.
- Cross-platform packaging writes per-artifact `.sha256` files, CI assembles a combined cross-platform SHA256SUMS artifact, and runtime smoke tests verify downloaded release artifacts before launching them.

## [crossplatform-0.2.3] - 2026-12-22

### Fixed

- Completed curl/FTP downloads now remove their empty hidden per-download temporary directories after the finished body is moved into place.
- Clipboard monitoring no longer re-ingests text copied by the app itself, so copying an engine log cannot create malformed downloads from embedded stream JSON; JSON object punctuation is also excluded from extracted URLs.
- Remove + file now deletes completed multi-file torrent output directories instead of only attempting regular-file deletion, while protecting the category/destination root itself.
- Pause All and selected pause actions now include queued downloads, preventing waiting items from being promoted immediately after active transfers pause.
- The cross-platform macOS CI package now builds inside the primary macOS job instead of waiting for a second runner allocation that could be queue-cancelled on runner-limited accounts.
- Native DMG packaging now bounds Finder layout automation so headless macOS runners cannot hang indefinitely; CI installs a pinned XcodeGen binary and uses the current standard Intel macOS image while arm64 runner capacity is constrained.

## [crossplatform-0.2.2] - 2026-12-22

### Fixed

- Native HTTP downloads now validate `Content-Range` boundaries exactly, reject truncated EOF responses for known sizes, preserve resumable probe data, trim untrusted stale partial bytes, restart missing segment files instead of writing sparse holes and verify every segment length before merging.
- Cancellation, removal and checksum-failure races now clean temporary segment directories and racing output files reliably; removing a download without deleting its final output still removes its hidden partial data.
- External-process output is consumed independently of process termination without losing final lines, handles carriage-return progress formats, is capped in memory and cannot block completion forever when a grandchild inherits output pipes.
- FTP/curl downloads use per-download temporary files, report file-size progress, resume safely, avoid output collisions and pass URLs, proxies and custom headers through stdin configuration instead of process command-line arguments.
- `yt-dlp` proxies and custom headers are passed through stdin configuration; Aria/curl progress parsing handles carriage-return-updated status lines.
- Importing state preserves download IDs when possible so interrupted segmented downloads can reattach to their `.swiftload-<id>` part directories; colliding IDs are still regenerated safely.
- The local API caps JSON request bodies, reports failed deletes truthfully and keeps network diagnostics responsive.
- Website copying enforces its depth limit and caps individual resource reads; exported/state files are created user-private on Unix from the start.
- Windows open/reveal actions no longer route paths through `cmd /C start`; proxy settings are validated as supported HTTP/HTTPS/SOCKS URLs and reqwest SOCKS support is enabled.
- Browser extension 0.3.5 parses scan extensions with the same separators and leading-dot normalization as download interception.

### Changed

- Maintainer documentation now records exact post-release artifact validation, annotated-tag usage and explicit GitHub Latest-release handling; the cross-platform runtime smoke workflow covers both the Ubuntu 22.04 compatibility baseline and the current Ubuntu runner.
- Security documentation now records the currently open upstream transitive dependency advisories and the safe upgrade criteria for the WebView/GTK stack.
- The two macOS CI jobs now run serially so runner-limited accounts do not leave the primary native build queued behind the cross-platform package until GitHub cancels it.

## [0.7.6] - 2026-12-22

### Fixed

- Native segmented HTTP downloads now validate `Content-Range` boundaries exactly, reject truncated EOF responses for known sizes, trim untrusted stale partial bytes, restart missing segment files safely and verify merged output before publishing it.
- Pause/resume for unknown-length HTTP downloads is byte-exact, including empty unknown-length responses; persisted segment completion metadata remains backward-compatible with older state files.
- External downloader output is consumed through EOF before termination handling, preserving final progress/path lines; carriage-return progress output is parsed correctly and stdin pipes are closed so EOF is reliable.
- FTP/curl downloads use per-download temporary files, report progress from output size, validate checksums before publishing output, clean partial files after cancellation/failure and pass URLs, proxies and custom headers through stdin configuration instead of process command-line arguments.
- Video downloads and direct playback resolution pass proxies and custom headers to `yt-dlp` through stdin configuration rather than process arguments.
- Category subfolder names are sanitized consistently, torrent metadata parsing rejects oversized/recursive/negative-length inputs safely, and remote-control paths are parsed without query strings before routing.
- Probe range validation now verifies an advertised range response instead of trusting `Accept-Ranges` alone; stale merge temporary files are no longer removed indiscriminately while another merge may be active.
- Browser extension 0.3.5 parses scan extensions with the same separators and leading-dot normalization as download interception.

## [crossplatform-0.2.1] - 2026-12-22

### Fixed

- Native HTTP bandwidth limiting is shared correctly across parallel segment workers, including live per-download limit changes.
- Completed downloads can be restarted cleanly; stale temporary segment data is removed before the new attempt.
- The default download directory now falls back safely when the platform does not expose a XDG/system Downloads directory.
- Settings, speed-limit input and first-run/empty-selection states were tightened in the monochrome GPUI interface.
- Open/reveal actions and file pickers use safer platform fallbacks on Linux and Windows.
- The loopback API returns HTTP 409 for duplicate cross-platform download URLs and documents implementation-specific retry/restart behavior.
- Very fast downloads now still produce completion notifications when the first UI observation is already the completed state.
- Completed media previews resolve local files instead of stale WebTorrent stream URLs; torrent preview paths are constrained to safe relative paths.
- WebTorrent runtime packaging is portable across macOS, Linux and Windows: the vendored archive contains matching native prebuilds, avoids Windows-hostile symlink shims and the helper detects both `node` and `node.exe` with a Node.js 22+ requirement.
- Portable packages now always refresh bundled WebTorrent modules from the vendored archive, even when a development `node_modules` directory exists in the checkout; macOS bridge-copy failures are no longer hidden by shell conditional error suppression.
- Linux release builds now use the Ubuntu 22.04 runner instead of the moving latest Ubuntu image, keeping prebuilt artifacts compatible with glibc 2.35 and newer.
- Torrent packaging and streaming tests now use deterministic local webseed fixtures instead of relying on public-swarm availability.
- The cross-platform macOS package `Info.plist` now derives its version from the Rust crate instead of a hardcoded release string.

### Changed

- Polished the monochrome cross-platform interface, grouped settings, transfer rows, menus, notifications and public screenshot gallery.
- Browser extension 0.3.4 skips URLs already present in SwiftLoad during page-scan batch handoff instead of failing duplicate additions, and its host access is narrowed to localhost plus temporary user-invoked `activeTab` page access.

## [0.7.5] - 2026-12-22

### Changed

- Refreshed the flat application icon, browser-extension icons, DMG artwork and social-preview artwork across the native app package.
- Refreshed the vendored WebTorrent runtime archive used by the embedded bridge and documented the Node.js 22+ requirement more prominently.
- Browser extension 0.3.4 handles duplicate page-scan URLs more gracefully and narrows host access to localhost plus temporary user-invoked `activeTab` page access.
- The default native HTTP User-Agent now matches the 0.7.5 application version instead of a stale release string.

### Fixed

- Release/test packaging is more portable: torrent fixtures are deterministic, native-module packaging avoids non-Mach-O signing attempts and the vendored archive can be reused safely across supported desktop platforms.
- The native torrent launcher now rejects Node.js older than 22 before choosing the WebTorrent bridge, allowing the `aria2c` fallback or a clear dependency error instead of an opaque helper failure.

## [crossplatform-0.2.0] - 2026-12-14

### Added

- Embedded browser-backed media preview in the GPUI client for local/streamed video, audio, PDF and HTML files, with platform-native startup integration for macOS, Linux/X11 and Windows WebView2.
- Multi-select in the transfer list: normal single selection, platform-convention toggle selection, Shift ranges, mass pause/resume/retry/remove and mass priority changes.
- Drag-to-reorder queue rows with a monochrome drag preview; equal-priority queued transfers now start in visible queue order.
- Native application menus for file/edit/transfer/view actions, including Settings, torrent-file picker, website copier, link replacement, copy-URL, select-all, range-extension, clear-selection/search, cancel and pause shortcuts, plus right-click transfer context menus for pause/retry/open/reveal/copy/priority/remove operations.
- Cross-platform tray/menu-bar controller using `tray-icon`: monochrome arrow icon, live aggregate speed title, show/pause-all/resume-all/quit actions and activation on left click.
- Windows builds now use the GUI subsystem, so launching the portable executable does not keep a spare console window open.

### Changed

- Queue ordering is now meaningful in the cross-platform scheduler: priority remains primary, while equal-priority queued items follow the visible queue order instead of creation time.
- Expanded the cross-platform screenshot gallery and parity documentation.

## [crossplatform-0.1.0] - 2026-12-14

### Added

- Initial alternative Rust/GPUI desktop client for macOS, Windows and Linux in `CrossPlatform/`.
- Monochrome transfer list, detail pane, settings, keyboard shortcuts, drag-and-drop, notifications, image/text previews, speed graphs, segment and torrent piece maps.
- Native HTTP/HTTPS engine with multi-connection ranges, pause/resume, retries, checksums, replacement links, proxies, custom headers, bandwidth limits, categories, scheduler, batch series and website copying.
- Shared WebTorrent bridge integration, selective torrent files, dynamic torrent rate control and stream URLs; `yt-dlp`, `curl` and `aria2` external-engine support.
- Browser-extension-compatible loopback API with an enable/disable setting, configurable port, redacted per-download header values, user-private state/export files, import/export JSON state and portable macOS/Linux/Windows packaging scripts.
- Universal macOS packaging when both Rust targets are installed; CI coverage for strict formatting, Clippy, tests and native packages on macOS, Ubuntu and Windows.

### Fixed

- Settings action controls use a two-column grid so the completion action remains visible at normal window widths.
- Very small transparent images are previewed on a magnified checkerboard instead of falling through to the unavailable state.

## [0.7.4] - 2026-12-14

### Fixed

- Native segmented downloads now bypass URLSession response caching and merge segment files through reusable POSIX buffers instead of accumulating autoreleased `Data` chunks. In the controlled 512 MiB loopback benchmark, post-completion footprint dropped from about 622 MB in 0.7.3 to about 130 MB in 0.7.4.

### Documentation

- Added a focused feature gallery with cropped examples of interactive maps, previews, torrent file actions and logs.
- Added reproducible benchmark/resource-usage notes with methodology, environment and caveats.

## [0.7.3] - 2026-12-14

### Improved

- Speed graphs are interactive: hovering shows a scrubber, exact point and timestamped speed tooltip.
- Segment and torrent piece maps are clickable, with selection details and native per-part tooltips.
- Torrent file rows now provide quick Open/Reveal actions plus a context menu for opening, revealing and copying paths.
- Existing torrent component files can be opened or revealed even while the overall torrent is still incomplete.
- External downloader logs can be copied with one click.

## [0.7.2] - 2026-12-13

### Improved

- File preview is now type-aware: PDFs render as real pages, video/audio opens in an AVKit player, and text-like files show selectable content with a 64 KB preview cap.
- Empty search/filter results now have a distinct recovery state with reset actions instead of looking like an empty library.
- Download rows and detail metadata hide speed/ETA placeholders for inactive completed items while preserving live speed/ETA during transfers.
- The menu-bar item now actually shows live transfer speed next to the icon when the corresponding setting is enabled.

## [0.7.1] - 2026-12-13

### Fixed

- The selective-torrent collision regression test now extracts the bundled WebTorrent dependency archive like the production bridge, so fresh checkouts and CI exercise the same layout as packaged builds.

## [0.7.0] - 2026-12-13

### Added

- Expanded built-in video/audio page routing from 11 domains to 100+ domains across YouTube, Vimeo, TikTok, Twitch, Reddit, X/Twitter, Instagram, Facebook, VK, OK.ru, RuTube, Dzen, Yandex Video/Music, Bilibili, Niconico, Rumble, Odysee, SoundCloud, Bandcamp, BBC, TED and other `yt-dlp`-supported platforms.
- Additional custom video domains can be configured in Settings for rare sites, self-hosted PeerTube-style instances and corporate video portals.
- Per-download custom HTTP headers are now forwarded to `yt-dlp` both for video downloads and direct-playback resolution, enabling cookie/authenticated extractor workflows.
- Dedicated video-site documentation with supported-domain groups, custom-domain setup, cookies and troubleshooting.
- Remote API `POST /downloads` now accepts optional per-download `headers`; list responses redact header values instead of exposing cookies or tokens back to API clients.
- Direct HTTP/HTTPS media URLs can be opened in the stream player even while a separate download of the same file is still in progress.
- Browser extension 0.3.3 with more reliable handoff/error reporting; detail-panel actions now move to a second row instead of clipping in narrow windows.

### Fixed

- Torrent metadata paths are sanitized consistently with the WebTorrent bridge, preventing traversal or empty-path components from affecting selective-file cleanup and playback lookup.
- Selective torrent cleanup now tracks artifacts created by the current download and never deletes unselected files that already existed in the destination folder. WebTorrent also writes overlapping piece data for pre-existing unselected files into a temporary copy-on-write shadow file, so invalid or partial user files at the same path are not expanded or overwritten. The aria2 fallback explicitly keeps overwrite/integrity-rewrite behavior disabled rather than risking user-owned files.
- Corrupted download-state JSON is copied to a timestamped backup before recovery; state, export and backup JSON files are written with user-only `0600` permissions because they can contain sensitive headers or cookies.
- Cookie/custom headers are passed to `yt-dlp` through stdin configuration instead of process command-line arguments, reducing local process-list exposure.
- Failed checksum verification no longer leaves a partial merged output file behind.
- Media streaming rejects malformed byte ranges with HTTP 416 instead of falling back to a full-file response.
- Remote Control request parsing now rejects invalid or oversized content lengths safely, and JSON error/stream responses use standards-compliant escaping.
- Browser extension popup scrolls correctly in small windows, reports failed page handoffs and mass-action errors, and avoids duplicate browser restarts after a successful SwiftLoad handoff.
- Shift+Return/Escape keyboard handling in the main window no longer depends on a broken SwiftUI key-equivalent pattern.
- Website copier now uses the shared application User-Agent instead of a stale hardcoded version string.

## [0.6.2] - 2026-12-13

### Added

- Polished native list UI with capsule status badges, hover/selection quick actions and exact percent/speed metadata in rows.
- Aggregate active-transfer bar with circular overall progress, active count, current total speed and remaining bytes.
- Configurable automatic network retry count from 0 to 20 attempts in Settings; the default remains 8.
- Add Download now shows the number of valid URLs and probe results with file size plus range/resume support.
- Drag-and-drop now handles browser file-download links, selected text, URI lists, HTML link representations, multiple payloads and duplicate URLs more robustly.

### Fixed

- Dragging browser file links or plain selected URL text into the app reliably creates exactly one download; `.torrent` drop behavior is preserved.
- Browser-download interception now cancels the browser transfer before handoff, reducing small-file races, and restarts one normal browser download if SwiftLoad is unavailable instead of loop-canceling.
- Destructive delete-file action now asks for explicit confirmation before removing both the list entry and the output file.
- Search focus is released when selecting rows; the first Escape clears search text and the second removes keyboard focus.
- Browser extension JavaScript and manifest are validated as part of the test script.

### Notes

- Some browsers do not expose any loadable URL representation when dragging an ordinary webpage link. Use the extension context-menu handoff for those links; browser file-download links, copied URLs and selected URL text are supported by drag-and-drop.

## [0.6.1] - 2026-12-13

### Added

- Redesigned simple flat macOS-style app icon, browser-extension icons, social preview and DMG background.
- Update/replace an expired HTTP/HTTPS link from the context menu, details panel or `⌘L`; partial range segments are preserved when the replacement file has the same size and range support.
- Reliability documentation covering pause/resume, app relaunch, network interruption, cancel/remove behavior and link refresh semantics.
- Release app bundles now include the MIT license and third-party notices inside `Contents/Resources` for clearer binary-distribution compliance.

### Fixed

- Canceling a native segmented download now removes temporary segment files instead of leaving orphaned cache data.
- Permanent HTTP errors such as `401`, `403`, `404`, `410` and `416` no longer enter the network retry loop.
- Transient network failures now retry up to 8 times, covering roughly a minute of intermittent connectivity.
- Automatic retry backoff is no longer bypassed by the queue timer after a server/network outage.
- DMG packaging retries transient volume-attach failures instead of intermittently aborting the release script.
- `⌘A` and `⌘⌫` no longer hijack standard text editing inside search/input fields; they act on rows only when a text field is not focused.

## [0.6.0] - 2026-12-13

### Added

- QuickLook-powered thumbnails/previews for document, text and other macOS-supported file types beyond the built-in image/video/PDF renderers.
- On-demand SHA-256 calculation in file preview and the details panel, including copy-to-clipboard and a visible match/mismatch result when an expected checksum exists.
- File creation/modification dates in quick preview metadata.
- Main-window status bar with visible/selected counts, selected bytes, current total speed and free disk space.
- Dedicated paused-downloads sidebar filter; the former ambiguous active filter is now explicitly named unfinished downloads.
- Disk-space preflight before starting or resuming downloads with a known remaining size.
- Browser-extension page scanner finds file/media links, shows them with checkboxes and sends selected links to SwiftLoad in batches.

### Fixed

- SHA-256 validation now also applies to single-file downloads completed through external engines such as FTP/`curl` and video downloaders; mismatches are marked failed instead of silently completing.
- External checksum verification preserves the detected final output path while validation runs asynchronously.

## [0.5.0] - 2026-12-13

### Added

- Keyboard-first download control: direct ⌘V paste-to-download outside text fields, full menu shortcuts, arrow/shift selection, Space preview, Escape selection clearing, ⌘F search focus and an in-app shortcut reference.
- Type-aware row thumbnails and quick file previews for images, videos, PDFs, documents and archives.
- Professional details panel with overview metadata, speed graph, HTTP segment map, torrent verified-piece map, per-file progress and external-engine log.
- Torrent files can be included or excluded before start and while a torrent is paused.
- WebTorrent now reports per-file paths/progress and aggregate verified-piece maps to the native UI.
- Double-click opens cinema for streamable downloads or a preview/details sheet for regular files.

### Fixed

- Arrow-key selection no longer falls through to the sidebar because of extra macOS event flags.
- Preview and shortcut sheets now expose visible close controls and support Escape.
- Compact-mode row rebuilding preserves correct completed progress tint.
- Pausing or canceling torrents clears stale peer counters.
- Direct paste-to-download dismisses the clipboard suggestion for the same URL, avoiding duplicate prompts.
- Direct ⌘V uses the physical V key so it also works with non-Latin keyboard layouts.
- Search focusing has an AppKit fallback for macOS versions before `.searchFocused`.

## [0.4.1] - 2026-12-13

### Security

- The local control API and media streaming server no longer send permissive cross-origin headers. Protected control endpoints also require a custom client header, blocking simple-request CSRF from unrelated websites; the bundled extension sends that header and relies on its extension host permission.
- Website copier output paths are sanitized segment-by-segment and constrained to the selected destination.
- WebTorrent storage uses a defensive path-safe chunk store and reports sanitized torrent root paths.

### Added

- Release packaging now builds universal macOS binaries for Apple Silicon and Intel.
- Vendored WebTorrent native modules now include macOS `x86_64` prebuilds beside `arm64`; `node-datachannel` is packaged as a universal binary.
- Added a repeatable script for rebuilding the vendored WebTorrent dependency archive.
- Release packaging now emits a matching SHA-256 checksum file beside the DMG and zip.
- Development/test copies of the WebTorrent bridge now refresh vendored modules when the dependency archive changes instead of silently reusing stale native modules.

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
