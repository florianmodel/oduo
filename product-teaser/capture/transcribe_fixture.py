"""Capture step 1: a real transcript from fixture audio.

Voices a short scripted conversation with Oduo's own TTS (/speak), then streams each speaker into
Oduo's real /stream endpoint (one channel for "Me", one for "Others"), in real time, exactly as the
extension does. Every server event is logged with its arrival time to assets/transcript-events.json.

Usage: .venv/bin/python product-teaser/capture/transcribe_fixture.py <port>
(run a private server first: .venv/bin/python server/oduo_server.py --port <port> --out <scratch dir>)
"""
from __future__ import annotations

import io
import json
import sys
import threading
import time
import wave
from pathlib import Path

import numpy as np
from websockets.sync.client import connect

PORT = int(sys.argv[1])
OUT = Path(__file__).resolve().parent.parent / "assets"

# (speaker, voice, start second, text)
SCRIPT = [
    ("Others", "F2", 0.5, "Okay, quick recap. We ship the update on Friday."),
    ("Others", "F2", 4.6, "Can somebody read the notes back to me later?"),
]
SR = 16000


def synth(text: str, voice: str) -> np.ndarray:
    with connect(f"ws://127.0.0.1:{PORT}/speak", max_size=None, open_timeout=60) as ws:
        ws.send(json.dumps({"type": "synth", "id": 1, "text": text, "lang": "en", "voice": voice, "speed": 1.0}))
        while True:
            msg = ws.recv(timeout=180)
            if isinstance(msg, str):
                d = json.loads(msg)
                if d["type"] == "error":
                    raise RuntimeError(d)
                continue
            with wave.open(io.BytesIO(msg)) as w:
                rate = w.getframerate()
                pcm = np.frombuffer(w.readframes(w.getnframes()), dtype=np.int16).astype(np.float32) / 32768
            # resample to 16 kHz (linear is fine for a speech fixture)
            n = int(len(pcm) * SR / rate)
            return np.interp(np.linspace(0, len(pcm) - 1, n), np.arange(len(pcm)), pcm).astype(np.float32)


def main() -> None:
    total = 10.0
    tracks = {"Me": np.zeros(int(total * SR), np.float32), "Others": np.zeros(int(total * SR), np.float32)}
    for speaker, voice, start, text in SCRIPT:
        a = synth(text, voice)
        i = int(start * SR)
        tracks[speaker][i:i + len(a)] += a[: len(tracks[speaker]) - i]
        print(f"{speaker}: {len(a) / SR:.2f}s  {text}")
    for name, t in tracks.items():  # keep the fixture for provenance
        with wave.open(str(OUT / f"fixture-{name.lower()}.wav"), "wb") as w:
            w.setnchannels(1); w.setsampwidth(2); w.setframerate(SR)
            w.writeframes((np.clip(t, -1, 1) * 32767).astype(np.int16).tobytes())

    events, lock = [], threading.Lock()
    t0 = time.monotonic() + 1.0

    def channel(speaker: str) -> None:
        q = f"meeting=teaser&speaker={speaker}&lang=en&title=Weekly%20sync&keywords=Oduo"
        with connect(f"ws://127.0.0.1:{PORT}/stream?{q}", max_size=None) as ws:
            done = threading.Event()

            def reader():
                try:
                    for msg in ws:
                        with lock:
                            events.append({"t": round(time.monotonic() - t0, 3), **json.loads(msg)})
                except Exception:
                    pass
                done.set()

            threading.Thread(target=reader, daemon=True).start()
            audio, step = tracks[speaker], SR // 10
            for k in range(0, len(audio), step):  # 100 ms frames, paced in real time
                time.sleep(max(0, t0 + k / SR - time.monotonic()))
                ws.send(audio[k:k + step].astype("<f4").tobytes())
            ws.send("stop")
            done.wait(30)

    threads = [threading.Thread(target=channel, args=(s,)) for s in tracks if tracks[s].any()]
    [t.start() for t in threads]
    [t.join() for t in threads]
    events.sort(key=lambda e: e["t"])
    (OUT / "transcript-events.json").write_text(json.dumps(events, indent=1))
    for e in events:
        print(e)


if __name__ == "__main__":
    main()
