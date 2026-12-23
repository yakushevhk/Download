# Building SwiftLoad

## Prerequisites

- macOS with Xcode installed.
- Command Line Tools.
- [XcodeGen](https://github.com/yonaskolb/XcodeGen):

```sh
brew install xcodegen
```

Optional runtime tools:

```sh
brew install node aria2 yt-dlp ffmpeg
# Node.js 22 or newer is required for the WebTorrent bridge
```

## Debug build

```sh
git clone https://github.com/yakushevhk/Download.git
cd Download
./scripts/build.sh
```

The script regenerates `SwiftLoad.xcodeproj` from `project.yml` and builds the Debug scheme. Launch the result with:

```sh
open "$HOME/Library/Developer/Xcode/DerivedData/SwiftLoad-"*/Build/Products/Debug/SwiftLoad.app
```

## Release package

```sh
./scripts/package.sh
```

Outputs:

- `dist/SwiftLoad.app`
- `dist/SwiftLoad-macOS.zip`
- `dist/SwiftLoad-0.7.6.dmg` (name changes with `MARKETING_VERSION`)
- `dist/SwiftLoad-0.7.6-SHA256SUMS.txt`

The packaging script performs an ad-hoc release build, signs the embedded framework and native WebTorrent modules separately, creates a zip and then builds a branded DMG.

## Project generation

`SwiftLoad.xcodeproj` is generated from `project.yml` and also committed for convenient browsing/opening. After changing target structure or build settings, run:

```sh
xcodegen generate
```

Do not hand-edit the generated project as the primary source of truth unless there is no XcodeGen equivalent.

## Architecture notes

- macOS deployment target: 14.0.
- `scripts/package.sh` builds a universal release for `arm64` and `x86_64` by using the generic macOS destination.
- Verify the produced binary architectures with:

```sh
lipo -info dist/SwiftLoad.app/Contents/MacOS/SwiftLoad
```

## WebTorrent bridge packaging

`Resources/WebTorrentBridge/webtorrent-node_modules.tar.gz` is a vendored dependency archive. During the app build, Xcode copies `helper.mjs` and `package.json` into the app bundle and refreshes `node_modules` from that archive whenever any bridge input changes.

The archive contains `node-datachannel` prebuilds for Linux, macOS and Windows on `x64`/`arm64`; its loader selects the current platform at runtime. Optional `utp-native` acceleration uses whatever matching host prebuild is available, while ordinary TCP torrent peers do not depend on it.

To refresh WebTorrent dependencies deliberately, update `package.json`/`package-lock.json` first, then rebuild the vendored archive reproducibly:

```sh
./scripts/build_webtorrent_bridge_archive.sh
```

Review the lockfile and archive diff before committing such an update. The script verifies each downloaded `node-datachannel` prebuild against pinned SHA-256 hashes; a mismatch is a deliberate stop for audit/review, not an error to bypass. Optional accelerator prebuilds are deliberately pruned except for the macOS binaries used by the primary client plus any rebuilt host `utp-native` binary; do not "fix" their absence without reviewing the larger binary supply-chain surface.

## Code signing and notarization

The repository build is intentionally local/ad-hoc. For distribution outside GitHub releases, use your own signing identity and notarization workflow. Do not commit certificates, provisioning profiles or notarization credentials.

## Cleaning

```sh
rm -rf build dist ~/Library/Developer/Xcode/DerivedData/SwiftLoad-*
```
