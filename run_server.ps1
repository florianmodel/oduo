# Runs the local Oduo server in the foreground (Ctrl-C to stop): read aloud and transcription
# for the browser extension. transcribe.ps1 starts it by itself when needed.
Set-Location $PSScriptRoot
& ".venv\Scripts\python.exe" server\oduo_server.py @args
