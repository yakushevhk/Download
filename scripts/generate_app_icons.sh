#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

MASTER="Resources/Branding/SwiftLoadIcon.png"
APPICON="Sources/SwiftLoad/Assets.xcassets/AppIcon.appiconset"
[ -f "$MASTER" ] || { echo "missing $MASTER" >&2; exit 1; }

resize_icon() {
  local pixels="$1"
  local output="$2"
  if command -v sips >/dev/null 2>&1; then
    sips -z "$pixels" "$pixels" "$MASTER" --out "$output" >/dev/null
  elif command -v magick >/dev/null 2>&1; then
    magick "$MASTER" -resize "${pixels}x${pixels}" "$output"
  elif command -v convert >/dev/null 2>&1; then
    convert "$MASTER" -resize "${pixels}x${pixels}" "$output"
  else
    echo "install sips or ImageMagick to resize icons" >&2
    exit 1
  fi
}

while read -r pixels filename; do
  resize_icon "$pixels" "$APPICON/$filename"
done <<'EOF'
16 icon_16_1x.png
32 icon_16_2x.png
32 icon_32_1x.png
64 icon_32_2x.png
128 icon_128_1x.png
256 icon_128_2x.png
256 icon_256_1x.png
512 icon_256_2x.png
512 icon_512_1x.png
1024 icon_512_2x.png
EOF

for size in 16 32 48 128; do
  resize_icon "$size" "BrowserExtension/icon${size}.png"
done

echo "icons regenerated"
