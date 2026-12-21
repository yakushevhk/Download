#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."
xcodegen generate
rm -rf dist
mkdir -p dist
xcodebuild -project SwiftLoad.xcodeproj -scheme SwiftLoad -configuration Release -destination 'generic/platform=macOS' -derivedDataPath build/release build
cp -R build/release/Build/Products/Release/SwiftLoad.app dist/SwiftLoad.app
cp LICENSE dist/SwiftLoad.app/Contents/Resources/LICENSE
cp THIRD_PARTY_NOTICES.md dist/SwiftLoad.app/Contents/Resources/THIRD_PARTY_NOTICES.md
find dist/SwiftLoad.app/Contents/Resources/WebTorrentBridge/node_modules \( -name '*.node' -o -name '*.dylib' \) -type f | while read -r plugin; do
  if file "$plugin" | grep -q 'Mach-O'; then
    codesign --force --sign - --identifier=com.yakushev.swiftload.webtorrent "$plugin"
  fi
done
codesign --force --sign - --identifier=com.yakushev.swiftload.core dist/SwiftLoad.app/Contents/Frameworks/SwiftLoadCore.framework
codesign --force --sign - --identifier=com.yakushev.swiftload dist/SwiftLoad.app
cd dist
zip -qry SwiftLoad-macOS.zip SwiftLoad.app
echo "dist/SwiftLoad-macOS.zip"
cd ..
./scripts/package_dmg.sh
VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' dist/SwiftLoad.app/Contents/Info.plist)"
(
  cd dist
  shasum -a 256 "SwiftLoad-${VERSION}.dmg" SwiftLoad-macOS.zip > "SwiftLoad-${VERSION}-SHA256SUMS.txt"
)
echo "dist/SwiftLoad-${VERSION}-SHA256SUMS.txt"
