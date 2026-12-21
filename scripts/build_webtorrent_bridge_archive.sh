#!/usr/bin/env bash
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

NDC_DIR="$STAGE/node_modules/node-datachannel"
if [ -d "$NDC_DIR" ]; then
  mkdir -p "$NDC_DIR/prebuilds"
  for target in linux-x64 linux-arm64 darwin-x64 darwin-arm64 win32-x64 win32-arm64; do
    platform="${target%-*}"
    arch="${target#*-}"
    rm -rf "$NDC_DIR/build"
    (
      cd "$NDC_DIR"
      npx prebuild-install -r napi --arch="$arch" --platform="$platform" >/dev/null
    )
    mkdir -p "$NDC_DIR/prebuilds/$target"
    cp "$NDC_DIR/build/Release/node_datachannel.node" "$NDC_DIR/prebuilds/$target/node_datachannel.node"
  done
  rm -rf "$NDC_DIR/build"

  python3 - "$NDC_DIR" <<'PY'
from pathlib import Path
import sys
root = Path(sys.argv[1])
old = 'require("../../../build/Release/node_datachannel.node")'
new = 'require(`../../../prebuilds/${process.platform}-${process.arch}/node_datachannel.node`)'
for relative in ("dist/esm/lib/node-datachannel.mjs", "dist/cjs/lib/node-datachannel.cjs"):
    path = root / relative
    text = path.read_text()
    if old not in text:
        raise SystemExit(f"missing node-datachannel loader in {path}")
    path.write_text(text.replace(old, new))
PY
fi

UTP_DIR="$STAGE/node_modules/utp-native"
if [ -d "$UTP_DIR" ]; then
  host_platform=""
  host_arch=""
  case "$(uname -s)" in
    Darwin) host_platform="darwin" ;;
    Linux) host_platform="linux" ;;
    MINGW*|MSYS*|CYGWIN*) host_platform="win32" ;;
  esac
  case "$(uname -m)" in
    x86_64|amd64) host_arch="x64" ;;
    arm64|aarch64) host_arch="arm64" ;;
  esac
  if [ -n "$host_platform" ] && [ -n "$host_arch" ]; then
    if (cd "$STAGE" && npm rebuild utp-native --build-from-source >/dev/null 2>&1); then
      mkdir -p "$UTP_DIR/prebuilds/$host_platform-$host_arch"
      cp "$UTP_DIR/build/Release/utp_native.node" "$UTP_DIR/prebuilds/$host_platform-$host_arch/node.napi.node"
    fi
    rm -rf "$UTP_DIR/build"
  fi
fi

rm -rf "$STAGE/node_modules/.bin"
(
  cd "$STAGE"
  COPYFILE_DISABLE=1 tar -cf - node_modules | gzip -n > "$REPO_ROOT/$BRIDGE_DIR/webtorrent-node_modules.tar.gz"
)

echo "$BRIDGE_DIR/webtorrent-node_modules.tar.gz"
