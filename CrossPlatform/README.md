# SwiftLoad CrossPlatform (GPUI/Rust)

SwiftLoad CrossPlatform is the alternative desktop client in this repository. The native Swift/SwiftUI application remains the primary macOS product; this Rust implementation uses [GPUI Kit](https://gpui-kit.com/) to run on macOS, Windows and Linux from one codebase.

The interface deliberately uses a simple monochrome visual language. State is communicated through typography, position, progress shape and motion rather than accent colors. The reference-to-product mapping is documented in [the GPUI design direction](../docs/crossplatform-design.md).

![SwiftLoad CrossPlatform main window](../docs/screenshots/crossplatform/main-light.png)

## Feature set

### Downloads and queues

- HTTP/HTTPS downloads with metadata probing and automatic single-connection fallback
- Multi-connection Range downloads with 1–64 parts per file
- Pause, resume, retry, cancellation and byte-exact final merge validation
- Replacement of expired HTTP links with size/range compatibility checks and preserved partial progress
- Resume after application restart through persisted segment state
- SHA-256 calculation and optional expected-checksum validation
- Queue priorities, concurrent-download limit, automatic retry with backoff and time-of-day scheduler
- Batch paste/import of multiple URLs and numbered series such as `file[001-100].zip`
- Automatic category detection and category subfolders
- Import/export of portable JSON state with URL deduplication
- Website copier for static pages and same-host/external assets

### Network control

- Global bandwidth limit shared by native segments
- Per-download bandwidth limits that can be changed while native downloads are active
- Dynamic per-download and global rate control for the WebTorrent bridge
- HTTP/HTTPS/SOCKS proxy configuration for native and supported external engines
- Configurable User-Agent
- Enable/disable the loopback browser-extension API and configure its port
- Per-download custom headers and Referer through the local API/browser handoff

### Torrents, video and media

- Magnet links and local `.torrent` files through the shared WebTorrent bridge when `node` is available
- `aria2` command-line fallback for torrents when WebTorrent is unavailable
- Live peers, verified-piece map, per-file progress and stream URL parsing
- Selective torrent files; changing selection restarts an active torrent with preserved on-disk data
- Stream button opens the WebTorrent HTTP stream while downloading for cinema-style playback in the system/browser player
- Video-site downloads through `yt-dlp` with the same broad domain support as the primary client
- FTP/FTPS downloads through `curl`, including resume/collision-safe output names
- Embedded browser-backed media preview for video/audio with JavaScript disabled, plus inline image/text/source previews; PDF preview appears where the platform WebView includes PDF support, downloaded HTML is shown as source rather than executed, and other file types open in the system viewer

### Desktop integration

- Monochrome light/dark theme with Lucide iconography and semantic GPUI Kit components
- Transfer list, detail pane, live speed graph, interactive segment map, torrent piece map and live aggregate progress/throughput in the bottom status bar
- Multi-select with plain click, platform-convention toggle click, Shift ranges and mass pause/resume/retry/priority/remove actions
- Drag-and-drop queue reordering in queue sort mode; equal-priority queued items start in visible queue order
- Row quick actions, right-click context menu, sorting modes, completion/failure notifications and engine-log display/copying
- Native application menus where the platform shell exposes them, discoverable keyboard shortcuts everywhere, plus a cross-platform tray/menu-bar controller with live aggregate speed, show/pause-all/resume-all/quit actions
- Drag-and-drop `.torrent` files or text files containing URLs into the window
- Clipboard monitoring for copied HTTP/FTP/magnet URLs
- Optional completion action: do nothing, reveal the file or open it
- Open/reveal actions for macOS, Windows and Linux shells
- `swiftloadctl` command-line controller for scripting and terminal-first control of the running app on every supported desktop platform
- Keyboard-first operation on all platforms
- Clear first-run and selection states plus validated, grouped settings

## Screenshots

| Light transfer list | Dark transfer detail |
| --- | --- |
| ![Main window](../docs/screenshots/crossplatform/main-light.png) | ![Detail pane](../docs/screenshots/crossplatform/detail-dark.png) |

| Embedded media preview | Inline image preview |
| --- | --- |
| ![Embedded media preview](../docs/screenshots/crossplatform/embedded-media.png) | ![Inline image preview](../docs/screenshots/crossplatform/file-preview.png) |

| Multi-select | Grouped settings |
| --- | --- |
| ![Multi-select](../docs/screenshots/crossplatform/multi-select.png) | ![Settings](../docs/screenshots/crossplatform/settings.png) |

| Transfer context menu | Queue drag reorder |
| --- | --- |
| ![Transfer context menu](../docs/screenshots/crossplatform/context-menu.png) | ![Queue drag reorder](../docs/screenshots/crossplatform/queue-reorder.png) |

| Native File menu | Native Transfers menu | Tray/menu-bar controller |
| --- | --- | --- |
| ![Native File menu](../docs/screenshots/crossplatform/native-file-menu.png) | ![Native Transfers menu](../docs/screenshots/crossplatform/native-transfers-menu.png) | ![Tray controller](../docs/screenshots/crossplatform/tray-menu.png) |

## Build and test

Requirements: Rust 1.100 or newer (the maximum dependency MSRV in the locked tree); macOS 15 or newer for macOS builds, Windows 10 or newer with MSVC Build Tools for Windows builds, or the Ubuntu packages listed by the upstream [GPUI Kit getting-started guide](https://gpui-kit.com/docs/getting-started) for Linux builds.

```bash
cd CrossPlatform
./scripts/build.sh
./scripts/test.sh
cargo run -p swiftload-crossplatform
```

Useful direct commands:

```bash
cargo fmt --all -- --check
cargo clippy --workspace --all-targets -- -D warnings
cargo test --workspace
cargo build --release -p swiftload-crossplatform
```

## Packages

Current CI-built downloads are published on the [`crossplatform-v0.2.2` release page](https://github.com/yakushevhk/Download/releases/tag/crossplatform-v0.2.2). To build locally:

```bash
./scripts/package.sh
```

On Windows, run the scripts from Git Bash rather than WSL. If WSL is installed, invoke the script explicitly as `/usr/bin/bash ./scripts/package.sh` inside Git Bash so `bash` does not resolve to Windows' WSL launcher.

- macOS: universal `arm64 + x86_64` `dist/SwiftLoad-CrossPlatform.app` and `SwiftLoad-CrossPlatform-macOS.zip` when both Rust targets are installed
- Linux: x86_64 GNU/Linux `SwiftLoad-CrossPlatform-linux.tar.gz` with a portable directory layout; CI builds it on Ubuntu 22.04 for broader GNU/Linux compatibility; distributions with glibc older than 2.35 may need a source build
- Windows: x86_64 `SwiftLoad-CrossPlatform-windows.zip` with a portable directory layout

### Install/run the portable packages

Before installing, download `SwiftLoad-CrossPlatform-0.2.2-SHA256SUMS.txt` from the same release and compare its matching line with the artifact hash produced by `sha256sum` on Linux, `shasum -a 256` on macOS or `Get-FileHash` on Windows.

- macOS: unzip the archive, move `SwiftLoad-CrossPlatform.app` somewhere writable such as `Applications`, then right-click **Open** on first launch. Builds are ad-hoc signed and not notarized.
- Linux: extract the tarball and run `./SwiftLoad-CrossPlatform-linux/swiftload-crossplatform`. The executable uses system GTK/WebKitGTK libraries; on Debian/Ubuntu install WebKitGTK 4.1, GTK 3, XKB/ALSA runtime libraries and GStreamer playback plugins (exact package names vary by release). Without the relevant codecs, downloads still work but embedded video preview can be blank.
- Windows: extract the zip and run `swiftload-crossplatform.exe`. The WebView2 Runtime is required and is already present on most current Windows 10/11 systems; install Microsoft's Evergreen WebView2 Runtime if the window does not start. The portable executable is not code-signed, so SmartScreen may ask for explicit confirmation.

Packages include `Resources/WebTorrentBridge` when it exists in the checkout, the `swiftloadctl` command-line controller, plus `LICENSE`, the npm bridge notices and the generated Rust dependency notices in `THIRD_PARTY_NOTICES.html`. The vendored WebTorrent archive is authoritative inside portable packages, even if a development `node_modules` directory exists in the checkout. The Rust notice inventory is reproducible with `cargo about generate about.hbs` using the checked-in `about.toml`/`about.hbs`. Build Windows artifacts on Windows (or the CI Windows runner); cross-compilation from macOS is not assumed. macOS builds are ad-hoc signed unless a signing identity is added by the packager.

CI runs formatting, Clippy and tests on Ubuntu 22.04, then packages native artifacts on macOS, Ubuntu 22.04 and Windows runners.

## External tools

The native HTTP engine works without external tools. Optional engines are used when available:

```bash
# macOS
brew install yt-dlp aria2 curl node ffmpeg

# Windows example
winget install yt-dlp aria2 ffmpeg
# install Node.js 22+ and curl through their normal Windows installers

# Debian/Ubuntu example
sudo apt install aria2 curl ffmpeg
# install a current yt-dlp release or pipx package; distro yt-dlp packages are often outdated
# install Node.js 22+ through the official Node.js installer or NodeSource
```

For WebTorrent streaming the app searches for `Resources/WebTorrentBridge/helper.mjs` in the source checkout or beside the packaged executable/app resources. Node.js 22 or newer must be installed. Packaged builds include the bridge dependencies; no `npm install` is needed. The bridge is shared with the primary Swift application.

## Browser extension API

The app listens on `127.0.0.1:46123` by default and implements the connector API used by the SwiftLoad browser extension. The API can be disabled or moved to another localhost port in Settings. If the primary Swift app already owns the configured port, the cross-platform client falls back to an ephemeral localhost port and shows it in the status bar; enter that port in the extension settings:

- `GET /ping`
- `GET /stats`
- `GET /diagnostics`
- `GET/POST /downloads`
- `GET /downloads/<id>`
- `GET /downloads/<id>/stream`
- `POST /downloads/<id>/pause|resume|retry|cancel`
- `POST /downloads/<id>/speed` with `{"bytesPerSecond": 0}`
- `POST /downloads/<id>/priority` with `{"priority": 0}`
- `POST /downloads/<id>/url` with `{"url": "https://…"}` to replace an expired HTTP link while preserving compatible partial progress
- `POST /downloads/<id>/files` with `{"index": 0, "selected": false}` for selective torrent files
- `DELETE /downloads/<id>`

Protected endpoints require `X-SwiftLoad-Client: swiftload-macos`. The server binds only to loopback and does not send CORS allowances to websites; the browser extension uses its extension host permissions. Per-download header values are redacted in list/detail API responses, and state/export files are written user-private on Unix. `POST /downloads` accepts `url`, `fileName`, `category`, `parts`, `headers`, `referrer`, `speedLimitBytesPerSecond` and `checksumSHA256`; an exact duplicate URL returns HTTP 409.

## Command-line controller

Packages also include `swiftloadctl`, a small universal CLI for controlling the already running cross-platform app through the same loopback API. It works identically on macOS, Windows and Linux; use it for shell scripts, automation, SSH sessions or terminal-first control without adding a second backend/service.

```sh
swiftloadctl ping
swiftloadctl add https://example.com/file.zip
swiftloadctl list
swiftloadctl pause 3d7d6a8c
swiftloadctl resume 3d7d6a8c
swiftloadctl get 3d7d6a8c
swiftloadctl files 3d7d6a8c
swiftloadctl file 3d7d6a8c 0 off
swiftloadctl speed 3d7d6a8c 1.5M
swiftloadctl pause-all
swiftloadctl stats
```

Commands include `add`, `list`, `get`, `stats`, `pause`, `resume`, `retry`, `cancel`, `remove`, `speed`, `priority`, `files`, `file`, `stream`, `link`, `pause-all`, `resume-all`, `clear-completed`, `ping` and `version`. IDs may be full UUIDs or unique prefixes. Speed limits accept bytes per second or binary `K`/`M`/`G` suffixes such as `512K` and `1.5M`. `files` lists selective torrent-file progress and `file <ID> <INDEX> on|off` changes inclusion through the same API as the desktop torrent detail pane. Numeric batch URL patterns such as `file[001-100].zip` expand exactly as they do in the desktop paste/add flow. Use `--json` for machine-readable output and `--port` or `SWIFTLOAD_PORT` when the app uses a non-default API port. On macOS the tool is inside `SwiftLoad-CrossPlatform.app/Contents/MacOS/swiftloadctl`; on Linux and Windows it is beside the main executable. Run `swiftloadctl help` for the exact command reference.

## Keyboard shortcuts

macOS uses `Cmd`; Windows/Linux use `Ctrl`.

| Shortcut | Action |
| --- | --- |
| `Cmd/Ctrl+V` | Paste URL/text and add download(s) |
| `Cmd/Ctrl+T` | Choose a `.torrent` file |
| `Cmd/Ctrl+Shift+W` | Copy the website URL in the input |
| `Cmd/Ctrl+L` | Replace selected download URL from the top input |
| `Cmd/Ctrl+Shift+C` | Copy selected download URL |
| `Cmd/Ctrl+N` | Focus URL input |
| `Cmd/Ctrl+F` | Focus search |
| `Cmd/Ctrl+,` | Toggle settings |
| `Enter` in URL input | Add download |
| `Space` / `Cmd/Ctrl+P` | Pause/resume selected transfer |
| `Cmd/Ctrl+A` | Select all visible transfers |
| `Cmd/Ctrl+Alt+X` | Cancel selected transfer(s) |
| `Cmd/Ctrl+Shift+P` or `Cmd/Ctrl+Alt+P` | Pause all active transfers |
| `Cmd/Ctrl+Shift+R` or `Cmd/Ctrl+Alt+R` | Resume all paused/failed transfers |
| `↑` / `↓` | Move selection |
| `Shift+↑` / `Shift+↓` | Extend selection range |
| `Esc` | Clear selection, then search |
| `Cmd/Ctrl+Alt+↑` / `↓` | Raise/lower queue priority |
| `Cmd/Ctrl+R` | Retry selected transfer |
| `Cmd/Ctrl+O` | Open selected file |
| `Cmd/Ctrl+Shift+O` | Reveal selected file |
| `Cmd/Ctrl+Backspace` | Remove selected transfer |
| `Cmd/Ctrl+Shift+Backspace` | Clear completed transfers |
| `Cmd/Ctrl+Shift+D` | Toggle light/dark monochrome theme |
| `Cmd/Ctrl+Q` / `Alt+F4` | Quit |

## Architecture

- `crates/core`: portable download engine, persistence, queueing, checksum validation, website copying, external-process engines and local API
- `crates/app`: GPUI desktop shell, keyboard handling and monochrome interface
- `../Resources/WebTorrentBridge`: shared WebTorrent helper used by both clients

State is stored in the platform data directory under `SwiftLoad/downloads.json`. Native segmented downloads use hidden `.swiftload-<uuid>` part directories and merge them only after every segment is complete.

## Current differences from the primary Swift client

The cross-platform client now covers the main downloader workflows, torrent/video engines, browser API, embedded media preview, multi-select, drag reorder, native menus/context menus and a tray/menu-bar controller. Remaining platform differences are intentionally explicit:

- previews are WebView/image/text based rather than full macOS QuickLook coverage for every document type
- media codec support depends on the platform WebView engine and installed codecs; for example some AV1 WebM files may not play in macOS WebKit, and Linux distributions without the relevant GStreamer codecs may not play H.264 MP4 even though the file downloads correctly
- tray/menu-bar behavior depends on the desktop shell; Linux desktops need a StatusNotifier/KSNI-compatible panel, and Linux native application menus may be absent even though every keyboard shortcut remains available
- embedded PDF preview depends on WebView PDF support; when unavailable the PDF still downloads correctly and can be opened in a system viewer
- browser link drag-and-drop depends on what the operating system exposes; `.torrent` files and text/URL-list files are supported directly
- the website copier is static and does not execute JavaScript

These differences are documented rather than hidden; the Swift app remains the reference implementation.
