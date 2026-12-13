#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."
xcodegen generate
if command -v node >/dev/null 2>&1; then
  node --check BrowserExtension/background.js
  node --check BrowserExtension/popup.js
else
  echo "warning: node not found; browser extension syntax check skipped" >&2
fi
python3 -m json.tool BrowserExtension/manifest.json >/dev/null
xcodebuild test -project SwiftLoad.xcodeproj -scheme SwiftLoad -configuration Debug CODE_SIGNING_ALLOWED=NO
