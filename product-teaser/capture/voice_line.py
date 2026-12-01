"""Capture step 3: the read-aloud audio. Sends the same /speak request the reader panel sends for the
selected sentence (voice F1, speed 1, lang en) and saves the WAV. Usage: voice_line.py <port>"""
import json, sys
from pathlib import Path
from websockets.sync.client import connect
TEXT = "Can somebody read the notes back to me later?"
with connect(f"ws://127.0.0.1:{sys.argv[1]}/speak", max_size=None) as ws:
    ws.send(json.dumps({"type": "synth", "id": 1, "text": TEXT, "lang": "en", "voice": "F1", "speed": 1}))
    while isinstance(msg := ws.recv(timeout=120), str):
        print(msg)
(Path(__file__).resolve().parent.parent / "assets" / "voice-line.wav").write_bytes(msg)
