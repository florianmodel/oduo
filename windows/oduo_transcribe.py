"""Transcribe a meeting on Windows: the call audio from your speakers ("Others", WASAPI loopback) and
your microphone ("Me") are streamed to the local Oduo server, which writes the Markdown transcript.

Works with Teams, Zoom, Webex, Meet in any browser, or anything else you hear on this PC.
Run from PowerShell:  .\\transcribe.ps1 [--title "Weekly sync"] [--lang de] [--no-mic] [--keywords "Acme,Dana"]
Press Ctrl+C to stop. The server is started automatically if it isn't running.
"""

from __future__ import annotations

import argparse
import json
import os
import subprocess
import sys
import threading
import time
import urllib.request
import uuid
import warnings
from pathlib import Path
from urllib.parse import urlencode

import numpy as np
from websockets.sync.client import connect

ROOT = Path(__file__).resolve().parent.parent
RATE = 16000
BLOCK = RATE // 4  # send 4 times per second


def health(port: int) -> dict | None:
    try:
        with urllib.request.urlopen(f"http://127.0.0.1:{port}/health", timeout=1) as r:
            return json.loads(r.read())
    except Exception:  # noqa: BLE001
        return None


def ensure_server(port: int) -> subprocess.Popen | None:
    """Returns the server process if this script started it."""
    h = health(port)
    if h and h.get("stt"):
        return None
    if h:
        sys.exit("The Oduo server is running but has no transcription engine. Run setup_windows.ps1 again, "
                 "then restart the server.")
    log_dir = Path(os.environ.get("LOCALAPPDATA") or Path.home()) / "Oduo"
    log_dir.mkdir(parents=True, exist_ok=True)
    log = open(log_dir / "server.log", "a", encoding="utf-8")  # noqa: SIM115 (kept open for the child)
    print(f"Starting the Oduo server (log: {log_dir / 'server.log'})…")
    flags = getattr(subprocess, "CREATE_NO_WINDOW", 0)
    proc = subprocess.Popen([sys.executable, str(ROOT / "server" / "oduo_server.py"), "--port", str(port)],
                            cwd=ROOT, creationflags=flags, stdout=log, stderr=subprocess.STDOUT)
    for _ in range(120):
        h = health(port)
        if h and h.get("stt_ready"):
            return proc
        if proc.poll() is not None:
            sys.exit("The Oduo server stopped while starting. Run .\\run_server.ps1 to see why.")
        time.sleep(0.5)
    return proc


def fmt(seconds: float) -> str:
    s = max(0, int(seconds))
    return f"{s // 3600}:{s // 60 % 60:02d}:{s % 60:02d}" if s >= 3600 else f"{s // 60:02d}:{s % 60:02d}"


class Channel:
    """One audio source streamed to /stream as one speaker."""

    def __init__(self, speaker: str, device, url: str, stop: threading.Event, out_lock: threading.Lock):
        self.speaker, self.device, self.url, self.stop, self.out_lock = speaker, device, url, stop, out_lock
        self.file: str | None = None
        self.error: str | None = None
        self.threads: list[threading.Thread] = []

    def start(self) -> None:
        self.ws = connect(self.url, max_size=2**22, open_timeout=10)
        self.threads = [threading.Thread(target=self._send, daemon=True),
                        threading.Thread(target=self._receive, daemon=True)]
        for t in self.threads:
            t.start()

    def _send(self) -> None:
        try:
            with warnings.catch_warnings():
                warnings.simplefilter("ignore")  # "data discontinuity" warnings from the sound driver
                with self.device.recorder(samplerate=RATE, channels=1, blocksize=RATE // 50) as rec:
                    while not self.stop.is_set():
                        block = rec.record(numframes=BLOCK)
                        mono = block.mean(axis=1) if block.ndim == 2 else block
                        self.ws.send(np.asarray(mono, dtype="<f4").tobytes())
            self.ws.send("stop")
        except Exception as e:  # noqa: BLE001
            self.error = f"{type(e).__name__}: {e}"
            self.stop.set()

    def _receive(self) -> None:
        try:
            for raw in self.ws:
                if isinstance(raw, bytes):
                    continue
                m = json.loads(raw)
                if m.get("type") == "ready":
                    self.file = m.get("file") or self.file
                elif m.get("type") == "final":
                    with self.out_lock:
                        if m.get("new_line", True):
                            print(f"\n[{fmt(m.get('start', 0))}] {self.speaker}: {m['text']}", end="", flush=True)
                        else:
                            print(f" {m['text']}", end="", flush=True)
                elif m.get("type") == "error":
                    self.error = m.get("message")
                    self.stop.set()
        except Exception:  # noqa: BLE001
            pass  # connection closed

    def join(self, timeout: float) -> None:
        for t in self.threads:
            t.join(timeout)
        try:
            self.ws.close()
        except Exception:  # noqa: BLE001
            pass


def main() -> None:
    p = argparse.ArgumentParser(description="Transcribe a meeting on Windows with Oduo")
    p.add_argument("--title", default="Meeting")
    p.add_argument("--lang", default="", help="en, de, fr, es, it, nl or pl (default: detect)")
    p.add_argument("--keywords", default="", help="comma-separated names and terms")
    p.add_argument("--no-mic", action="store_true", help="only transcribe the call, not your microphone")
    p.add_argument("--port", type=int, default=int(os.environ.get("ODUO_PORT", 47865)))
    p.add_argument("--list-devices", action="store_true", help="show the speakers and microphones Oduo can use")
    args = p.parse_args()

    import soundcard as sc

    if args.list_devices:
        print("Speakers (the call is captured from the default one):")
        for s in sc.all_speakers():
            print("  ", s.name)
        print("Microphones:")
        for m in sc.all_microphones():
            print("  ", m.name)
        return

    speaker = sc.default_speaker()
    loopback = sc.get_microphone(id=str(speaker.name), include_loopback=True)
    mic = None if args.no_mic else sc.default_microphone()

    server = ensure_server(args.port)
    meeting = str(uuid.uuid4())
    stop = threading.Event()
    out_lock = threading.Lock()

    def url(who: str) -> str:
        q = urlencode({"meeting": meeting, "speaker": who, "title": args.title, "lang": args.lang,
                       "keywords": args.keywords})
        return f"ws://127.0.0.1:{args.port}/stream?{q}"

    channels = [Channel("Others", loopback, url("Others"), stop, out_lock)]
    if mic is not None:
        channels.append(Channel("Me", mic, url("Me"), stop, out_lock))
    for ch in channels:
        ch.start()

    print(f"Transcribing \"{args.title}\": call audio from {speaker.name}"
          + (f", your voice from {mic.name}" if mic else "") + ". Press Ctrl+C to stop.")
    try:
        while not stop.is_set():
            time.sleep(0.2)
    except KeyboardInterrupt:
        pass
    stop.set()
    print("\nStopping, finishing the last words…")
    for ch in channels:
        ch.join(timeout=15)
    errors = [f"{ch.speaker}: {ch.error}" for ch in channels if ch.error]
    if errors:
        print("Problem:", "; ".join(errors))
    file = next((ch.file for ch in channels if ch.file), None)
    if file:
        print(f"Saved: {file}")
    if server is not None:
        server.terminate()


if __name__ == "__main__":
    main()
