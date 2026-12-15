"""Synthetische Erkennung beider Kameras fuer den Swift-Test EasymocapLiveTests (wie PoseFrame der App).

Bildpunkte 0..1 mit Lochkamera (Brennweite f in Bildhoehen, Bild 16:9), Weltpunkte relativ zur Mitte der
Huefte in Achsen der jeweiligen Kamera wie MediaPipe. Kamera B nimmt 10 ms vor A auf (die Sitzung muss B auf
die Zeit von A umrechnen). Dazu die Stereo-Pose und die Wahrheit (17 Punkte relativ zur Huefte).

  data/tools/easymocap/.venv/bin/python scripts/easymocap-live/fixture.py   ->  data/easymocap/synth-stereo.json
"""

from __future__ import annotations

import json
import sys
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
from livefit import Model
from synth import MP_FROM_BODY25, ROOT, scene

FOCAL = 1.2  # Bildhoehen
ASPECT = 16 / 9
OFFSET_B = 0.010  # s


def detection(X: np.ndarray, rng) -> tuple[list, list]:
    """(25, 3) Punkte einer Kamera -> 33 Bildpunkte (x, y, vis) und 33 Weltpunkte (x, y, z, vis)."""
    n = X[:, :2] / X[:, 2:] + rng.normal(0, 0.004, (25, 2))
    hip = (X[9] + X[12]) / 2
    img = [[0.0, 0.0, 0.0] for _ in range(33)]
    world = [[0.0, 0.0, 0.0, 0.0] for _ in range(33)]
    for b, m in MP_FROM_BODY25.items():
        img[m] = [n[b, 0] * FOCAL / ASPECT + 0.5, n[b, 1] * FOCAL + 0.5, 0.9]
        world[m] = [*(X[b] - hip), 0.9]
    return img, world


def main() -> None:
    model = Model(str(ROOT / "data" / "tools" / "easymocap" / "EasyMocap"))
    s = scene(model, 300, 301)
    rng = np.random.default_rng(1)
    frames = []
    for k in range(300):
        XA = s.gt[k]
        # B 10 ms frueher: zwischen den Bildern k-1 und k der Wahrheit
        w = 1 - OFFSET_B * 30
        XB_w = s.gt[k] * w + s.gt[max(k - 1, 0)] * (1 - w)
        XB = XB_w @ s.R.T + s.T
        ia, wa = detection(XA, rng)
        ib, wb = detection(XB, rng)
        frames.append(
            {
                "t": k / 30,
                "a": {"image": ia, "world": wa},
                "b": {"t": k / 30 - OFFSET_B, "image": ib, "world": wb},
            }
        )
    out = ROOT / "data" / "easymocap" / "synth-stereo.json"
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(
        json.dumps(
            {
                "focal": FOCAL,
                "aspect": ASPECT,
                "R": s.R.reshape(-1).round(9).tolist(),
                "T": s.T.round(9).tolist(),
                "truth": s.body17(s.gt[:300]).round(5).tolist(),
                "frames": frames,
            }
        )
    )
    print(f"geschrieben: {out} ({len(frames)} Bilder)")


if __name__ == "__main__":
    main()
