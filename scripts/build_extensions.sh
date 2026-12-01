#!/usr/bin/env bash
# Build the Oduo extension for every browser from the single source in extension/.
#   dist/chromium  + dist/oduo-chromium.zip   Chrome and Edge (the source manifest as is)
#   dist/firefox   + dist/oduo-firefox.zip    Firefox (manifest transformed)
#   --safari       dist/safari-src, then an Xcode project and an ad hoc signed macOS app in dist/safari
set -euo pipefail
cd "$(dirname "$0")/.."

SAFARI=0
for arg in "$@"; do
  case "$arg" in
    --safari) SAFARI=1 ;;
    -h|--help) sed -n '2,6p' "$0"; exit 0 ;;
    *) echo "Unknown option: $arg" >&2; exit 2 ;;
  esac
done

SRC=extension
DIST=dist
rm -rf "$DIST/chromium" "$DIST/firefox" "$DIST/safari-src" "$DIST"/oduo-*.zip
mkdir -p "$DIST"

# Same files everywhere (no .DS_Store, no stray editor files).
copy_src() { rsync -a --exclude '.DS_Store' --exclude '*.swp' "$SRC/" "$1/"; }

# Rewrite the Chromium manifest for another browser.
#   firefox: background.scripts, sidebar_action, gecko settings, no Chromium-only permissions
#   safari:  as firefox without the Firefox-only keys (Safari has no sidebar: the player opens in a small window)
transform_manifest() {
  python3 - "$1" "$2" <<'PY'
import json, sys
path, target = sys.argv[1], sys.argv[2]
m = json.load(open(path))
for p in ("tabCapture", "offscreen", "sidePanel"):
    if p in m["permissions"]:
        m["permissions"].remove(p)
m.pop("minimum_chrome_version", None)
m["background"] = {"scripts": [m["background"]["service_worker"]]}
panel = m.pop("side_panel")["default_path"]
if target == "firefox":
    m["sidebar_action"] = {
        "default_panel": panel,
        "default_title": "Oduo",
        "default_icon": {"16": "icons/16.png", "32": "icons/32.png"},
        "open_at_install": False,
    }
    m["browser_specific_settings"] = {"gecko": {"id": "oduo@local", "strict_min_version": "128.0"}}
json.dump(m, open(path, "w"), indent=2)
open(path, "a").write("\n")
PY
}

zip_dir() { (cd "$1" && rm -f "../$2" && zip -qr -X "../$2" . -x '.DS_Store'); }

# ---- Chromium (Chrome, Edge, Brave...)
mkdir -p "$DIST/chromium"
copy_src "$DIST/chromium"
zip_dir "$DIST/chromium" oduo-chromium.zip

# ---- Firefox
mkdir -p "$DIST/firefox"
copy_src "$DIST/firefox"
transform_manifest "$DIST/firefox/manifest.json" firefox
# Capture-only files are dead weight without tabCapture/offscreen.
rm -f "$DIST/firefox/offscreen.html" "$DIST/firefox/offscreen.js" "$DIST/firefox/pcm-worklet.js" \
      "$DIST/firefox/permission.html" "$DIST/firefox/permission.js"
zip_dir "$DIST/firefox" oduo-firefox.zip

echo "Built:"
echo "  $DIST/chromium  ($DIST/oduo-chromium.zip)   Chrome / Edge: chrome://extensions or edge://extensions, Developer mode, Load unpacked"
echo "  $DIST/firefox   ($DIST/oduo-firefox.zip)    Firefox: about:debugging#/runtime/this-firefox, Load Temporary Add-on, pick manifest.json"

# ---- Safari (macOS): convert, then build an ad hoc signed app
if [ "$SAFARI" -eq 1 ]; then
  mkdir -p "$DIST/safari-src"
  copy_src "$DIST/safari-src"
  transform_manifest "$DIST/safari-src/manifest.json" safari
  rm -f "$DIST/safari-src/offscreen.html" "$DIST/safari-src/offscreen.js" "$DIST/safari-src/pcm-worklet.js" \
        "$DIST/safari-src/permission.html" "$DIST/safari-src/permission.js"
  rm -rf "$DIST/safari"
  xcrun safari-web-extension-converter "$DIST/safari-src" \
    --project-location "$DIST/safari" --app-name Oduo --bundle-identifier local.oduo.safari \
    --no-open --no-prompt --copy-resources --macos-only --force
  PROJ="$(find "$DIST/safari" -maxdepth 3 -name '*.xcodeproj' | head -1)"
  [ -n "$PROJ" ] || { echo "Safari converter produced no Xcode project" >&2; exit 1; }
  # The converter names the app local.oduo.<AppName> but its extension local.oduo.safari.Extension;
  # Xcode needs the extension id to be prefixed by the app id, so align the app with the requested one.
  python3 - "$PROJ" <<'PY'
import sys, pathlib
for f in pathlib.Path(sys.argv[1]).glob("project.*proj"):
    t = f.read_text()
    f.write_text(t.replace("local.oduo.Oduo\"", "local.oduo.safari\""))
PY
  xcodebuild -project "$PROJ" -scheme Oduo -configuration Release -derivedDataPath "$DIST/safari/build" \
    CODE_SIGN_IDENTITY=- CODE_SIGNING_REQUIRED=NO CODE_SIGNING_ALLOWED=NO build
  APP="$(find "$DIST/safari/build/Build/Products" -maxdepth 2 -name 'Oduo.app' | head -1)"
  echo "  $APP   Safari: open the app once, then Safari > Settings > Extensions (unsigned apps need Develop > Allow Unsigned Extensions)"
fi
