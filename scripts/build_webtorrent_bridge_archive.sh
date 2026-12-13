#!/bin/zsh
set -euo pipefail

cd "$(dirname "$0")/.."
REPO_ROOT="$PWD"
BRIDGE_DIR="Resources/WebTorrentBridge"
STAGE="$(mktemp -d /tmp/swiftload-webtorrent.XXXXXX)"
trap 'rm -rf "$STAGE"' EXIT

cp "$BRIDGE_DIR/package.json" "$BRIDGE_DIR/package-lock.json" "$STAGE/"
(
  cd "$STAGE"
  npm ci >/dev/null
)

find "$STAGE/node_modules" -path '*/prebuilds/*' -type f | while read -r file; do
  case "$file" in
    */prebuilds/darwin-arm64/*|*/prebuilds/darwin-x64/*) ;;
    *) rm -f "$file" ;;
  esac
done

NDC_DIR="$STAGE/node_modules/node-datachannel"
if [ -d "$NDC_DIR" ]; then
  rm -rf "$NDC_DIR/build"
  (
    cd "$NDC_DIR"
    npx prebuild-install -r napi --arch=arm64 --platform=darwin >/dev/null
  )
  mkdir -p "$STAGE/ndc-arm64"
  mv "$NDC_DIR/build/Release/node_datachannel.node" "$STAGE/ndc-arm64/node_datachannel.node"

  rm -rf "$NDC_DIR/build"
  (
    cd "$NDC_DIR"
    npx prebuild-install -r napi --arch=x64 --platform=darwin >/dev/null
  )
  mkdir -p "$NDC_DIR/build/Release"
  mv "$NDC_DIR/build/Release/node_datachannel.node" "$STAGE/node_datachannel-x64.node"
  lipo -create \
    "$STAGE/ndc-arm64/node_datachannel.node" \
    "$STAGE/node_datachannel-x64.node" \
    -output "$NDC_DIR/build/Release/node_datachannel.node"
fi

(
  cd "$STAGE"
  COPYFILE_DISABLE=1 tar -cf - node_modules | gzip -n > "$REPO_ROOT/$BRIDGE_DIR/webtorrent-node_modules.tar.gz"
)

echo "$BRIDGE_DIR/webtorrent-node_modules.tar.gz"
