#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."

APP="dist/SwiftLoad.app"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$APP/Contents/Info.plist" 2>/dev/null || echo 0.4.1)"
DMG="dist/SwiftLoad-${VERSION}.dmg"
RW_DMG="dist/SwiftLoad-${VERSION}-rw.dmg"
VOLUME="/Volumes/SwiftLoad"
BACKGROUND="Resources/Branding/dmg-background.png"
ICONSET_DIR="$(mktemp -d /tmp/swiftload-iconset.XXXXXX)/SwiftLoad.iconset"
MOUNTED=0

cleanup() {
  if [ "$MOUNTED" = "1" ]; then
    hdiutil detach "$VOLUME" -quiet 2>/dev/null || hdiutil detach "$VOLUME" -force -quiet 2>/dev/null || true
  fi
  rm -rf "$(dirname "$ICONSET_DIR")"
}
trap cleanup EXIT

[ -d "$APP" ] || { echo "missing $APP; run scripts/package.sh first" >&2; exit 1; }
[ -f "$BACKGROUND" ] || { echo "missing $BACKGROUND" >&2; exit 1; }

mkdir -p "$ICONSET_DIR"
cp Sources/SwiftLoad/Assets.xcassets/AppIcon.appiconset/icon_16_1x.png "$ICONSET_DIR/icon_16x16.png"
cp Sources/SwiftLoad/Assets.xcassets/AppIcon.appiconset/icon_16_2x.png "$ICONSET_DIR/icon_16x16@2x.png"
cp Sources/SwiftLoad/Assets.xcassets/AppIcon.appiconset/icon_32_1x.png "$ICONSET_DIR/icon_32x32.png"
cp Sources/SwiftLoad/Assets.xcassets/AppIcon.appiconset/icon_32_2x.png "$ICONSET_DIR/icon_32x32@2x.png"
cp Sources/SwiftLoad/Assets.xcassets/AppIcon.appiconset/icon_128_1x.png "$ICONSET_DIR/icon_128x128.png"
cp Sources/SwiftLoad/Assets.xcassets/AppIcon.appiconset/icon_128_2x.png "$ICONSET_DIR/icon_128x128@2x.png"
cp Sources/SwiftLoad/Assets.xcassets/AppIcon.appiconset/icon_256_1x.png "$ICONSET_DIR/icon_256x256.png"
cp Sources/SwiftLoad/Assets.xcassets/AppIcon.appiconset/icon_256_2x.png "$ICONSET_DIR/icon_256x256@2x.png"
cp Sources/SwiftLoad/Assets.xcassets/AppIcon.appiconset/icon_512_1x.png "$ICONSET_DIR/icon_512x512.png"
cp Sources/SwiftLoad/Assets.xcassets/AppIcon.appiconset/icon_512_2x.png "$ICONSET_DIR/icon_512x512@2x.png"
iconutil -c icns "$ICONSET_DIR" -o /tmp/swiftload-volume.icns

rm -f "$DMG" "$RW_DMG"
hdiutil create -size 140m -fs HFS+ -type UDIF -volname "SwiftLoad" "$RW_DMG" >/dev/null
hdiutil detach "$VOLUME" -quiet 2>/dev/null || true
ATTACHED=0
for attempt in 1 2 3 4 5; do
  if hdiutil attach "$RW_DMG" -mountpoint "$VOLUME" -nobrowse -quiet; then
    ATTACHED=1
    break
  fi
  sleep 1
done
if [ "$ATTACHED" != "1" ]; then
  echo "failed to attach temporary DMG after 5 attempts" >&2
  exit 1
fi
MOUNTED=1

cp -R "$APP" "$VOLUME/SwiftLoad.app"
ln -s /Applications "$VOLUME/Applications"
mkdir -p "$VOLUME/.background"
cp "$BACKGROUND" "$VOLUME/.background/background.png"
cp /tmp/swiftload-volume.icns "$VOLUME/.VolumeIcon.icns"
SetFile -a C "$VOLUME" 2>/dev/null || true
sync

LAYOUT_SCRIPT="$(mktemp /tmp/swiftload-dmg-layout.XXXXXX.applescript)"
cat > "$LAYOUT_SCRIPT" <<'APPLESCRIPT'
tell application "Finder"
  tell disk "SwiftLoad"
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set bounds of container window to {200, 120, 1000, 620}
    set viewOptions to icon view options of container window
    set arrangement of viewOptions to not arranged
    set icon size of viewOptions to 128
    set background picture of viewOptions to file ".background:background.png"
    set position of item "SwiftLoad.app" of container window to {150, 250}
    set position of item "Applications" of container window to {650, 250}
    close
    open
    update without registering applications
  end tell
end tell
APPLESCRIPT
osascript "$LAYOUT_SCRIPT" >/dev/null 2>&1 &
LAYOUT_PID=$!
LAYOUT_RUNNING=1
for attempt in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
  LAYOUT_STAT="$(ps -o stat= -p "$LAYOUT_PID" 2>/dev/null | tr -d '[:space:]')"
  if [ -z "$LAYOUT_STAT" ] || [[ "$LAYOUT_STAT" == Z* ]]; then
    LAYOUT_RUNNING=0
    break
  fi
  sleep 1
done
if [ "$LAYOUT_RUNNING" = "1" ]; then
  kill "$LAYOUT_PID" 2>/dev/null || true
  wait "$LAYOUT_PID" 2>/dev/null || true
  echo "warning: Finder timed out while saving DMG window layout" >&2
elif ! wait "$LAYOUT_PID"; then
  echo "warning: Finder did not save DMG window layout" >&2
fi
rm -f "$LAYOUT_SCRIPT"
sync

DETACHED=0
for attempt in 1 2 3 4 5; do
  if hdiutil detach "$VOLUME" -quiet; then
    DETACHED=1
    break
  fi
  sleep 1
done
if [ "$DETACHED" != "1" ]; then
  echo "failed to detach temporary DMG after 5 attempts" >&2
  exit 1
fi
MOUNTED=0
hdiutil convert "$RW_DMG" -format UDZO -imagekey zlib-level=9 -o "$DMG" >/dev/null
rm -f "$RW_DMG"
hdiutil verify "$DMG" >/dev/null
echo "$DMG"
