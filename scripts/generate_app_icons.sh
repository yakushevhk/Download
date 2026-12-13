#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."

MASTER="Resources/Branding/SwiftLoadIcon.png"
APPICON="Sources/SwiftLoad/Assets.xcassets/AppIcon.appiconset"
[ -f "$MASTER" ] || { echo "missing $MASTER" >&2; exit 1; }

while read -r pixels filename; do
  sips -z "$pixels" "$pixels" "$MASTER" --out "$APPICON/$filename" >/dev/null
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
  sips -z "$size" "$size" "$MASTER" --out "BrowserExtension/icon${size}.png" >/dev/null
done

echo "icons regenerated"
