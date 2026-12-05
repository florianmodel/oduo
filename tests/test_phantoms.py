"""Phantom lines Whistle writes over silence ("Vielen Dank.") are dropped; real speech is kept.
Run: .venv/bin/python tests/test_phantoms.py (also collected by pytest)."""

from __future__ import annotations

import sys
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "server"))
from audio_gate import FRAME, SAMPLE_RATE, AudioConditioner, SpeechTimeline  # noqa: E402
from oduo_server import collapse_repeats, phantom_reason  # noqa: E402


def _run_gate(audio: np.ndarray) -> SpeechTimeline:
    """Feeds audio in 20 ms packets like the clients do; returns the timeline of what came out."""
    g, t, out = AudioConditioner(), SpeechTimeline(), 0
    for i in range(0, len(audio), 320):
        out += len(g.process(audio[i:i + 320]))
        t.extend(g.take_flags())
    out += len(g.flush())
    t.extend(g.take_flags())
    assert len(t.frames) == -(-out // FRAME), "one flag per output frame"
    return t


def test_gate_timeline_marks_speech_and_silence() -> None:
    rng = np.random.default_rng(0)
    s = SAMPLE_RATE
    hiss = lambda n: (rng.standard_normal(n) * 10 ** (-70 / 20)).astype(np.float32)  # -70 dB room
    tone = lambda n: (0.05 * np.sin(np.arange(n) * 2 * np.pi * 220 / s)).astype(np.float32)  # ~-29 dB "voice"
    # 30 s near-silence, 5 s speech, 120 s near-silence (the gate's floor adapts to the silence).
    audio = np.concatenate([hiss(30 * s), tone(5 * s) + hiss(5 * s), hiss(120 * s)])
    t = _run_gate(audio)
    assert t.speech_fraction(31, 34) == 1.0
    assert t.speech_fraction(5, 25) == 0.0
    assert t.speech_fraction(60, 150) == 0.0       # long silence stays closed
    assert t.speech_fraction(2000, 2001) is None   # beyond the audio: unknown


def test_quiet_noise_below_absolute_level_is_not_speech() -> None:
    # Digital silence then faint -60 dB noise: above the adapted floor, but under the -55 dB minimum.
    s = SAMPLE_RATE
    rng = np.random.default_rng(1)
    audio = np.concatenate([np.zeros(30 * s, np.float32),
                            (rng.standard_normal(20 * s) * 10 ** (-60 / 20)).astype(np.float32)])
    assert _run_gate(audio).speech_fraction(30, 50) == 0.0


def test_phantom_reason() -> None:
    # Over silence everything goes; over speech real lines stay.
    assert phantom_reason("Vielen Dank.", 0.0) == "no speech"
    assert phantom_reason("Wie geht's dir?", 0.1) == "no speech"
    assert phantom_reason("Wie geht's dir?", 0.6) is None
    # Known phantom phrases need clearly more speech; a real one at the end of a call survives.
    assert phantom_reason("Vielen Dank.", 0.5) == "phantom phrase"
    assert phantom_reason("Thank you.", 0.5) == "phantom phrase"
    assert phantom_reason("Vielen Dank.", 1.0) is None
    assert phantom_reason("Vielen Dank, das hilft mir sehr.", 0.5) is None  # not only the phrase
    # Subtitle credits are never meeting speech.
    assert phantom_reason("Untertitel im Auftrag des ZDF, 2020", 1.0) == "subtitle credit"
    assert phantom_reason("Untertitel der Amara.org-Community", None) == "subtitle credit"
    # No timing information: keep.
    assert phantom_reason("Vielen Dank.", None) is None


def test_collapse_repeats() -> None:
    assert collapse_repeats("Vielen Dank. Vielen Dank. Vielen Dank.") == "Vielen Dank."
    assert collapse_repeats("Vielen Dank. vielen dank!") == "Vielen Dank."
    assert collapse_repeats("Ja. Okay. Ja.") == "Ja. Okay. Ja."
    assert collapse_repeats("Hallo, hallo.") == "Hallo, hallo."


if __name__ == "__main__":
    test_gate_timeline_marks_speech_and_silence()
    test_quiet_noise_below_absolute_level_is_not_speech()
    test_phantom_reason()
    test_collapse_repeats()
    print("ok")
