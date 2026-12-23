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

hash_file() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  else
    shasum -a 256 "$1" | awk '{print $1}'
  fi
}

expected_node_datachannel_hash() {
  case "$1" in
    darwin-arm64) echo "1d4f814bede82a5412b19e8973e44eb484d504acc52f17796e90add75dc9ac80" ;;
    darwin-x64) echo "d38ddb63ab5ffa397be6830e050484ee9338055e732909db4c077ce08bb29495" ;;
    linux-arm64) echo "18ffa3e08a07578c9fea053cd32350a69506f2bfa615c077c6e5ad5843df27a3" ;;
    linux-x64) echo "1da298b65c65c2d47109708af662ee2a3b92cf1f34881da6455619e14729e7b4" ;;
    win32-arm64) echo "c8ce3ad67f7be2eb2a1a0c749b8bf26e39106f2f5062ecdcf628e1d1eb7ac39e" ;;
    win32-x64) echo "9c994ed1262f12313694d34f18a4b8e291b21790360d603a78cd23a4f5539b25" ;;
    *) return 1 ;;
  esac
}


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
    binary="$NDC_DIR/build/Release/node_datachannel.node"
    expected_hash="$(expected_node_datachannel_hash "$target")"
    actual_hash="$(hash_file "$binary")"
    if [ "$actual_hash" != "$expected_hash" ]; then
      echo "node-datachannel $target prebuild hash mismatch: expected $expected_hash, got $actual_hash" >&2
      exit 1
    fi
    mkdir -p "$NDC_DIR/prebuilds/$target"
    cp "$binary" "$NDC_DIR/prebuilds/$target/node_datachannel.node"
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

# Keep the macOS accelerator prebuilds shipped by npm because the primary
# Swift client can use them. Strip mobile/Linux/Windows accelerator binaries:
# node-datachannel is curated separately above, while these packages are
# optional performance paths with JavaScript fallbacks. Keeping them out of
# the archive reduces binary review surface and matches the published layout.
for package in bare-buffer bare-fs bare-path bare-url fs-native-extensions bufferutil utf-8-validate; do
  prebuilds="$STAGE/node_modules/$package/prebuilds"
  if [ -d "$prebuilds" ]; then
    find "$prebuilds" -type f ! -path '*/darwin-arm64/*' ! -path '*/darwin-x64/*' -delete
  fi
done

if [ -d "$UTP_DIR/prebuilds" ]; then
  host_prebuild=""
  if [ -n "${host_platform:-}" ] && [ -n "${host_arch:-}" ]; then
    host_prebuild="$UTP_DIR/prebuilds/$host_platform-$host_arch"
  fi
  find "$UTP_DIR/prebuilds" -type f | while read -r binary; do
    case "$binary" in
      */darwin-arm64/*|*/darwin-x64/*) ;;
      *) [ "$binary" = "$host_prebuild/node.napi.node" ] || rm -f "$binary" ;;
    esac
  done
fi

rm -rf "$STAGE/node_modules/.bin"
(
  cd "$STAGE"
  COPYFILE_DISABLE=1 tar -cf - node_modules | gzip -n > "$REPO_ROOT/$BRIDGE_DIR/webtorrent-node_modules.tar.gz"
)

echo "$BRIDGE_DIR/webtorrent-node_modules.tar.gz"
