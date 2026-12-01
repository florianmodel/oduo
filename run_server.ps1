# Runs the local Oduo server in the foreground (Ctrl-C to stop). Windows: read-aloud only.
Set-Location $PSScriptRoot
& ".venv\Scripts\python.exe" server\oduo_server.py @args
