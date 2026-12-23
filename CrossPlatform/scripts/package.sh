#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p dist
version="$(sed -n 's/^version = "\(.*\)"/\1/p' crates/app/Cargo.toml | head -1)"
if [ -z "$version" ]; then
  echo "Unable to read swiftload-crossplatform version" >&2
  exit 1
fi

copy_webtorrent_bridge() {
  destination="$1"
  [ -d ../Resources/WebTorrentBridge ] || return 0
  cp -R ../Resources/WebTorrentBridge "$destination"
  bridge="$destination/WebTorrentBridge"
  archive="$bridge/webtorrent-node_modules.tar.gz"
  if [ -f "$archive" ]; then
    rm -rf "$bridge/node_modules"
    tar -xzf "$archive" -C "$bridge"
  fi
  rm -f "$archive"
}

case "$(uname -s)" in
  Darwin)
    binary="target/release/swiftload-crossplatform"
    cli_binary="target/release/swiftloadctl"
    installed_targets="$(rustup target list --installed 2>/dev/null || true)"
    if printf '%s\n' "$installed_targets" | grep -qx 'aarch64-apple-darwin' && printf '%s\n' "$installed_targets" | grep -qx 'x86_64-apple-darwin' && command -v lipo >/dev/null 2>&1; then
      cargo build --release -p swiftload-crossplatform --target aarch64-apple-darwin
      cargo build --release -p swiftload-crossplatform --target x86_64-apple-darwin
      lipo -create \
        target/aarch64-apple-darwin/release/swiftload-crossplatform \
        target/x86_64-apple-darwin/release/swiftload-crossplatform \
        -output target/swiftload-crossplatform-universal
      lipo -create \
        target/aarch64-apple-darwin/release/swiftloadctl \
        target/x86_64-apple-darwin/release/swiftloadctl \
        -output target/swiftloadctl-universal
      binary="target/swiftload-crossplatform-universal"
      cli_binary="target/swiftloadctl-universal"
    else
      cargo build --release -p swiftload-crossplatform
    fi
    app="dist/SwiftLoad-CrossPlatform.app"
    rm -rf "$app"
    mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
    cp "$binary" "$app/Contents/MacOS/swiftload-crossplatform"
    cp "$cli_binary" "$app/Contents/MacOS/swiftloadctl"
    cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>swiftload-crossplatform</string>
<key>CFBundleIdentifier</key><string>com.yakushevhk.swiftload.crossplatform</string>
<key>CFBundleName</key><string>SwiftLoad</string>
<key>CFBundleDisplayName</key><string>SwiftLoad CrossPlatform</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>${version}</string>
<key>CFBundleVersion</key><string>${version}</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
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
    copy_webtorrent_bridge "$app/Contents/Resources"
    if [ -d "$app/Contents/Resources/WebTorrentBridge/node_modules" ]; then
      find "$app/Contents/Resources/WebTorrentBridge/node_modules" \( -name '*.node' -o -name '*.dylib' \) -type f 2>/dev/null | while read -r plugin; do
        if file "$plugin" | grep -q 'Mach-O'; then
          codesign --force --sign - "$plugin" 2>/dev/null || true
        fi
      done
    fi
    cp ../LICENSE "$app/Contents/Resources/LICENSE" 2>/dev/null || true
    cp ../THIRD_PARTY_NOTICES.md "$app/Contents/Resources/THIRD_PARTY_NOTICES.md" 2>/dev/null || true
    cp THIRD_PARTY_NOTICES.html "$app/Contents/Resources/THIRD_PARTY_NOTICES.html" 2>/dev/null || true
    codesign --force --deep --sign - "$app" >/dev/null 2>&1 || true
    rm -f dist/SwiftLoad-CrossPlatform-macOS.zip
    (cd dist && zip -qry SwiftLoad-CrossPlatform-macOS.zip SwiftLoad-CrossPlatform.app)
    (cd dist && shasum -a256 SwiftLoad-CrossPlatform-macOS.zip | tee SwiftLoad-CrossPlatform-macOS.zip.sha256)
    ;;
  Linux)
    cargo build --release -p swiftload-crossplatform
    stage="dist/SwiftLoad-CrossPlatform-linux"
    rm -rf "$stage"
    mkdir -p "$stage/Resources"
    cp target/release/swiftload-crossplatform "$stage/"
    cp target/release/swiftloadctl "$stage/"
    copy_webtorrent_bridge "$stage/Resources"
    cp ../LICENSE "$stage/LICENSE" 2>/dev/null || true
    cp ../THIRD_PARTY_NOTICES.md "$stage/THIRD_PARTY_NOTICES.md" 2>/dev/null || true
    cp THIRD_PARTY_NOTICES.html "$stage/THIRD_PARTY_NOTICES.html" 2>/dev/null || true
    rm -f dist/SwiftLoad-CrossPlatform-linux.tar.gz
    tar -C dist -czf dist/SwiftLoad-CrossPlatform-linux.tar.gz SwiftLoad-CrossPlatform-linux
    (cd dist && sha256sum SwiftLoad-CrossPlatform-linux.tar.gz | tee SwiftLoad-CrossPlatform-linux.tar.gz.sha256)
    ;;
  MINGW*|MSYS*|CYGWIN*)
    cargo build --release -p swiftload-crossplatform
    stage="dist/SwiftLoad-CrossPlatform-windows"
    rm -rf "$stage"
    mkdir -p "$stage/Resources"
    cp target/release/swiftload-crossplatform.exe "$stage/" 2>/dev/null || cp target/release/swiftload-crossplatform "$stage/"
    cp target/release/swiftloadctl.exe "$stage/" 2>/dev/null || cp target/release/swiftloadctl "$stage/"
    copy_webtorrent_bridge "$stage/Resources"
    cp ../LICENSE "$stage/LICENSE" 2>/dev/null || true
    cp ../THIRD_PARTY_NOTICES.md "$stage/THIRD_PARTY_NOTICES.md" 2>/dev/null || true
    cp THIRD_PARTY_NOTICES.html "$stage/THIRD_PARTY_NOTICES.html" 2>/dev/null || true
    rm -f dist/SwiftLoad-CrossPlatform-windows.zip
    if command -v zip >/dev/null 2>&1; then
      (cd dist && zip -qr SwiftLoad-CrossPlatform-windows.zip SwiftLoad-CrossPlatform-windows)
    else
      (cd dist && python3 -m zipfile -c SwiftLoad-CrossPlatform-windows.zip SwiftLoad-CrossPlatform-windows) 2>/dev/null || (cd dist && python -m zipfile -c SwiftLoad-CrossPlatform-windows.zip SwiftLoad-CrossPlatform-windows)
    fi
    if command -v shasum >/dev/null 2>&1; then
      (cd dist && shasum -a256 SwiftLoad-CrossPlatform-windows.zip | tee SwiftLoad-CrossPlatform-windows.zip.sha256)
    else
      (cd dist && sha256sum SwiftLoad-CrossPlatform-windows.zip | tee SwiftLoad-CrossPlatform-windows.zip.sha256)
    fi
    ;;
esac
