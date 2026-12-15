"""Kuenstliche Aufnahme mit drei Kameras, um auswerten.py ohne echte Aufnahme zu pruefen.

Bewegung aus GVHMR offline (wie scripts/easymocap-live/synth.py), Kameras A vorne, B 50° links, C 50° rechts.
MediaPipe mit einer Kamera wird nachgemacht: richtige Pose, aber die Tiefe (z in A) mit langsam schwankendem
Faktor und Rauschen. GVHMR wird nachgemacht: die echten Posen im System von A mit etwas Rauschen.

  data/tools/easymocap/.venv/bin/python scripts/vergleich-3kam/testdaten.py <ordner> [--frames 600]
  data/tools/easymocap/.venv/bin/python scripts/vergleich-3kam/auswerten.py <ordner> --gvhmr <ordner>/posen_d10.npz
"""

from __future__ import annotations

import os

for _var in ("OPENBLAS_NUM_THREADS", "OMP_NUM_THREADS", "MKL_NUM_THREADS"):
    os.environ.setdefault(_var, "1")

import argparse
import json
import sys
from pathlib import Path

import cv2
import numpy as np

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
sys.path.insert(0, str(HERE.parent / "easymocap-live"))
from livefit import Model
from synth import DEFAULT_MOTION, MP_FROM_BODY25, Noise, look

ap = argparse.ArgumentParser()
ap.add_argument("ordner", type=Path)
ap.add_argument("--frames", type=int, default=600)
ap.add_argument("--noise", type=float, default=5.0)
ap.add_argument("--angle", type=float, default=50.0)
a = ap.parse_args()
a.ordner.mkdir(parents=True, exist_ok=True)

import torch

model = Model(str(ROOT / "data" / "tools" / "easymocap" / "EasyMocap"))
g = torch.load(DEFAULT_MOTION, map_location="cpu", weights_only=False)[
    "smpl_params_global"
]
n = min(a.frames, len(g["body_pose"]))
x = np.zeros((n, 75))
x[:, :3] = g["global_orient"][:n].numpy()
x[:, 3:6] = g["transl"][:n].numpy()
x[:, 6:69] = g["body_pose"][:n].numpy()
betas = g["betas"][:n].numpy().mean(0, keepdims=True)
gt = model.solver.keypoints(x, betas).reshape(n, 25, 3)  # Welt, y oben
center = gt[:, 8].mean(0)

cams = []
for ang in (0.0, a.angle, -a.angle):
    th = np.radians(ang)
    pos = center + np.array([3.5 * np.sin(th), 0.3, 3.5 * np.cos(th)])
    cams.append((look(pos, center), pos))
RA, CA = cams[0]
R = np.stack([Rv @ RA.T for Rv, _ in cams])
T = np.stack([Rv @ (CA - Cv) for Rv, Cv in cams])
gtA = np.einsum("ij,nkj->nki", RA, gt - CA)

noise = Noise(a.noise, 0.02)
f, w, h = 1000.0, 1280, 720
K = np.array([[f, 0, w / 2], [0, f, h / 2], [0, 0, 1]])
kp = np.zeros((3, n, 33, 3))
for v in range(3):
    for k in range(n):
        kp[v, k] = noise.view33(gtA[k] @ R[v].T + T[v])
px = kp.copy()
px[..., :2] = kp[..., :2] * f + [w / 2, h / 2]

# MediaPipe mit einer Kamera: Tiefe falsch skaliert und verrauscht, Rest richtig
rng = np.random.default_rng(1)
rel = gtA - (gtA[:, 9] + gtA[:, 12])[:, None] / 2
depth_scale = 0.6 + 0.3 * np.sin(np.arange(n) / 40)[:, None]
mono = rel.copy()
mono[..., 2] = rel[..., 2] * depth_scale + rng.normal(0, 0.04, rel[..., 2].shape)
world = np.full((n, 33, 3), np.nan)
for b, m in MP_FROM_BODY25.items():
    world[:, m] = mono[:, b]

np.savez_compressed(
    a.ordner / "punkte.npz",
    t=np.arange(n) / 30.0,
    kp=kp,
    px=px,
    world=world,
    K=np.stack([K] * 3),
    dist=np.zeros((3, 5)),
    R=R,
    T=T,
    size=np.array([[w, h]] * 3),
    scale=np.ones(3),
    offset=np.zeros(3),
    mp_ms=np.array([25.0, 25.0, 25.0]),
    board_t=np.array([]),
    fps=30.0,
)
meta = {
    "videos": {},
    "zeitabgleich": {"art": "kuenstlich"},
    "versatz_s": {"a": 0, "b": 0, "c": 0},
    "linsen_rest_px": {},
    "lage_rest_px": {},
    "bilder": n,
}
(a.ordner / "vorbereitung.json").write_text(json.dumps(meta, indent=2))

# GVHMR nachgemacht: Drehung des Koerpers ins System von A, Posen mit Rauschen
go = np.stack([cv2.Rodrigues(RA @ cv2.Rodrigues(r)[0])[0].reshape(3) for r in x[:, :3]])
body = x[:, 6:69] + rng.normal(0, 0.03, x[:, 6:69].shape)
np.savez_compressed(
    a.ordner / "posen_d10.npz",
    incam_global_orient=go.astype(np.float32),
    incam_body_pose=body.astype(np.float32),
    incam_betas=np.repeat(betas, n, 0).astype(np.float32),
    incam_transl=np.zeros((n, 3), np.float32),
    fps=30.0,
)
print(f"{a.ordner}: {n} Bilder, drei Kameras, punkte.npz und posen_d10.npz")
