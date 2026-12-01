"""Paragraph rule shared by the Markdown file and the live views (via "new_line" on finals).
Run: .venv/bin/python tests/test_paragraphs.py (also collected by pytest)."""

from __future__ import annotations

import datetime as dt
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "server"))
from oduo_server import Meeting  # noqa: E402


def test_new_line_rule() -> None:
    with tempfile.TemporaryDirectory() as d:
        m = Meeting(id="x", title="T", started=dt.datetime.now(), t0=0.0, path=Path(d) / "t.md")
        assert m.add("Me", 0.0, 1.5, "Hello there.") is True          # first line
        assert m.add("Me", 2.0, 3.0, "Still me.") is False            # pause 0.5 s: same paragraph
        assert m.add("Me", 6.0, 7.0, "After a pause.") is True        # pause 3 s: new paragraph
        assert m.add("Others", 7.5, 8.0, "Hi.") is True               # other speaker
        assert m.add("Me", 8.5, 9.0, "Back to me.") is True           # someone spoke in between
        long = "word " * 130 + "end."
        assert m.add("Me", 9.2, 20.0, long) is False
        assert m.add("Me", 20.5, 21.0, "Next.") is True                # > 600 chars ending a sentence
        text = (Path(d) / "t.md").read_text()
        assert text.count("**[") == 5, text


if __name__ == "__main__":
    test_new_line_rule()
    print("ok")
