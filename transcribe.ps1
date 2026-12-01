# Transcribes a meeting on Windows: call audio from your speakers ("Others") and your microphone ("Me").
# Examples:  .\transcribe.ps1 --title "Weekly sync" --lang de
#            .\transcribe.ps1 --no-mic          (only the call)
#            .\transcribe.ps1 --list-devices
# Press Ctrl+C to stop. The transcript is saved to Documents\Oduo Transcripts.
Set-Location $PSScriptRoot
& ".venv\Scripts\python.exe" windows\oduo_transcribe.py @args
