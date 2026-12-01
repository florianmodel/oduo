#!/bin/zsh
# Runs the local transcription server in the foreground (Ctrl-C to stop).
# The Mac app starts it automatically; you only need this for Chrome-only use.
cd "$(dirname "$0")"
exec .venv/bin/python server/whistle_server.py "$@"
