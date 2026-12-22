# Installation

This page covers the primary native macOS app. For Windows, Linux or the alternative Rust/GPUI macOS client, use the [cross-platform package instructions](../CrossPlatform/README.md#installrun-the-portable-packages).

## Requirements

- macOS 14 or newer on Apple Silicon or Intel.
- Optional: Node.js 22 or newer, `aria2`, `yt-dlp` and `ffmpeg` for torrent/video features.

## Install from DMG

1. Open the [SwiftLoad 0.7.6 release](https://github.com/yakushevhk/Download/releases/tag/v0.7.6).
2. Download `SwiftLoad-0.7.6.dmg`.
3. Open the image and drag `SwiftLoad.app` to `Applications`.
4. Eject the image.
5. On first launch, right-click `SwiftLoad.app` and choose **Open**.

![DMG installer](screenshots/dmg-installer.png)

The release is ad-hoc signed and not notarized. macOS may show a Gatekeeper warning because the developer certificate is not part of the Apple Developer Program. Use the right-click **Open** flow only if you trust the release source; alternatively build the application yourself from this repository.

### Verify the download

Download `SwiftLoad-0.7.6-SHA256SUMS.txt` from the same release and place it beside the DMG. To verify only the DMG, run:

```sh
grep -F 'SwiftLoad-0.7.6.dmg' SwiftLoad-0.7.6-SHA256SUMS.txt | shasum -a 256 -c -
```

If you also downloaded `SwiftLoad-macOS.zip`, place all three files in one directory and run `shasum -a 256 -c SwiftLoad-0.7.6-SHA256SUMS.txt`. Only install artifacts whose hashes match.

## Optional dependencies

```sh
brew install node aria2 yt-dlp ffmpeg
```

| Tool | Used for | Required? |
| --- | --- | --- |
| Node.js 22+ | Embedded WebTorrent bridge and cinema streaming | Only for full cinema mode |
| `aria2c` | Fallback torrent engine | Optional |
| `yt-dlp` | YouTube, Vimeo, TikTok, VK, Reddit, Bilibili, SoundCloud and 100+ routed video/audio sites; see [video-downloads.md](video-downloads.md) | Optional |
| `ffmpeg` | Merging/transcoding media downloaded through `yt-dlp` | Optional |

Native HTTP/HTTPS segmented downloads do not require these tools.

If Node.js 22 or newer is missing, torrent downloads can still use the fallback engine, but true piece-prioritized cinema streaming is unavailable. The WebTorrent npm dependencies are already bundled inside the app, so no `npm install` is required.

## First launch checklist

- Allow local-network access if macOS asks; WebTorrent and the localhost API need it.
- Open **Settings → Integrations** and confirm the local API port if you plan to use the browser extension.
- Install external tools from Homebrew or use the installation helpers in settings.
- For cinema mode, keep enough bandwidth headroom above the video bitrate. The player displays a hint when the configured limit is too tight.

## Updating

Replace `SwiftLoad.app` in `Applications` with the newer version. Download state is stored in Application Support and is intended to survive application updates.

## Uninstalling

1. Quit SwiftLoad from the menu bar or main window.
2. Move `/Applications/SwiftLoad.app` to Trash.
3. Optionally remove user state and downloaded torrent metadata:

```sh
rm -rf "$HOME/Library/Application Support/SwiftLoad"
```

Downloaded files in `Downloads` or custom category folders are not removed automatically.
