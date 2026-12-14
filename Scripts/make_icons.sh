#!/bin/zsh
set -euo pipefail
ROOT="${0:A:h:h}"
cd "$ROOT"
ICONSET="$ROOT/AppIcon.iconset"
rm -rf "$ICONSET"
mkdir -p "$ICONSET"
swift "$ROOT/Scripts/generate_icon.swift" "$ROOT/AppIcon-1024.png"
sips -z 16 16     AppIcon-1024.png --out "$ICONSET/icon_16x16.png" >/dev/null
sips -z 32 32     AppIcon-1024.png --out "$ICONSET/icon_16x16@2x.png" >/dev/null
sips -z 32 32     AppIcon-1024.png --out "$ICONSET/icon_32x32.png" >/dev/null
sips -z 64 64     AppIcon-1024.png --out "$ICONSET/icon_32x32@2x.png" >/dev/null
sips -z 128 128   AppIcon-1024.png --out "$ICONSET/icon_128x128.png" >/dev/null
sips -z 256 256   AppIcon-1024.png --out "$ICONSET/icon_128x128@2x.png" >/dev/null
sips -z 256 256   AppIcon-1024.png --out "$ICONSET/icon_256x256.png" >/dev/null
sips -z 512 512   AppIcon-1024.png --out "$ICONSET/icon_256x256@2x.png" >/dev/null
sips -z 512 512   AppIcon-1024.png --out "$ICONSET/icon_512x512.png" >/dev/null
sips -z 1024 1024 AppIcon-1024.png --out "$ICONSET/icon_512x512@2x.png" >/dev/null
iconutil -c icns "$ICONSET" -o "$ROOT/Resources/AppIcon.icns"
echo "Generated Resources/AppIcon.icns"
