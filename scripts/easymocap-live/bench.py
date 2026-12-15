"""Genauigkeit und Rechenzeit der Live-Anpassung mit synthetischen Daten (synth.py), ohne Server.

Vergleicht die reine Triangulation (was jedes Bild allein hergibt) mit LiveFit. Fehler der 17 Punkte relativ
zur Huefte, wie sie im Livebild an die Buehne gehen.

  data/tools/easymocap/.venv/bin/python scripts/easymocap-live/bench.py [--frames 1815] [--delay 3] ...
"""

from __future__ import annotations

import os

for _var in ("OPENBLAS_NUM_THREADS", "OMP_NUM_THREADS", "MKL_NUM_THREADS"):
    os.environ.setdefault(_var, "1")

import argparse
import sys
import time
import warnings
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
from livefit import LiveFit, Model, mp_to_body25
from synth import Noise, scene, stats

ROOT = Path(__file__).resolve().parents[2]

ap = argparse.ArgumentParser()
ap.add_argument(
    "--easymocap", default=str(ROOT / "data" / "tools" / "easymocap" / "EasyMocap")
)
ap.add_argument("--start", type=int, default=0)
ap.add_argument("--frames", type=int, default=1815)
ap.add_argument("--window", type=int, default=10)
ap.add_argument("--delay", type=int, default=3)
ap.add_argument("--iters", type=int, default=1)
ap.add_argument("--solver", choices=["gn", "lbfgs"], default="gn")
ap.add_argument(
    "--noise", type=float, default=5.0, help="Pixel bei 1000 Pixeln Brennweite"
)
ap.add_argument("--outlier", type=float, default=0.02)
ap.add_argument(
    "--angle", type=float, default=50.0, help="Winkel zwischen den Kameras in Grad"
)
a = ap.parse_args()
warnings.filterwarnings(
    "ignore", category=RuntimeWarning
)  # Triangulation teilt bei leeren Punkten durch 0

model = Model(a.easymocap)
s = scene(model, a.start, a.frames, a.angle)
noise = Noise(a.noise, a.outlier)
fit = LiveFit(model, window=a.window, delay=a.delay, iters=a.iters, solver=a.solver)
N = len(s.gt)
tri = np.full((N, 25, 3), np.nan)
out: dict[int, np.ndarray] = {}
ms = []
for k in range(N):
    kp = np.stack([mp_to_body25(v) for v in noise.views(s, k)])
    t0 = time.perf_counter()
    res = fit.push(k * 1000 / 30, kp, s.P)
    ms.append(1000 * (time.perf_counter() - t0))
    if fit.t and fit.t[-1] == k * 1000 / 30:
        k3 = fit.kp3d[-1]
        tri[k] = np.where(k3[:, 3:] > 0, k3[:, :3], np.nan)
    if res["state"] == "pose":
        out[round(res["t"] * 30 / 1000)] = res["joints"]

idx = sorted(out)
G = s.body17(s.gt)
print(
    f"{N} Bilder, Rauschen {a.noise} px, Ausreisser {a.outlier:.0%}, Kameras {a.angle}° auseinander, "
    f"{a.solver}, Fenster {a.window}, Verzögerung {a.delay}, Schritte {a.iters}"
)
print(stats("Triangulation", s.body17(tri), G))
print(stats("LiveFit", s.body17(np.stack([out[i] for i in idx])), G[idx]))
ms_ = np.array(ms[20:])
print(
    f"Rechenzeit {ms_.mean():.1f} ms (p95 {np.percentile(ms_, 95):.1f}, max {ms_.max():.1f})"
)
