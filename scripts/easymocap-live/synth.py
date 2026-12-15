"""Synthetische Stereo-Aufnahme fuer die Tests: echte Bewegung (SMPL-X-Posen von GVHMR offline, nur der
Koerper) mit zwei virtuellen Kameras, verrauschte 2D-Punkte wie von MediaPipe.

Die Wahrheit sind die Punkte BODY25 von SMPL; Rauschen in Pixeln bei 1000 Pixeln Brennweite, dazu ein Anteil
grober Ausreisser. Was echte Daten zusaetzlich haben und hier fehlt: Verdeckung, vertauschte Seiten, der
Unterschied zwischen den Punkten von MediaPipe und denen von SMPL, Zeitversatz der Kameras.
"""

from __future__ import annotations

from dataclasses import dataclass
from pathlib import Path

import numpy as np
from livefit import BODY_FROM_BODY25

ROOT = Path(__file__).resolve().parents[2]
DEFAULT_MOTION = ROOT / "data" / "gvhmr" / "beni" / "hmr4d_results.pt"
# BODY25 -> MediaPipe (33): an diesen Stellen liegt der Punkt; der Rest bleibt mit Sicherheit 0
MP_FROM_BODY25 = {
    0: 0,
    2: 12,
    3: 14,
    4: 16,
    5: 11,
    6: 13,
    7: 15,
    9: 24,
    10: 26,
    11: 28,
    12: 23,
    13: 25,
    14: 27,
    15: 5,
    16: 2,
    17: 8,
    18: 7,
    19: 31,
    21: 29,
    22: 32,
    24: 30,
}


@dataclass
class Scene:
    gt: np.ndarray  # (N, 25, 3) Punkte BODY25 im System von Kamera A
    P: np.ndarray  # (2, 3, 4)
    R: np.ndarray
    T: np.ndarray

    def body17(self, j: np.ndarray) -> np.ndarray:
        """(..., 25, 3) -> (..., 17, 3) relativ zur Mitte der Huefte (wie pts im Livebild)."""
        hip = (j[..., 9, :] + j[..., 12, :]) / 2
        return j[..., BODY_FROM_BODY25, :] - hip[..., None, :]


def look(cam: np.ndarray, target: np.ndarray) -> np.ndarray:
    """Drehung Welt (y oben) -> Kamera (x rechts, y unten, z Blickrichtung)."""
    f = target - cam
    f = f / np.linalg.norm(f)
    r = np.cross(f, [0, 1, 0])
    r /= np.linalg.norm(r)
    return np.stack([r, np.cross(f, r), f])


def scene(
    model,
    start: int = 0,
    frames: int = 600,
    angle: float = 50.0,
    distance: float = 3.5,
    motion: Path = DEFAULT_MOTION,
) -> Scene:
    import torch

    d = torch.load(motion, map_location="cpu", weights_only=False)["smpl_params_global"]
    sl = slice(start, start + frames)
    n = len(d["body_pose"][sl])
    x = np.zeros((n, 75))
    x[:, :3] = d["global_orient"][sl].numpy()
    x[:, 3:6] = d["transl"][sl].numpy()
    x[:, 6:69] = d["body_pose"][
        sl
    ].numpy()  # SMPL-X-Koerper = die ersten 21 Gelenke von SMPL
    shapes = d["betas"][sl].numpy().mean(0, keepdims=True)
    gt = model.solver.keypoints(x, shapes).reshape(n, 25, 3)  # Welt, y oben
    center = gt[:, 8].mean(0)
    cams = []
    for a in (0.0, angle):
        th = np.radians(a)
        pos = center + np.array([distance * np.sin(th), 0.3, distance * np.cos(th)])
        cams.append((look(pos, center), pos))
    (RA, CA), (RB, CB) = cams
    gtA = np.einsum("ij,nkj->nki", RA, gt - CA)
    R = RB @ RA.T
    T = RB @ (CA - CB)
    P = np.stack([np.hstack([np.eye(3), np.zeros((3, 1))]), np.hstack([R, T[:, None]])])
    return Scene(gtA, P, R, T)


class Noise:
    def __init__(self, pixels: float = 5.0, outliers: float = 0.02, seed: int = 0):
        self.rng = np.random.default_rng(seed)
        self.sigma = pixels / 1000
        self.outliers = outliers

    def view33(self, X: np.ndarray) -> np.ndarray:
        """(25, 3) Punkte einer Kamera -> (33, 3) normierte Bildpunkte wie MediaPipe, mit Sicherheit."""
        n = X[:, :2] / X[:, 2:]
        n = n + self.rng.normal(0, self.sigma, n.shape)
        bad = self.rng.random(25) < self.outliers
        n[bad] += self.rng.normal(0, 0.04, (bad.sum(), 2))
        out = np.zeros((33, 3))
        for b, m in MP_FROM_BODY25.items():
            out[m] = [n[b, 0], n[b, 1], 0.9]
        return out

    def views(self, s: Scene, k: int) -> np.ndarray:
        XA = s.gt[k]
        XB = XA @ s.R.T + s.T
        return np.stack([self.view33(XA), self.view33(XB)])


def stats(name: str, est: np.ndarray, gt: np.ndarray) -> str:
    """Fehler (mm) und Zittern (zweite Ableitung, mm pro Bild^2) der 17 Punkte."""
    err = np.linalg.norm(est - gt, axis=-1) * 1000
    acc = np.nanmean(np.linalg.norm(est[2:] - 2 * est[1:-1] + est[:-2], axis=-1)) * 1000
    acc_gt = np.nanmean(np.linalg.norm(gt[2:] - 2 * gt[1:-1] + gt[:-2], axis=-1)) * 1000
    return (
        f"{name:14s} Fehler {np.nanmean(err):5.1f} mm (p95 {np.nanpercentile(err, 95):5.1f})  "
        f"Zittern {acc:5.1f} mm/Bild² (echt {acc_gt:3.1f})"
    )
