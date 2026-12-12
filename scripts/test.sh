#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."
xcodegen generate
xcodebuild test -project SwiftLoad.xcodeproj -scheme SwiftLoad -configuration Debug CODE_SIGNING_ALLOWED=NO
