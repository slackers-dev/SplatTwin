import base64
import json
from pathlib import Path

import pytest

from splattwin.io.live_frame import LiveFrame, encode_frame
from splattwin.server.stage import frame_ok

FIXTURES = Path(__file__).parents[2] / "app/Kit/Tests/fixtures-gen/live-frames.json"
CASES = json.loads(FIXTURES.read_text())["cases"]


def from_json(d: dict) -> LiveFrame:
    face = d["face"]
    return LiveFrame(
        t=d["t"],
        pts=d["pts"],
        pos=tuple(d["pos"]),
        height=d["height"],
        upper=d["upper"],
        mirror=d["mirror"],
        hands=d["hands"],
        face_q=face["q"] if face else None,
        jaw=face["jaw"] if face else 0.0,
    )


@pytest.mark.parametrize("case", CASES, ids=[c["name"] for c in CASES])
def test_same_bytes_as_typescript(case):
    """Dieselben Bytes wie web/src/live/protocol.ts (und der Swift-Port)."""
    data = encode_frame(from_json(case["input"]))
    assert data == base64.b64decode(case["base64"])
    assert frame_ok(data)


def test_missing_points_and_hands():
    data = encode_frame(LiveFrame(t=1.0, pts=[(0.0, 0.1, 0.2)] * 12, hands={"Left": [(0, 0, 0)] * 20}))
    assert frame_ok(data)
    assert len(data) == 16 + 4 * 6  # nur Nase, Ohren, linke Schulter; die Hand mit 20 Punkten faellt weg
