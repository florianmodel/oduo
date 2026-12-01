#!/bin/zsh
# Regenerates the Mac app icon (mac/Resources/Oduo.icns) and the extension icons from scripts/make_icon.swift.
set -euo pipefail
cd "$(dirname "$0")/.."
TMP="$(mktemp -d)"
SET="$TMP/Oduo.iconset"
mkdir -p "$SET" mac/Resources
for s in 16 32 128 256 512; do
  swift scripts/make_icon.swift "$SET/icon_${s}x${s}.png" $s
  swift scripts/make_icon.swift "$SET/icon_${s}x${s}@2x.png" $((s * 2))
done
iconutil -c icns "$SET" -o mac/Resources/Oduo.icns
for s in 16 32 48 128; do
  swift scripts/make_icon.swift "extension/icons/$s.png" $s --full-bleed
done
rm -rf "$TMP"
echo "Wrote mac/Resources/Oduo.icns and extension/icons/{16,32,48,128}.png"
