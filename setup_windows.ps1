# One-time setup on Windows (read-aloud only; live transcription needs macOS).
# Run from PowerShell:  .\setup_windows.ps1
$ErrorActionPreference = "Stop"
Set-Location $PSScriptRoot

if (-not (Test-Path ".venv\Scripts\python.exe")) {
    Write-Host "Creating Python environment (.venv)"
    python -m venv .venv
}
$py = ".venv\Scripts\python.exe"
Write-Host "Installing dependencies"
& $py -m pip install -q -U pip
& $py -m pip install -q -U -r server\requirements.txt
Write-Host "Downloading the read-aloud model (~380 MB, one time)"
& $py server\tts.py --download
Write-Host ""
Write-Host "Done. Start the server with: .\run_server.ps1"
