#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."
xcodegen generate
xcodebuild -project SwiftLoad.xcodeproj -scheme SwiftLoad -configuration Debug build CODE_SIGNING_ALLOWED=NO
echo "Built: $HOME/Library/Developer/Xcode/DerivedData/SwiftLoad-*/Build/Products/Debug/SwiftLoad.app"
