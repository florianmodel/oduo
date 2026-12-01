"""End-to-end checks for the /speak read-aloud endpoint. Run: .venv/bin/python tests/test_speak.py
(also collected by pytest). Starts the real server as a subprocess on a free port."""

from __future__ import annotations

import contextlib
import io
import json
import os
import socket
import subprocess
import sys
import time
import urllib.request
import wave
from pathlib import Path

from websockets.exceptions import InvalidStatus
from websockets.sync.client import connect

ROOT = Path(__file__).resolve().parent.parent
PY = ROOT / ".venv" / "bin" / "python"
if not PY.exists():
    PY = Path(sys.executable)


def free_port() -> int:
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


@contextlib.contextmanager
def server(**env):
    port = free_port()
    out = ROOT / "build" / f"test-out-{port}"
    proc = subprocess.Popen(
        [str(PY), str(ROOT / "server" / "oduo_server.py"), "--port", str(port), "--out", str(out)],
        env={**os.environ, **env}, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        deadline = time.time() + 120
        while True:
            try:
                with urllib.request.urlopen(f"http://127.0.0.1:{port}/health", timeout=2) as r:
                    health = json.load(r)
                break
            except Exception:
                if proc.poll() is not None or time.time() > deadline:
                    raise RuntimeError("server did not start")
                time.sleep(0.3)
        yield port, health
    finally:
        proc.terminate()
        try:
            proc.wait(10)
        except subprocess.TimeoutExpired:
            proc.kill()


def read_audio(ws):
    head = json.loads(ws.recv(timeout=60))
    assert head["type"] == "audio", head
    data = ws.recv(timeout=10)
    assert isinstance(data, bytes) and len(data) == head["bytes"], (len(data), head)
    with wave.open(io.BytesIO(data)) as w:
        assert (w.getframerate(), w.getnchannels(), w.getsampwidth()) == (44100, 1, 2)
        seconds = w.getnframes() / w.getframerate()
    assert abs(seconds - head["duration"]) < 0.05, (seconds, head)
    return head, seconds


def test_speak():
    with server() as (port, health):
        assert health["ok"] and health["tts"] is True and "stt" in health
        with connect(f"ws://127.0.0.1:{port}/speak", open_timeout=120) as ws:
            ready = json.loads(ws.recv(timeout=120))
            assert ready["type"] == "ready" and ready["sample_rate"] == 44100
            assert ready["default_voice"] == "F1" and "F1" in ready["voices"] and "de" in ready["langs"]
            t0 = time.time()
            ws.send(json.dumps({"type": "synth", "id": "a", "text": "Hello, this is a short test of reading aloud.",
                                "lang": "en", "voice": "F1", "speed": 1.0}))
            ws.send(json.dumps({"type": "synth", "id": "skip", "text": "This one gets cancelled.", "lang": "en"}))
            ws.send(json.dumps({"type": "cancel", "id": "skip"}))
            ws.send(json.dumps({"type": "synth", "id": "b", "text": "Guten Tag, das ist ein kurzer Test.",
                                "lang": "de", "voice": "M1", "speed": 1.2}))
            ha, sa = read_audio(ws)
            hb, sb = read_audio(ws)
            print(f"synthesis: en {sa:.2f}s, de {sb:.2f}s audio in {time.time() - t0:.2f}s total")
            assert (ha["id"], hb["id"]) == ("a", "b")
            assert 1.5 < sa < 8 and 1.0 < sb < 6
            ws.send(json.dumps({"type": "synth", "id": "e", "text": "x" * 2001}))
            err = json.loads(ws.recv(timeout=10))
            assert err["type"] == "error" and err["id"] == "e"
        with server_health(port) as h:
            assert h["tts_loaded"] is True
        try:
            connect(f"ws://127.0.0.1:{port}/speak", origin="http://evil.example")
            raise AssertionError("evil origin was accepted")
        except InvalidStatus as e:
            assert e.response.status_code == 403
        with connect(f"ws://127.0.0.1:{port}/speak", origin="chrome-extension://abc", open_timeout=60) as ws:
            assert json.loads(ws.recv(timeout=60))["type"] == "ready"


@contextlib.contextmanager
def server_health(port):
    with urllib.request.urlopen(f"http://127.0.0.1:{port}/health", timeout=5) as r:
        yield json.load(r)


def test_without_stt():
    with server(ODUO_DISABLE_STT="1") as (port, health):
        assert health["stt"] is False and health["tts"] is True
        with connect(f"ws://127.0.0.1:{port}/stream?meeting=t&speaker=Me") as ws:
            err = json.loads(ws.recv(timeout=10))
            assert err == {"type": "error", "message": "Transcription is not available on this platform"}
        with connect(f"ws://127.0.0.1:{port}/speak", open_timeout=120) as ws:
            assert json.loads(ws.recv(timeout=120))["type"] == "ready"


def test_pool_waits_for_warmup():
    """A get() that arrives while the pool is still warming gets a warmed engine instead of a new process."""
    import threading
    sys.path.insert(0, str(ROOT / "server"))
    import oduo_server as srv

    built, gate = [], threading.Event()

    class FakeEngine:
        def __init__(self):
            gate.wait(10)
            built.append(self)
        def alive(self): return True
        def close(self): pass

    real = srv.Engine
    srv.Engine = FakeEngine
    try:
        t0 = time.time()
        pool = srv.EnginePool(warm=2)
        assert time.time() - t0 < 0.5, "constructor must not block on warm-up"
        assert pool.warming
        got = []
        waiter = threading.Thread(target=lambda: got.append(pool.get()))
        waiter.start()
        time.sleep(0.3)
        assert not got and not built  # still waiting, did not create its own
        gate.set()
        waiter.join(10)
        assert len(got) == 1
        for _ in range(50):
            if not pool.warming:
                break
            time.sleep(0.1)
        assert not pool.warming and len(built) == 2  # exactly the two warm engines, none extra
        pool.close()
    finally:
        srv.Engine = real


def test_speak_while_stt_warms():
    """/health and a /speak synth complete quickly even while the STT engines are still loading."""
    t0 = time.time()
    with server() as (port, health):  # ODUO_DISABLE_STT unset: the pool warms in the background
        assert time.time() - t0 < 15, "server should accept connections at once, not after STT warm-up"
        assert health["ok"] and "stt_ready" in health
        t1 = time.time()
        with connect(f"ws://127.0.0.1:{port}/speak", open_timeout=30) as ws:
            assert json.loads(ws.recv(timeout=30))["type"] == "ready"
            ws.send(json.dumps({"type": "synth", "id": "w", "text": "Quick check while warming.", "lang": "en"}))
            read_audio(ws)
        print(f"health in {t1 - t0:.1f}s, speak in {time.time() - t1:.1f}s, stt_ready={health['stt_ready']}")
        assert time.time() - t0 < 20


if __name__ == "__main__":
    test_speak()
    print("test_speak OK")
    test_without_stt()
    print("test_without_stt OK")
    test_pool_waits_for_warmup()
    print("test_pool_waits_for_warmup OK")
    test_speak_while_stt_warms()
    print("test_speak_while_stt_warms OK")
