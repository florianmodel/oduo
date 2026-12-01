# One-time setup on Windows: Python engine for read aloud and transcription. Re-run any time to update.
# Run from PowerShell:  .\setup_windows.ps1
$ErrorActionPreference = "Stop"
Set-Location $PSScriptRoot
$env:CACTUS_TELEMETRY = "0"

if (-not (Test-Path ".venv\Scripts\python.exe")) {
    Write-Host "Creating Python environment (.venv)"
    python -m venv .venv
}
$py = ".venv\Scripts\python.exe"
Write-Host "Installing dependencies"
& $py -m pip install -q -U pip
& $py -m pip install -q -U -r server\requirements.txt
Write-Host "Downloading the transcription model (Whistle, ~17 MB, one time)"
& $py -c "import cactus; cactus.Whistle()"
Write-Host "Downloading the read-aloud model (~380 MB, one time)"
& $py server\tts.py --download
Write-Host ""
Write-Host "Done."
Write-Host "  Transcribe a meeting:  .\transcribe.ps1 --title ""Weekly sync"""
Write-Host "  Server for the browser extension:  .\run_server.ps1"
