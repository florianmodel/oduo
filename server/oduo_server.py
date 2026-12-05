"""Local live-transcription server for meetings, powered by Cactus Whistle.

Runs entirely on this machine. Clients (the macOS menu bar app and the Chrome
extension) open one WebSocket per audio channel:

    ws://127.0.0.1:47865/stream?meeting=<id>&speaker=<Me|Others>&lang=<en|de|...>&title=<text>

and send binary frames of 16 kHz mono float32 little-endian PCM (any size; the
server re-chunks to 1 s). The server replies with JSON text frames:

    {"type": "ready", "meeting": ..., "file": ...}
    {"type": "partial", "speaker": ..., "pending": "..."}            unconfirmed tail
    {"type": "final", "speaker": ..., "start": 12.3, "text": "...", "new_line": true}  committed text;
        new_line false = continues the speaker's current paragraph (same rule as the Markdown file)

Every meeting is written to ~/Documents/Oduo Transcripts/<date> <title>.md
as it goes. A JSON GET /health answers {"ok": true, "stt": ..., "tts": ...}.

The same server also reads text aloud (Supertonic, see tts.py) on

    ws://127.0.0.1:47865/speak

Client sends {"type": "synth", "id", "text", "lang", "voice", "speed"} / {"type": "cancel"[, "id"]};
the server answers per request, in order, with {"type": "audio", "id", "sample_rate", "duration",
"bytes"} followed by one binary WAV frame, or {"type": "error", "id", "message"}.
Set ODUO_DISABLE_STT=1 to run without the transcription engine (simulates Windows).
"""

from __future__ import annotations

import argparse
import asyncio
import datetime as dt
import json
import logging
import os
import queue
import importlib.util
import re
import signal
import threading
import time
from dataclasses import dataclass, field
from http import HTTPStatus
from pathlib import Path
from urllib.parse import parse_qs, urlparse

os.environ.setdefault("CACTUS_TELEMETRY", "0")

import numpy as np  # noqa: E402
import websockets  # noqa: E402
from websockets.asyncio.server import serve  # noqa: E402
from websockets.http11 import Response  # noqa: E402
from websockets.datastructures import Headers  # noqa: E402

import multiprocessing as mp  # noqa: E402

from audio_gate import FRAME, AudioConditioner, SpeechTimeline  # noqa: E402
import tts  # noqa: E402

log = logging.getLogger("oduo")

SAMPLE_RATE = 16_000
CHUNK = SAMPLE_RATE  # 1 s, what Whistle.stream expects
LANGUAGES = {"en", "de", "fr", "es", "it", "nl", "pl"}
MERGE_GAP_S = 2.0
# Lines Whistle is unsure about are usually phantoms from background sound.
MIN_MEAN_PROB = 0.6
MIN_MEAN_PROB_SHORT = 0.7  # for lines of <= 3 words


def confident(d: dict) -> bool:
    words = d.get("words") or []
    if not words:
        return True
    mean = sum(w.get("probability", 1.0) for w in words) / len(words)
    return mean >= (MIN_MEAN_PROB_SHORT if len(words) <= 3 else MIN_MEAN_PROB)  # same speaker continuing within this gap -> same paragraph

# Whistle, like Whisper, was trained on subtitled video and fills silence with what such videos
# end on. A line is dropped when the gate heard (almost) no speech while it was said; a line that
# is only one of these phrases needs clearly more speech than that to be kept, so a real
# "Vielen Dank" at the end of a call survives. Subtitle credits are never meeting speech.
MIN_SPEECH = 0.25
PHANTOM_MIN_SPEECH = 0.8
PHANTOM_PHRASES = {
    "vielen dank", "dank", "danke", "danke schön", "vielen dank für ihre aufmerksamkeit",
    "vielen dank fürs zuschauen", "danke fürs zuschauen", "bis zum nächsten mal", "tschüss",
    "thank you", "thank you very much", "thanks for watching", "thank you for watching",
    "merci", "merci beaucoup", "gracias", "grazie", "dank je wel", "dziękuję",
}
SUBTITLE_CREDITS = re.compile(
    r"untertitel|amara\.org|copyright wdr|subtitles by|captions by|sous-titr|sottotitoli|napisy"
)


def _norm(text: str) -> str:
    return " ".join(re.sub(r"[^\w\s.-]|(?<!\w)[.-]|[.-](?!\w)", " ", text.lower()).split())


def collapse_repeats(text: str) -> str:
    """'Vielen Dank. Vielen Dank. Vielen Dank.' -> 'Vielen Dank.' (repeated sentences in a row)."""
    out: list[str] = []
    for sentence in re.split(r"(?<=[.!?…])\s+", text.strip()):
        if sentence and (not out or _norm(sentence) != _norm(out[-1])):
            out.append(sentence)
    return " ".join(out)


def phantom_reason(text: str, speech: float | None) -> str | None:
    """Why a line looks like Whistle's invention rather than speech, or None to keep it.
    speech: share of the line's time the gate heard as speech (None if unknown)."""
    norm = _norm(text)
    if SUBTITLE_CREDITS.search(norm):
        return "subtitle credit"
    if speech is None:
        return None
    if speech < MIN_SPEECH:
        return "no speech"
    if norm in PHANTOM_PHRASES and speech < PHANTOM_MIN_SPEECH:
        return "phantom phrase"
    return None


ALLOWED_ORIGIN_PREFIXES = ("chrome-extension://", "moz-extension://", "safari-web-extension://")
# Transcription needs the cactus package (macOS); read-aloud works without it.
STT_AVAILABLE = os.environ.get("ODUO_DISABLE_STT") != "1" and importlib.util.find_spec("cactus") is not None
STT_UNAVAILABLE_MSG = "Transcription is not available on this platform"

DEFAULT_OUT = Path.home() / "Documents" / "Oduo Transcripts"


# --------------------------------------------------------------------------- transcript


@dataclass
class Segment:
    speaker: str
    start: float
    end: float
    text: str


@dataclass
class Meeting:
    id: str
    title: str
    started: dt.datetime
    t0: float  # monotonic start
    path: Path
    segments: list[Segment] = field(default_factory=list)
    channels: int = 0
    lock: threading.Lock = field(default_factory=threading.Lock)

    def add(self, speaker: str, start: float, end: float, text: str) -> bool:
        """Adds a final; returns True when it started a new paragraph (a new timestamped line)."""
        with self.lock:
            # Merge into the speaker's latest paragraph if they just kept talking.
            for seg in reversed(self.segments):
                if seg.speaker == speaker:
                    long_para = len(seg.text) > 600 and seg.text.rstrip()[-1:] in ".?!"
                    if start - seg.end <= MERGE_GAP_S and seg is self.segments[-1] and not long_para:
                        seg.text = f"{seg.text} {text}".strip()
                        seg.end = max(seg.end, end)
                        self._write()
                        return False
                    break
            self.segments.append(Segment(speaker, start, end, text))
            self.segments.sort(key=lambda s: s.start)
            self._write()
            return True

    def _write(self) -> None:
        lines = [
            f"# {self.title}",
            "",
            f"*{self.started:%A, %d %B %Y, %H:%M} · transcribed locally with Cactus Whistle*",
            "",
        ]
        for s in self.segments:
            lines.append(f"**[{_ts(s.start)}] {s.speaker}:** {s.text}")
            lines.append("")
        tmp = self.path.with_suffix(".tmp")
        tmp.write_text("\n".join(lines), encoding="utf-8")
        tmp.replace(self.path)


def _ts(sec: float) -> str:
    sec = max(0, int(sec))
    h, rem = divmod(sec, 3600)
    m, s = divmod(rem, 60)
    return f"{h}:{m:02d}:{s:02d}" if h else f"{m:02d}:{s:02d}"


def _safe(name: str) -> str:
    name = re.sub(r"[^\w\s.\-äöüÄÖÜß]", "", name).strip()
    return name[:80] or "Meeting"


class Meetings:
    def __init__(self, out_dir: Path):
        self.out_dir = out_dir
        self._by_id: dict[str, Meeting] = {}
        self._lock = threading.Lock()

    def join(self, meeting_id: str, title: str) -> Meeting:
        with self._lock:
            m = self._by_id.get(meeting_id)
            if m is None:
                self.out_dir.mkdir(parents=True, exist_ok=True)
                now = dt.datetime.now()
                base = f"{now:%Y-%m-%d %H-%M} {_safe(title)}"
                path = self.out_dir / f"{base}.md"
                n = 2
                while path.exists():
                    path = self.out_dir / f"{base} ({n}).md"
                    n += 1
                m = Meeting(meeting_id, title or "Meeting", now, time.monotonic(), path)
                m._write()
                self._by_id[meeting_id] = m
                log.info("meeting %s -> %s", meeting_id, path)
            m.channels += 1
            return m

    def leave(self, m: Meeting) -> None:
        with self._lock:
            m.channels -= 1
            if m.channels <= 0:
                self._by_id.pop(m.id, None)
                log.info("meeting %s closed (%d segments)", m.id, len(m.segments))


# --------------------------------------------------------------------------- engine


def _use_cached_cactus_files() -> None:
    """Points Cactus at the engine library and Whistle model it already downloaded, so starting an
    engine makes no network requests. Without this, Cactus re-downloads a small file from Hugging
    Face on every start (to count downloads) and checks the engine library online. Files that are
    missing are still downloaded as usual; if Cactus' internals change, this silently does nothing."""
    try:
        from cactus.agent import fetch

        lib = os.path.join(fetch.engine_cache_dir(), fetch.lib_name())
        if os.path.isfile(lib):
            os.environ.setdefault("CACTUS_LIB_PATH", lib)
        weights = os.path.join(fetch.cache_dir(fetch.WHISTLE), fetch.base_weights(fetch.WHISTLE))
        if os.path.isfile(weights):
            os.environ.setdefault("CACTUS_WHISTLE_WEIGHTS", weights)
    except Exception:  # noqa: BLE001
        pass


def _engine_main(in_q, out_q) -> None:
    """Worker process. The Cactus runtime keeps one native streaming session per
    process (Whistle.stream holds a process-wide lock), so every live channel
    gets its own process. Protocol on in_q: (language, keywords) starts a stream,
    float32 arrays are 1 s chunks, None ends the stream; "quit" exits."""
    os.environ.setdefault("CACTUS_TELEMETRY", "0")
    _use_cached_cactus_files()
    import cactus as _cactus

    parent = os.getppid()

    def get():
        while True:  # exit if the server process went away
            try:
                return in_q.get(timeout=5)
            except queue.Empty:
                if os.getppid() != parent:
                    os._exit(0)

    w = _cactus.Whistle()
    out_q.put(("ready", None))
    while True:
        job = get()
        if job == "quit":
            return
        if not isinstance(job, tuple):
            continue  # stray chunk / sentinel from an aborted stream
        language, keywords = job

        def chunks():
            while True:
                c = get()
                if c is None or isinstance(c, str):
                    return
                yield c

        try:
            for d in w.stream(chunks(), language=language, keywords=keywords or None):
                out_q.put(("result", d))
        except Exception as e:  # surfaced to the client
            out_q.put(("error", str(e)))
        out_q.put(("end", None))


class Engine:
    def __init__(self) -> None:
        ctx = mp.get_context("spawn")
        self.in_q = ctx.Queue(maxsize=120)  # 2 min of audio backlog max
        self.out_q = ctx.Queue()
        self.proc = ctx.Process(target=_engine_main, args=(self.in_q, self.out_q), daemon=True)
        self.proc.start()
        kind, _ = self.out_q.get(timeout=180)  # first run may download weights
        assert kind == "ready"

    def alive(self) -> bool:
        return self.proc.is_alive()

    def run(self, language, keywords, emit) -> None:
        """Blocking: starts a stream and forwards results to emit() until it ends."""
        self.in_q.put((language, keywords))
        while True:
            try:
                kind, d = self.out_q.get(timeout=1)
            except queue.Empty:
                if not self.alive():
                    emit({"error": "transcription engine stopped"})
                    break
                continue
            if kind == "end":
                break
            emit({"error": d} if kind == "error" else d)
        emit(None)

    def close(self) -> None:
        try:
            self.in_q.put_nowait("quit")
        except Exception:
            pass
        self.proc.join(2)
        if self.proc.is_alive():
            self.proc.kill()


class EnginePool:
    """Warm worker processes, one per live channel, reused after hang-up.

    Warm-up runs on a background thread so the server can accept connections (and
    serve /speak) at once. get() during warm-up waits for an engine that is being
    built instead of starting another process; it only builds its own when nothing
    is warming or free."""

    def __init__(self, warm: int = 2) -> None:
        self._free: list[Engine] = []
        self._cond = threading.Condition()
        self._warming = warm
        self._closed = False
        if warm > 0:
            threading.Thread(target=self._warm, args=(warm,), name="stt-warmup", daemon=True).start()

    def _warm(self, n: int) -> None:
        for _ in range(n):
            e = None
            try:
                e = Engine()
            except Exception:
                log.exception("could not warm a transcription engine")
            with self._cond:
                self._warming -= 1
                if e is not None:
                    if self._closed:
                        e.close()
                    else:
                        self._free.append(e)
                self._cond.notify_all()

    @property
    def warming(self) -> bool:
        with self._cond:
            return self._warming > 0

    def get(self) -> Engine:
        with self._cond:
            while True:
                while self._free:
                    e = self._free.pop()
                    if e.alive():
                        return e
                if self._warming > 0 and not self._closed:
                    self._cond.wait(timeout=1)
                    continue
                break
        return Engine()

    def put(self, e: Engine) -> None:
        if not e.alive():
            return
        with self._cond:
            if self._closed:
                e.close()
                return
            self._free.append(e)
            self._cond.notify_all()

    def close(self) -> None:
        with self._cond:
            self._closed = True
            for e in self._free:
                e.close()
            self._free.clear()
            self._cond.notify_all()


# --------------------------------------------------------------------------- websocket


class Server:
    def __init__(self, out_dir: Path, keywords: list[str]):
        self.meetings = Meetings(out_dir)
        self.keywords = keywords
        self.pool: EnginePool | None = None
        self._pool_lock = threading.Lock()
        if STT_AVAILABLE:
            # Me + Others warm up in the background; the server accepts connections at once.
            self.pool = EnginePool(warm=2)

    def get_pool(self) -> EnginePool:
        with self._pool_lock:
            if self.pool is None:
                self.pool = EnginePool(warm=0)
            return self.pool

    def process_request(self, connection, request):
        origin = request.headers.get("Origin")
        if origin and not origin.startswith(ALLOWED_ORIGIN_PREFIXES):
            # Block arbitrary web pages from streaming into / reading the server.
            return connection.respond(HTTPStatus.FORBIDDEN, "origin not allowed\n")
        path = urlparse(request.path).path
        if path == "/health":
            body = json.dumps({"ok": True, "engine": "cactus-whistle", "stt": STT_AVAILABLE,
                               "stt_ready": bool(STT_AVAILABLE and self.pool is not None and not self.pool.warming),
                               "tts": tts.available(), "tts_loaded": tts.synth.loaded}).encode()
            headers = Headers([("Content-Type", "application/json"), ("Content-Length", str(len(body)))])
            return Response(200, "OK", headers, body)
        if path not in ("/stream", "/speak"):
            return connection.respond(HTTPStatus.NOT_FOUND, "not found\n")
        return None

    async def handler(self, ws):
        path = urlparse(ws.request.path).path
        if path == "/speak":
            await self.speak_handler(ws)
        else:
            await self.stream_handler(ws)

    async def speak_handler(self, ws):
        async def send_error(message: str, rid=None):
            d = {"type": "error", "message": message}
            if rid is not None:
                d["id"] = rid
            await ws.send(json.dumps(d))

        if not tts.available():
            await send_error("Read aloud is not available (onnxruntime missing)")
            await ws.close()
            return
        try:
            await asyncio.to_thread(tts.synth.load)  # lazy: first /speak connection loads the model
        except Exception as e:  # noqa: BLE001
            log.warning("read-aloud model failed to load: %s", e)
            await send_error(f"Read-aloud model unavailable: {e}")
            await ws.close()
            return
        await ws.send(json.dumps({"type": "ready", "voices": tts.VOICES, "langs": tts.LANGS + ["na"],
                                  "sample_rate": tts.SAMPLE_RATE, "default_voice": tts.DEFAULT_VOICE}))
        jobs: asyncio.Queue = asyncio.Queue()
        cancelled: set[str] = set()
        epoch = [0]  # bumped by cancel-all so an in-flight synthesis is dropped too

        async def worker():
            while True:
                req = await jobs.get()
                rid = req["id"]
                if req["epoch"] != epoch[0]:
                    continue
                if rid in cancelled:
                    cancelled.discard(rid)
                    continue
                try:
                    data, seconds = await asyncio.to_thread(
                        tts.synth.synthesize, req["text"], req["lang"], req["voice"], req["speed"])
                except Exception as e:  # noqa: BLE001
                    log.warning("synthesis failed (%d chars): %s", len(req["text"]), type(e).__name__)
                    await send_error("Synthesis failed", rid)
                    continue
                if rid in cancelled or req["epoch"] != epoch[0]:  # cancelled while synthesizing
                    cancelled.discard(rid)
                    continue
                await ws.send(json.dumps({"type": "audio", "id": rid, "sample_rate": tts.SAMPLE_RATE,
                                          "duration": round(seconds, 3), "bytes": len(data)}))
                await ws.send(data)

        task = asyncio.create_task(worker())
        try:
            async for msg in ws:
                if not isinstance(msg, str):
                    continue
                try:
                    m = json.loads(msg)
                    if not isinstance(m, dict):
                        raise ValueError
                except ValueError:
                    await send_error("Invalid message")
                    continue
                kind = m.get("type")
                if kind == "cancel":
                    if m.get("id") is None:
                        while not jobs.empty():
                            jobs.get_nowait()
                        cancelled.clear()
                        epoch[0] += 1
                    else:
                        cancelled.add(str(m["id"]))
                        if len(cancelled) > 1000:
                            cancelled.clear()
                elif kind == "synth":
                    rid = str(m.get("id", ""))
                    text = m.get("text")
                    text = text.strip() if isinstance(text, str) else ""
                    if not text:
                        await send_error("Empty text", rid)
                    elif len(text) > tts.MAX_CHARS:
                        await send_error(f"Text too long (max {tts.MAX_CHARS} characters)", rid)
                    else:
                        cancelled.discard(rid)
                        jobs.put_nowait({"id": rid, "epoch": epoch[0], "text": text, "lang": str(m.get("lang") or "auto"),
                                         "voice": str(m.get("voice") or tts.DEFAULT_VOICE),
                                         "speed": m.get("speed", 1.0)})
                else:
                    await send_error("Unknown message type")
        except websockets.ConnectionClosed:
            pass
        finally:
            task.cancel()

    async def stream_handler(self, ws):
        if not STT_AVAILABLE:
            await ws.send(json.dumps({"type": "error", "message": STT_UNAVAILABLE_MSG}))
            await ws.close()
            return
        q = parse_qs(urlparse(ws.request.path).query)
        arg = lambda k, d="": (q.get(k) or [d])[0]  # noqa: E731
        meeting_id = arg("meeting") or f"m{int(time.time())}"
        speaker = arg("speaker", "Speaker")[:40]
        title = arg("title", "Meeting")
        lang = arg("lang").lower() or None
        if lang not in LANGUAGES:
            lang = None
        kw = [k.strip() for k in arg("keywords").split(",") if k.strip()] + self.keywords

        meeting = self.meetings.join(meeting_id, title)
        offset = time.monotonic() - meeting.t0  # channel's position in the meeting
        engine = await asyncio.to_thread(self.get_pool().get)
        loop = asyncio.get_running_loop()
        out: asyncio.Queue = asyncio.Queue()
        audio_q = engine.in_q
        timeline = SpeechTimeline()  # gate decisions for the audio sent to Whistle

        def emit(d):
            loop.call_soon_threadsafe(out.put_nowait, d)

        worker = threading.Thread(target=engine.run, args=(lang, kw, emit), daemon=True)
        worker.start()
        log.info("+ %s / %s (lang=%s)", meeting_id, speaker, lang or "auto")
        await ws.send(json.dumps({"type": "ready", "meeting": meeting_id, "file": str(meeting.path)}))

        async def sender():
            while True:
                d = await out.get()
                if d is None:
                    return
                if "error" in d:
                    await ws.send(json.dumps({"type": "error", "message": d["error"]}))
                    continue
                text = (d.get("text") or "").strip()
                if text and not confident(d):
                    probs = [round(w.get("probability", 0), 2) for w in d.get("words") or []]
                    log.info("%s/%s dropped low-confidence line %r %s", meeting_id, speaker, text, probs)
                    await ws.send(json.dumps({"type": "dropped", "speaker": speaker, "text": text}))
                    text = ""
                if text:
                    words = d.get("words") or []
                    t_start = words[0]["start"] if words else d.get("received", 0) - 1
                    t_end = words[-1]["end"] if words else d.get("received", 0)
                    text = collapse_repeats(text)
                    speech = timeline.speech_fraction(t_start, t_end)
                    reason = phantom_reason(text, speech)
                    if reason:
                        log.info("%s/%s dropped line (%s, speech %s) %r", meeting_id, speaker, reason,
                                 "?" if speech is None else f"{speech:.0%}", text)
                        await ws.send(json.dumps({"type": "dropped", "speaker": speaker, "text": text}))
                        text = ""
                if text:
                    start, end = offset + t_start, offset + t_end
                    new_line = meeting.add(speaker, start, end, text)
                    await ws.send(json.dumps(
                        {"type": "final", "speaker": speaker, "start": round(start, 2), "text": text,
                         "new_line": new_line, "language": d.get("language", "")}
                    ))
                await ws.send(json.dumps(
                    {"type": "partial", "speaker": speaker, "pending": d.get("pending", "")}
                ))

        send_task = asyncio.create_task(sender())
        buf = np.zeros(0, dtype=np.float32)
        flags: list[bool] = []  # gate decision per 100 ms frame of buf
        conditioner = AudioConditioner()
        try:
            async for msg in ws:
                if isinstance(msg, str):
                    if msg == "stop":
                        break
                    continue
                if len(msg) % 4:
                    continue
                buf = np.concatenate([buf, conditioner.process(np.frombuffer(msg, dtype="<f4"))])
                flags += conditioner.take_flags()
                while len(buf) >= CHUNK:
                    chunk, buf = buf[:CHUNK].copy(), buf[CHUNK:]
                    chunk_flags, flags = flags[:CHUNK // FRAME], flags[CHUNK // FRAME:]
                    try:
                        audio_q.put_nowait(chunk)
                        timeline.extend(chunk_flags)  # only audio Whistle actually gets
                    except queue.Full:
                        log.warning("%s/%s falling behind, dropping 1 s", meeting_id, speaker)
        except websockets.ConnectionClosed:
            pass
        finally:
            buf = np.concatenate([buf, conditioner.flush()])
            flags += conditioner.take_flags()
            st = conditioner.stats
            log.info("%s/%s gate: %d%% of audio passed as speech", meeting_id, speaker,
                     100 * st["open"] // max(1, st["frames"]))
            if len(buf):
                timeline.extend(flags)
                await asyncio.to_thread(audio_q.put, buf.copy())
            await asyncio.to_thread(audio_q.put, None)  # end of stream -> engine flushes the tail
            try:
                await asyncio.wait_for(send_task, timeout=15)
            except (asyncio.TimeoutError, websockets.ConnectionClosed):
                send_task.cancel()
            await asyncio.to_thread(worker.join, 15)
            if worker.is_alive():
                await asyncio.to_thread(engine.close)  # wedged; don't reuse
            else:
                self.get_pool().put(engine)
            self.meetings.leave(meeting)
            log.info("- %s / %s", meeting_id, speaker)


async def main() -> None:
    p = argparse.ArgumentParser(description="Local Oduo transcription server")
    p.add_argument("--host", default="127.0.0.1")
    p.add_argument("--port", type=int, default=int(os.environ.get("ODUO_PORT") or os.environ.get("WHISTLE_PORT", 47865)))
    p.add_argument("--out", type=Path, default=Path(os.environ.get("ODUO_OUT") or os.environ.get("WHISTLE_OUT") or DEFAULT_OUT))
    p.add_argument("--keywords", default="", help="comma-separated names/terms to bias toward")
    args = p.parse_args()
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(message)s", datefmt="%H:%M:%S")
    for noisy in ("httpx", "huggingface_hub", "websockets.server"):
        logging.getLogger(noisy).setLevel(logging.WARNING)

    srv = Server(args.out.expanduser(), [k.strip() for k in args.keywords.split(",") if k.strip()])
    async with serve(srv.handler, args.host, args.port, process_request=srv.process_request,
                     max_size=2**22, ping_interval=20):
        log.info("Whistle server on ws://%s:%d  ->  %s", args.host, args.port, args.out)
        stop = asyncio.get_running_loop().create_future()
        for sig in (signal.SIGTERM, signal.SIGINT):
            try:
                asyncio.get_running_loop().add_signal_handler(sig, stop.cancel)
            except NotImplementedError:  # Windows: Ctrl-C raises KeyboardInterrupt instead
                pass
        try:
            await stop
        except asyncio.CancelledError:
            pass
        finally:
            if srv.pool is not None:
                srv.pool.close()


if __name__ == "__main__":
    try:
        asyncio.run(main())
    except KeyboardInterrupt:
        pass
