#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."
xcodegen generate
rm -rf dist
mkdir -p dist
xcodebuild -project SwiftLoad.xcodeproj -scheme SwiftLoad -configuration Release -derivedDataPath build/release build CODE_SIGNING_ALLOWED=NO
cp -R build/release/Build/Products/Release/SwiftLoad.app dist/SwiftLoad.app
cd dist
zip -qry SwiftLoad-macOS.zip SwiftLoad.app
echo "dist/SwiftLoad-macOS.zip"
