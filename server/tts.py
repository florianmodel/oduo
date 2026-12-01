"""Local read-aloud engine: Supertonic 3 (ONNX, CPU). Used by the /speak endpoint.

Text never leaves the machine and is never logged here (only lengths/durations).
`python server/tts.py --download` fetches the model weights (setup scripts call it).
"""

from __future__ import annotations

import io
import logging
import os
import sys
import threading
import time
import wave
from pathlib import Path

log = logging.getLogger("oduo.tts")

REPO_ID = "supertone-oss-archive/supertonic-3"
REVISION = "aafc6e32416a594460b32413efc49d7fe4ce6d46"
SAMPLE_RATE = 44_100
VOICES = ["F1", "F2", "F3", "F4", "F5", "M1", "M2", "M3", "M4", "M5"]
DEFAULT_VOICE = "F1"
LANGS = ["ar", "bg", "cs", "da", "de", "el", "en", "es", "et", "fi", "fr", "hi", "hr", "hu", "id", "it",
         "ja", "ko", "lt", "lv", "nl", "pl", "pt", "ro", "ru", "sk", "sl", "sv", "tr", "uk", "vi"]
MAX_CHARS = 2000
UPSTREAM_SPEED = 1.05  # the model's own default; contract speed 1.0 maps to this
SILENCE_S = 0.15

_REQUIRED = ["onnx/duration_predictor.onnx", "onnx/text_encoder.onnx", "onnx/vector_estimator.onnx",
             "onnx/vocoder.onnx", "onnx/tts.json", "onnx/unicode_indexer.json"] + \
            [f"voice_styles/{v}.json" for v in VOICES]


def available() -> bool:
    """True when onnxruntime can be imported (cheap check for /health)."""
    import importlib.util
    return importlib.util.find_spec("onnxruntime") is not None


def model_dir() -> Path:
    return Path(os.environ.get("ODUO_TTS_MODEL_DIR") or Path.home() / ".cache" / "oduo" / "supertonic-3").expanduser()


def _present(d: Path) -> bool:
    return all((d / f).is_file() for f in _REQUIRED)


def ensure_model() -> Path:
    d = model_dir()
    if _present(d):
        return d
    from huggingface_hub import snapshot_download

    log.info("downloading the read-aloud model (~380 MB, one time) to %s", d)
    d.mkdir(parents=True, exist_ok=True)
    snapshot_download(REPO_ID, revision=REVISION, allow_patterns=["onnx/*", "voice_styles/*"], local_dir=str(d))
    if not _present(d):
        raise RuntimeError("read-aloud model download incomplete")
    return d


def normalize_lang(lang: str | None) -> str:
    lang = (lang or "").strip().lower().split("-")[0].split("_")[0]
    return lang if lang in LANGS else "na"


def wav_bytes(samples, sample_rate: int = SAMPLE_RATE) -> bytes:
    import numpy as np

    pcm = (np.clip(samples, -1.0, 1.0) * 32767.0).astype("<i2")
    buf = io.BytesIO()
    with wave.open(buf, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(sample_rate)
        w.writeframes(pcm.tobytes())
    return buf.getvalue()


class Synthesizer:
    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._tts = None
        self._styles: dict[str, object] = {}
        self.steps = max(1, int(os.environ.get("ODUO_TTS_STEPS") or 8))

    @property
    def loaded(self) -> bool:
        return self._tts is not None

    def load(self) -> None:
        with self._lock:
            self._load_locked()

    def _load_locked(self) -> None:
        if self._tts is not None:
            return
        d = ensure_model()
        import supertonic_helper as h

        t0 = time.monotonic()
        self._tts = h.load_text_to_speech(str(d / "onnx"))
        log.info("read-aloud model loaded in %.2fs", time.monotonic() - t0)

    def _style(self, voice: str):
        if voice not in self._styles:
            import supertonic_helper as h

            self._styles[voice] = h.load_voice_style([str(model_dir() / "voice_styles" / f"{voice}.json")])
        return self._styles[voice]

    def synthesize(self, text: str, lang: str = "na", voice: str = DEFAULT_VOICE, speed: float = 1.0):
        """Returns (wav_bytes, duration_seconds). Blocking; call from a worker thread."""
        lang = normalize_lang(lang)
        voice = voice if voice in VOICES else DEFAULT_VOICE
        try:
            speed = float(speed)
        except (TypeError, ValueError):
            speed = 1.0
        speed = min(2.0, max(0.5, speed))
        with self._lock:
            self._load_locked()
            t0 = time.monotonic()
            wav, dur = self._tts(text, lang, self._style(voice), self.steps,
                                 speed=speed * UPSTREAM_SPEED, silence_duration=SILENCE_S)
            samples = wav[0][: int(SAMPLE_RATE * float(dur[0]))] if len(wav) else wav
            data = wav_bytes(samples)
            seconds = len(samples) / SAMPLE_RATE
            took = time.monotonic() - t0
        log.info("synthesized %d chars (%s/%s) -> %.2fs audio in %.2fs", len(text), lang, voice, seconds, took)
        return data, seconds


synth = Synthesizer()


if __name__ == "__main__":
    logging.basicConfig(level=logging.INFO, format="%(message)s")
    if "--download" in sys.argv:
        try:
            print(f"Read-aloud model ready: {ensure_model()}")
        except Exception as e:  # noqa: BLE001
            print(f"Read-aloud model download failed: {e}", file=sys.stderr)
            sys.exit(1)
    else:
        print("usage: tts.py --download")
