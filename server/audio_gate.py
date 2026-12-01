"""Per-channel audio conditioning before Whistle.

* Soft noise gate: 100 ms frames close to the channel's background noise floor
  are turned down by 25 dB, so faint background sounds and voices don't turn
  into phantom phrases like "Vielen Dank". (Muting them completely, or adding
  automatic gain, made accuracy worse in tests; both remain as options.)

Timing is preserved: every input sample produces one output sample.
"""

from __future__ import annotations

from collections import deque

import numpy as np

FRAME = 1600  # 100 ms at 16 kHz


def _db(x: float) -> float:
    return 20 * np.log10(max(x, 1e-9))


class AudioConditioner:
    def __init__(
        self,
        open_above_floor_db: float = 6.0,   # gate opens this far above the noise floor
        min_open_db: float = -66.0,         # ... and never below this absolute RMS level
        hangover_frames: int = 4,           # keep open 400 ms after speech
        preroll_frames: int = 2,            # and 200 ms before it
        target_rms_db: float = -24.0,       # speech level the gain aims for
        max_gain_db: float = 0.0,           # auto gain off: it didn't improve accuracy in tests
        closed_db: float | None = 25.0,     # attenuate background by this many dB (None = mute)
    ):
        self.closed = 0.0 if closed_db is None else 10 ** (-abs(closed_db) / 20)
        self.open_above = 10 ** (open_above_floor_db / 20)
        self.min_open = 10 ** (min_open_db / 20)
        self.hang = hangover_frames
        self.pre = preroll_frames
        self.target = 10 ** (target_rms_db / 20)
        self.max_gain = 10 ** (max_gain_db / 20)
        self.history: deque[float] = deque(maxlen=200)  # 20 s of frame RMS
        self.speech_rms = None
        self.gain = 1.0
        self.hold = 0
        self.pending: deque[tuple[np.ndarray, bool]] = deque()  # pre-roll delay line
        self.rest = np.zeros(0, np.float32)
        self.stats = {"frames": 0, "open": 0}

    def noise_floor(self) -> float:
        if len(self.history) < 10:
            return 1e-4  # -80 dB until we know better
        return float(np.percentile(self.history, 10))

    def process(self, x: np.ndarray) -> np.ndarray:
        """Returns conditioned audio (same total length over time, delayed by the pre-roll)."""
        buf = np.concatenate([self.rest, x.astype(np.float32)])
        n = len(buf) // FRAME * FRAME
        self.rest = buf[n:]
        out = []
        for i in range(0, n, FRAME):
            f = buf[i:i + FRAME]
            rms = float(np.sqrt(np.mean(f * f)) + 1e-12)
            self.history.append(rms)
            speech = rms > max(self.noise_floor() * self.open_above, self.min_open)
            if speech:
                # Track speech loudness (fast attack, slow release) for the gain.
                self.speech_rms = rms if self.speech_rms is None else (
                    max(rms, self.speech_rms * 0.98) if rms > self.speech_rms else 0.95 * self.speech_rms + 0.05 * rms)
                want = min(self.max_gain, max(1.0, self.target / self.speech_rms))
                self.gain += 0.2 * (want - self.gain)
                self.hold = self.hang
                # Open the pre-roll frames already queued.
                self.pending = deque((pf, True) for pf, _ in self.pending)
            elif self.hold > 0:
                self.hold -= 1
                speech = True
            self.pending.append((f, speech))
            while len(self.pending) > self.pre:
                pf, keep = self.pending.popleft()
                self.stats["frames"] += 1
                if keep:
                    self.stats["open"] += 1
                    out.append(np.clip(pf * self.gain, -1, 1))
                else:
                    out.append((pf * self.closed).astype(np.float32))
        return np.concatenate(out) if out else np.zeros(0, np.float32)

    def flush(self) -> np.ndarray:
        out = [np.clip(pf * self.gain, -1, 1) if keep else np.zeros(FRAME, np.float32) for pf, keep in self.pending]
        self.pending.clear()
        tail = self.rest * self.gain if self.hold > 0 else np.zeros_like(self.rest)
        self.rest = np.zeros(0, np.float32)
        return np.concatenate(out + [tail]).astype(np.float32) if out or len(tail) else np.zeros(0, np.float32)
