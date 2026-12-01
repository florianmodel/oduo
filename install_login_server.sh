#!/bin/zsh
# Optional: keep the transcription server running in the background from login,
# so the Chrome extension works without opening the Mac app.
#   ./install_login_server.sh            install + start
#   ./install_login_server.sh --remove   uninstall
set -euo pipefail
cd "$(dirname "$0")"
LABEL=local.whistlemeet.server
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
if [ "${1:-}" = "--remove" ]; then rm -f "$PLIST"; echo "Removed."; exit 0; fi
mkdir -p "$HOME/Library/LaunchAgents"
cat > "$PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key><array>
    <string>$(pwd)/.venv/bin/python</string><string>$(pwd)/server/whistle_server.py</string>
  </array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>StandardOutPath</key><string>$HOME/Library/Logs/WhistleMeet-server.log</string>
  <key>StandardErrorPath</key><string>$HOME/Library/Logs/WhistleMeet-server.log</string>
</dict></plist>
PLIST
launchctl bootstrap "gui/$(id -u)" "$PLIST"
echo "Server will run at login (ws://127.0.0.1:47865). Logs: ~/Library/Logs/WhistleMeet-server.log"
