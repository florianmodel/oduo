#!/bin/zsh
# One-time setup: Python engine + macOS app. Re-run any time to update.
set -euo pipefail
cd "$(dirname "$0")"

PY=${PYTHON:-python3}
if [ ! -x .venv/bin/python ]; then
  echo "→ Creating Python environment (.venv)"
  $PY -m venv .venv
fi
echo "→ Installing Cactus Whistle engine"
.venv/bin/pip install -q -U pip
.venv/bin/pip install -q -U -r server/requirements.txt

echo "→ Downloading the Whistle model (~17 MB, one time)"
CACTUS_TELEMETRY=0 .venv/bin/python -c "import cactus; cactus.Whistle()" 2>&1 | grep -v HF_TOKEN || true

echo "→ Creating a local signing identity (keeps macOS permissions across rebuilds)"
mac/make_signing_identity.sh

echo "→ Building the menu bar app"
mac/build_app.sh

echo
echo "Done."
echo "  macOS app:        open build/WhistleMeet.app   (drag it to /Applications if you like)"
echo "  Chrome extension: chrome://extensions → Developer mode → Load unpacked → $(pwd)/chrome"
echo "  Server only:      ./run_server.sh"
