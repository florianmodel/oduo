#!/bin/zsh
# Builds Oduo.app (menu bar app) into ../build and signs it ad hoc.
set -euo pipefail
cd "$(dirname "$0")"
ROOT="$(cd .. && pwd)"
APP="$ROOT/build/Oduo.app"

swift build -c release
BIN="$(swift build -c release --show-bin-path)/Oduo"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Oduo"
cp Resources/Oduo.icns "$APP/Contents/Resources/Oduo.icns"   # regenerate with scripts/make_icons.sh

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Oduo</string>
  <key>CFBundleDisplayName</key><string>Oduo</string>
  <key>CFBundleIdentifier</key><string>local.oduo.app</string>
  <key>CFBundleExecutable</key><string>Oduo</string>
  <key>CFBundleIconFile</key><string>Oduo</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.2</string>
  <key>CFBundleVersion</key><string>3</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSMicrophoneUsageDescription</key>
  <string>Oduo transcribes your side of the call ("Me") locally on this Mac.</string>
  <key>NSScreenCaptureUsageDescription</key>
  <string>Oduo records the meeting app's audio to transcribe it locally. No video is kept.</string>
  <key>NSServices</key>
  <array>
    <dict>
      <key>NSMenuItem</key><dict><key>default</key><string>Read Aloud with Oduo</string></dict>
      <key>NSMessage</key><string>readAloud</string>
      <key>NSPortName</key><string>Oduo</string>
      <key>NSSendTypes</key><array><string>NSStringPboardType</string><string>public.utf8-plain-text</string></array>
    </dict>
  </array>
  <key>OduoRoot</key><string>$ROOT</string>
</dict>
</plist>
PLIST

# Sign with the stable local identity if present (permissions then survive rebuilds),
# otherwise ad hoc (permissions must be granted again after every build).
KC="$HOME/Library/Keychains/oduo-signing.keychain-db"
ID="$(security find-identity -p codesigning "$KC" 2>/dev/null | awk '/Oduo Local Signing/ {print $2; exit}')"
if [ -n "$ID" ]; then
  security unlock-keychain -p oduo-local "$KC"
  codesign --force --sign "$ID" --keychain "$KC" --timestamp=none "$APP"
  echo "Signed with stable identity (Oduo Local Signing)"
else
  codesign --force --sign - --timestamp=none "$APP"
  echo "Signed ad hoc. Run mac/make_signing_identity.sh once to keep permissions across rebuilds."
fi
echo "Built $APP"
