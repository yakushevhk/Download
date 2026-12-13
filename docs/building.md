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
- `dist/SwiftLoad-0.4.0.dmg` (name changes with `MARKETING_VERSION`)

The packaging script performs an ad-hoc release build, signs the embedded framework and native WebTorrent modules separately, creates a zip and then builds a branded DMG.

## Project generation

`SwiftLoad.xcodeproj` is generated from `project.yml` and also committed for convenient browsing/opening. After changing target structure or build settings, run:

```sh
xcodegen generate
```

Do not hand-edit the generated project as the primary source of truth unless there is no XcodeGen equivalent.

## Architecture notes

- macOS deployment target: 14.0.
- The current prebuilt artifact produced on the maintainer machine is `arm64`.
- Xcode project settings contain the standard `arm64 x86_64` architecture list. Intel users should build locally and verify the produced binary architecture with:

```sh
lipo -info dist/SwiftLoad.app/Contents/MacOS/SwiftLoad
```

## WebTorrent bridge packaging

`Resources/WebTorrentBridge/webtorrent-node_modules.tar.gz` is a vendored dependency archive. During the app build, Xcode copies `helper.mjs` and `package.json` into the app bundle and extracts the archive if `node_modules` is absent.

To refresh WebTorrent dependencies deliberately:

```sh
cd Resources/WebTorrentBridge
npm install
tar -czf webtorrent-node_modules.tar.gz node_modules
```

Review the lockfile diff before committing such an update.

## Code signing and notarization

The repository build is intentionally local/ad-hoc. For distribution outside GitHub releases, use your own signing identity and notarization workflow. Do not commit certificates, provisioning profiles or notarization credentials.

## Cleaning

```sh
rm -rf build dist ~/Library/Developer/Xcode/DerivedData/SwiftLoad-*
```
