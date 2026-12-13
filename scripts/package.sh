#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."
xcodegen generate
rm -rf dist
mkdir -p dist
xcodebuild -project SwiftLoad.xcodeproj -scheme SwiftLoad -configuration Release -derivedDataPath build/release build
cp -R build/release/Build/Products/Release/SwiftLoad.app dist/SwiftLoad.app
codesign --force --sign - --identifier=com.yakushev.swiftload.core dist/SwiftLoad.app/Contents/Frameworks/SwiftLoadCore.framework
codesign --force --sign - --identifier=com.yakushev.swiftload dist/SwiftLoad.app
cd dist
zip -qry SwiftLoad-macOS.zip SwiftLoad.app
echo "dist/SwiftLoad-macOS.zip"
