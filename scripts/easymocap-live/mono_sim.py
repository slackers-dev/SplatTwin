"""LiveFitMono auf einer Aufnahme so rechnen, wie es live liefe (Bild fuer Bild), fuer varianten_video.py.

Braucht den Ordner von scripts/gvhmr-stream/easymocap_mono.py: annots/ (Punkte von MediaPipe wie fuer
EasyMocap), cache_spin/ (SPIN pro Bild, von EasyMocap offline schon pro Bild einzeln gerechnet, also genau das,
was live pro Bild anfiele) und intri.yml. Ergebnis: joints25_live.npz (BODY25 im System der Kamera, Bild t
mit `delay` Bildern Verzoegerung gerechnet) und Rechenzeit pro Bild ohne SPIN.

  data/tools/easymocap/.venv/bin/python scripts/easymocap-live/mono_sim.py [data/easymocap/beni-mono]
"""

from __future__ import annotations

import os

for _var in ("OPENBLAS_NUM_THREADS", "OMP_NUM_THREADS", "MKL_NUM_THREADS"):
    os.environ.setdefault(_var, "1")

import argparse
import json
import sys
import warnings
from pathlib import Path

import numpy as np

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
sys.path.insert(0, str(HERE))
from livefit import Model
from livefit_mono import LiveFitMono

ap = argparse.ArgumentParser()
ap.add_argument(
    "ordner", type=Path, nargs="?", default=ROOT / "data" / "easymocap" / "beni-mono"
)
ap.add_argument("--window", type=int, default=10)
ap.add_argument("--delay", type=int, default=3)
ap.add_argument("--fps", type=float, default=30.0)
ap.add_argument(
    "--easymocap", default=str(ROOT / "data" / "tools" / "easymocap" / "EasyMocap")
)
a = ap.parse_args()
warnings.filterwarnings("ignore")

import cv2

fs = cv2.FileStorage(str(a.ordner / "intri.yml"), cv2.FILE_STORAGE_READ)
cam = fs.getNode("names").at(0).string()
K = fs.getNode(f"K_{cam}").mat()
Kinv = np.linalg.inv(K)
start = (
    int(np.load(a.ordner / "joints25.npz")["start"])
    if (a.ordner / "joints25.npz").exists()
    else 0
)

model = Model(a.easymocap)
fit = LiveFitMono(model, window=a.window, delay=a.delay)
anns = sorted((a.ordner / "annots" / cam).glob("*.json"))
N = len(anns)
out = np.full((N, 25, 3), np.nan)
ms = []
index = {}
for k, f in enumerate(anns):
    p = json.loads(f.read_text())["annots"][0]
    kp = np.array(p["keypoints"], np.float64)
    kn = kp.copy()
    kn[:, :2] = (np.c_[kp[:, :2], np.ones(25)] @ Kinv.T)[:, :2]
    s = json.loads((a.ordner / "cache_spin" / cam / f.name).read_text())[0]
    spin = {
        key: np.array(s[key]).reshape(-1) for key in ("poses", "shapes", "Rh", "Th")
    }
    t = k * 1000 / a.fps
    index[t] = k
    res = fit.push(t, kn, spin)
    if "ms" in res:
        ms.append(res["ms"])
    if res["state"] == "pose":
        out[index[res["t"]]] = res["joints"]
    if k % 200 == 0:
        print(f"  Bild {k}/{N}", flush=True)
ms_ = np.array(ms[20:])
np.savez_compressed(
    a.ordner / "joints25_live.npz",
    joints=out,
    start=start,
    fps=a.fps,
    delay=a.delay,
    ms=ms_,
)
print(
    f"{a.ordner / 'joints25_live.npz'}: {np.isfinite(out[:, 0, 0]).sum()} von {N} Posen"
)
print(
    f"Rechenzeit pro Bild ohne SPIN: Median {np.median(ms_):.1f} ms, p95 {np.percentile(ms_, 95):.1f} ms"
)
