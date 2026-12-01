#!/bin/zsh
# Builds WhistleMeet.app (menu bar app) into ../build and signs it ad hoc.
set -euo pipefail
cd "$(dirname "$0")"
ROOT="$(cd .. && pwd)"
APP="$ROOT/build/WhistleMeet.app"

swift build -c release
BIN="$(swift build -c release --show-bin-path)/WhistleMeet"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/WhistleMeet"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>WhistleMeet</string>
  <key>CFBundleDisplayName</key><string>Whistle Meet</string>
  <key>CFBundleIdentifier</key><string>local.whistlemeet.app</string>
  <key>CFBundleExecutable</key><string>WhistleMeet</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSMicrophoneUsageDescription</key>
  <string>Whistle Meet transcribes your side of the call ("Me") locally on this Mac.</string>
  <key>NSScreenCaptureUsageDescription</key>
  <string>Whistle Meet records the meeting app's audio to transcribe it locally. No video is kept.</string>
  <key>WhistleRoot</key><string>$ROOT</string>
</dict>
</plist>
PLIST

# Sign with the stable local identity if present (permissions then survive rebuilds),
# otherwise ad hoc (permissions must be granted again after every build).
KC="$HOME/Library/Keychains/whistlemeet-signing.keychain-db"
ID="$(security find-identity -p codesigning "$KC" 2>/dev/null | awk '/WhistleMeet Local Signing/ {print $2; exit}')"
if [ -n "$ID" ]; then
  security unlock-keychain -p whistlemeet-local "$KC"
  codesign --force --sign "$ID" --keychain "$KC" --timestamp=none "$APP"
  echo "Signed with stable identity (WhistleMeet Local Signing)"
else
  codesign --force --sign - --timestamp=none "$APP"
  echo "Signed ad hoc. Run mac/make_signing_identity.sh once to keep permissions across rebuilds."
fi
echo "Built $APP"
