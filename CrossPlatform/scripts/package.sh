#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
cargo build --release -p swiftload-crossplatform
mkdir -p dist
case "$(uname -s)" in
  Darwin)
    app="dist/SwiftLoad-CrossPlatform.app"
    rm -rf "$app"
    mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
    cp target/release/swiftload-crossplatform "$app/Contents/MacOS/swiftload-crossplatform"
    cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>swiftload-crossplatform</string>
<key>CFBundleIdentifier</key><string>com.yakushevhk.swiftload.crossplatform</string>
<key>CFBundleName</key><string>SwiftLoad</string>
<key>CFBundleDisplayName</key><string>SwiftLoad CrossPlatform</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
    if [ -f ../Resources/Branding/SwiftLoadIcon.png ] && command -v iconutil >/dev/null 2>&1; then
      iconset="dist/AppIcon.iconset"
      rm -rf "$iconset"
      mkdir -p "$iconset"
      for size in 16 32 128 256 512; do
        sips -z "$size" "$size" ../Resources/Branding/SwiftLoadIcon.png --out "$iconset/icon_${size}x${size}.png" >/dev/null
        double=$((size * 2))
        sips -z "$double" "$double" ../Resources/Branding/SwiftLoadIcon.png --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
      done
      iconutil -c icns "$iconset" -o "$app/Contents/Resources/AppIcon.icns" 2>/dev/null || true
      rm -rf "$iconset"
    fi
    if [ -d ../Resources/WebTorrentBridge ]; then
      cp -R ../Resources/WebTorrentBridge "$app/Contents/Resources/"
      rm -f "$app/Contents/Resources/WebTorrentBridge/webtorrent-node_modules.tar.gz"
      find "$app/Contents/Resources/WebTorrentBridge/node_modules" \( -name '*.node' -o -name '*.dylib' \) -type f -exec codesign --force --sign - {} \; 2>/dev/null || true
    fi
    codesign --force --deep --sign - "$app" >/dev/null 2>&1 || true
    (cd dist && zip -qry SwiftLoad-CrossPlatform-macOS.zip SwiftLoad-CrossPlatform.app)
    shasum -a256 dist/SwiftLoad-CrossPlatform-macOS.zip
    ;;
  Linux)
    stage="dist/SwiftLoad-CrossPlatform-linux"
    rm -rf "$stage"
    mkdir -p "$stage/Resources"
    cp target/release/swiftload-crossplatform "$stage/"
    [ ! -d ../Resources/WebTorrentBridge ] || cp -R ../Resources/WebTorrentBridge "$stage/Resources/"
    [ ! -f "$stage/Resources/WebTorrentBridge/webtorrent-node_modules.tar.gz" ] || rm -f "$stage/Resources/WebTorrentBridge/webtorrent-node_modules.tar.gz"
    tar -C dist -czf dist/SwiftLoad-CrossPlatform-linux.tar.gz SwiftLoad-CrossPlatform-linux
    sha256sum dist/SwiftLoad-CrossPlatform-linux.tar.gz
    ;;
  MINGW*|MSYS*|CYGWIN*)
    stage="dist/SwiftLoad-CrossPlatform-windows"
    rm -rf "$stage"
    mkdir -p "$stage/Resources"
    cp target/release/swiftload-crossplatform.exe "$stage/" 2>/dev/null || cp target/release/swiftload-crossplatform "$stage/"
    [ ! -d ../Resources/WebTorrentBridge ] || cp -R ../Resources/WebTorrentBridge "$stage/Resources/"
    [ ! -f "$stage/Resources/WebTorrentBridge/webtorrent-node_modules.tar.gz" ] || rm -f "$stage/Resources/WebTorrentBridge/webtorrent-node_modules.tar.gz"
    if command -v zip >/dev/null 2>&1; then
      (cd dist && zip -qr SwiftLoad-CrossPlatform-windows.zip SwiftLoad-CrossPlatform-windows)
    else
      (cd dist && python3 -m zipfile -c SwiftLoad-CrossPlatform-windows.zip SwiftLoad-CrossPlatform-windows) 2>/dev/null || (cd dist && python -m zipfile -c SwiftLoad-CrossPlatform-windows.zip SwiftLoad-CrossPlatform-windows)
    fi
    if command -v shasum >/dev/null 2>&1; then
      shasum -a256 dist/SwiftLoad-CrossPlatform-windows.zip
    else
      sha256sum dist/SwiftLoad-CrossPlatform-windows.zip
    fi
    ;;
esac
