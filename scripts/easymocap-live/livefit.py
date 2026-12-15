"""EasyMocap live mit zwei Kameras (Entscheidung 0019): Triangulation und SMPL-Anpassung im gleitenden Fenster.

Wie apps/demo/mv1p.py von EasyMocap (Triangulation mit simple_recon_person und Pruefung des
Reprojektionsfehlers, Form mit optimizeShape, Pose mit den Termen von optimizePose3D), aber pro Bild statt
ueber die ganze Aufnahme: Jedes neue Bild kommt hinten ins Fenster und startet bei der Pose des letzten
Bildes, dann rechnet ein Schritt Gauss-Newton (gauss_newton.py) das ganze Fenster nach. Zurueck geht das
Bild `delay` Bilder vor dem neuesten: Die Glaettung sieht so etwas Zukunft.

Koordinaten: Kamera A (x nach rechts, y nach unten, z in Blickrichtung, Meter). Die Bildpunkte kommen
normiert und entzerrt (n = K^-1 * Pixel), darum P_A = [I | 0] und P_B = [R | T] mit x_B = R x_A + T wie
StereoPose der Mac-App.
"""

from __future__ import annotations

import sys
import time
from functools import partial
from pathlib import Path

import numpy as np
from gauss_newton import WindowSolver

# MediaPipe (33) -> OpenPose BODY25 wie easymocap/estimator/mediapipe_wrapper.py; Hals und Mitte der Huefte
# werden dort gemittelt (siehe mp_to_body25)
OPENPOSE25_IN_33 = [
    0,
    0,
    12,
    14,
    16,
    11,
    13,
    15,
    0,
    24,
    26,
    28,
    23,
    25,
    27,
    5,
    2,
    8,
    7,
    31,
    31,
    29,
    32,
    32,
    30,
]
# BODY25 -> die 17 Punkte des Livebilds (BODY in web/src/live/protocol.ts: MediaPipe 0, 7, 8, 11, 12, 13, 14,
# 15, 16, 23, 24, 25, 26, 27, 28, 31, 32)
BODY_FROM_BODY25 = [0, 18, 17, 5, 2, 6, 3, 7, 4, 12, 9, 13, 10, 14, 11, 19, 22]
# Rumpf fuer den Startwert der Drehung (Hals, Schultern, Mitte der Huefte, Hueften)
TORSO = [1, 2, 5, 8, 9, 12]
# Weniger triangulierte Punkte: kein Koerper (verloren)
MIN_JOINTS = 8
# Nach so vielen Bildern die Form neu anpassen, danach bleibt sie
SHAPE_AT = (1, 15, 60)


def mp_to_body25(kp33: np.ndarray) -> np.ndarray:
    """(33, 3) x, y, Sicherheit -> (25, 3) wie mediapipe_wrapper.get_body. Die kleinen Zehen hat MediaPipe
    nicht (dort doppelt die Fussspitze): Sicherheit 0, sonst zaehlte die Fussspitze doppelt."""
    out = kp33[OPENPOSE25_IN_33].copy()
    out[1, :2] = kp33[[11, 12], :2].mean(0)
    out[1, 2] = kp33[[11, 12], 2].min()
    out[8, :2] = kp33[[23, 24], :2].mean(0)
    out[8, 2] = kp33[[23, 24], 2].min()
    out[[20, 23], 2] = 0
    return out


def kabsch(src: np.ndarray, dst: np.ndarray) -> tuple[np.ndarray, np.ndarray]:
    """R, t mit dst ~ R src + t (beide (n, 3))."""
    cs, cd = src.mean(0), dst.mean(0)
    u, _, vt = np.linalg.svd((src - cs).T @ (dst - cd))
    d = np.sign(np.linalg.det(vt.T @ u.T))
    r = vt.T @ np.diag([1, 1, d]) @ u.T
    return r, cd - r @ cs


class Model:
    """Koerpermodell, Gewichte und Loeser von EasyMocap; einmal laden, fuer alle Verbindungen."""

    def __init__(self, easymocap: str, device: str = "cpu"):
        sys.path.insert(0, str(Path(easymocap).resolve()))
        import torch
        from easymocap.dataset import CONFIG
        from easymocap.mytools import simple_recon_person
        from easymocap.pipeline.weight import load_weight_pose, load_weight_shape
        from easymocap.pyfitting import optimize_simple
        from easymocap.smplmodel import load_model

        self.torch = torch
        self.recon = simple_recon_person
        self.optimize_shape = optimize_simple.optimizeShape
        self.optimize_simple = optimize_simple
        self.body = load_model(
            gender="neutral",
            model_type="smpl",
            skel_type="body25",
            device=torch.device(device),
            model_path=str(Path(easymocap) / "data" / "smplx"),
        )
        # Form nur aus den Gliedern ohne Nase und Hals, wie smpl_from_keypoints3d2d
        self.kintree = CONFIG["body15"]["kintree"][1:]
        self.w_shape = load_weight_shape("smpl", {})
        self.w_pose = load_weight_pose("smpl", {})
        self.solver = WindowSolver(self.body, self.w_pose, torch)

    def joints(self, x: np.ndarray, shapes: np.ndarray) -> np.ndarray:
        """Ein Bild (75) -> 25 Punkte BODY25 (Kamera A)."""
        return self.solver.keypoints(x[None], shapes)[0].reshape(25, 3)


class LiveFit:
    """Anpassung einer Person ueber ein gleitendes Fenster, eine pro Verbindung. Nicht threadsicher."""

    def __init__(
        self,
        model: Model,
        window: int = 10,
        delay: int = 3,
        iters: int = 1,
        repro_max: float = 0.04,
        gap: float = 0.5,
        solver: str = "gn",
        lbfgs_steps: int = 3,
    ):
        """repro_max: groesster Reprojektionsfehler normiert (0.04 = 40 Pixel bei 1000 Pixeln Brennweite);
        gap: so lange ohne Koerper (s), dann beginnt das Fenster neu. solver "lbfgs" rechnet zum Vergleich
        mit optimizePose3D von EasyMocap selbst (lbfgs_steps Schritte), live zu langsam."""
        self.m = model
        self.window, self.delay, self.iters = (
            window,
            max(0, min(delay, window - 1)),
            iters,
        )
        self.repro_max, self.gap, self.solver = repro_max, gap, solver
        self.lbfgs_steps = lbfgs_steps
        self.shapes = np.zeros((1, 10), np.float64)
        self.shape_kp: list[np.ndarray] = []
        self.reset()

    def reset(self) -> None:
        self.t: list[float] = []
        self.kp3d: list[np.ndarray] = []
        self.X: np.ndarray | None = None
        self.prev: dict | None = None
        self.last_t: float | None = None

    # MARK: Schritte

    def triangulate(self, kp2d: np.ndarray, P: np.ndarray) -> np.ndarray:
        """kp2d (V, 25, 3) normiert, P (V, 3, 4) -> (25, 4) mit Sicherheit. Punkte mit grossem
        Reprojektionsfehler fallen in der betroffenen Kamera weg (wie check_repro_error in mv1p.py)."""
        kp2d = kp2d.copy()
        k3d, repro = self.m.recon(kp2d, P)
        conf = (k3d[None, :, 3:] > 0) * (kp2d[..., 2:] > 0)
        dist = np.linalg.norm((repro[..., :2] - kp2d[..., :2]) * conf, axis=-1)
        bad = dist > self.repro_max
        if bad.any():
            kp2d[bad, 2] = 0
            k3d, _ = self.m.recon(kp2d, P)
        return k3d

    def fit_shape(self) -> None:
        init = self.m.body.init_params(nFrames=1)
        kp = np.stack(self.shape_kp).astype(np.float32)
        self.shapes = self.m.optimize_shape(
            self.m.body, init, kp, self.m.w_shape, self.m.kintree
        )["shapes"]
        self.shapes = self.shapes.astype(np.float64)
        self.prev = None  # haengt an der alten Form

    def init_frame(self, k3d: np.ndarray) -> np.ndarray:
        """Startwert fuer ein Bild ohne Vorgaenger: Ruhehaltung, gedreht und verschoben auf den Rumpf."""
        x = np.zeros(75)
        rest = self.m.joints(x, self.shapes)
        use = [j for j in TORSO if k3d[j, 3] > 0]
        if len(use) >= 3:
            import cv2

            r, t = kabsch(rest[use], k3d[use, :3])
            x[:3] = cv2.Rodrigues(r)[0].reshape(3)
            x[3:6] = t  # das Modell dreht um den Ursprung und verschiebt dann
        return x

    def _fit(self, kp: np.ndarray, new: bool) -> None:
        if self.solver == "gn":
            iters = (
                max(self.iters, 5) if new else self.iters
            )  # neuer Start: weiter weg vom Ziel
            self.X, _ = self.m.solver.solve(
                self.X, kp, self.shapes, self.prev, iters=iters
            )
            return
        # Vergleich: optimizePose3D von EasyMocap mit wenigen Schritten von LBFGS
        os_ = self.m.optimize_simple
        from easymocap.pipeline.config import Config
        from easymocap.pyfitting.optimize import FittingMonitor

        torch = self.m.torch
        os_.FittingMonitor = partial(
            FittingMonitor, maxiters=self.lbfgs_steps, ftol=1e-4
        )
        # Die Kopie von LBFGS in EasyMocap bricht bei zusammenfallender Liniensuche mit IndexError ab
        os_.LBFGS = torch.optim.LBFGS
        cfg = Config()
        cfg.device, cfg.model = self.m.body.device, "smpl"
        cfg.OPT_R = cfg.OPT_T = cfg.OPT_POSE = True
        X = self.X
        params = {
            "poses": np.concatenate([np.zeros((len(X), 3)), X[:, 6:]], 1).astype(
                np.float32
            ),
            "Rh": X[:, :3].astype(np.float32),
            "Th": X[:, 3:6].astype(np.float32),
            "shapes": self.shapes.astype(np.float32),
        }
        w = dict(self.m.w_pose)
        if len(X) < 3:  # die Glaettung teilt durch (Bilder - 2): bei 2 Bildern 0/0
            for key in ("smooth_body", "smooth_poses", "smooth_Rh"):
                w[key] = 0.0
        out = os_.optimizePose3D(self.m.body, params, kp.astype(np.float32), w, cfg)
        self.X = np.concatenate([out["Rh"], out["Th"], out["poses"][:, 3:]], 1).astype(
            np.float64
        )

    def push(self, t: float, kp2d: np.ndarray, P: np.ndarray) -> dict:
        """Ein Bild aller Kameras: t in ms, kp2d (V, 25, 3) normiert, P (V, 3, 4).
        Rueckgabe {"state": "pose" | "warmup" | "lost", ...}; bei pose zusaetzlich t, pts, abs, joints, smpl."""
        t0 = time.perf_counter()
        parts: dict[str, float] = {}
        k3d = self.triangulate(np.asarray(kp2d, np.float64), np.asarray(P, np.float64))
        n_tri = int((k3d[:, 3] > 0).sum())
        parts["tri"] = 1000 * (time.perf_counter() - t0)
        if n_tri < MIN_JOINTS:
            return {
                "state": "lost",
                "t": t,
                "nTri": n_tri,
                "ms": parts["tri"],
                "parts": parts,
            }
        if self.last_t is not None and not 0 <= (t - self.last_t) / 1000 <= self.gap:
            self.reset()
        self.last_t = t

        if len(self.shape_kp) < SHAPE_AT[-1]:
            self.shape_kp.append(k3d)
            if len(self.shape_kp) in SHAPE_AT:
                t1 = time.perf_counter()
                self.fit_shape()
                parts["shape"] = 1000 * (time.perf_counter() - t1)

        t1 = time.perf_counter()
        new = self.X is None
        self.X = (
            self.init_frame(k3d)[None] if new else np.concatenate([self.X, self.X[-1:]])
        )
        self.t.append(t)
        self.kp3d.append(k3d)
        if len(self.t) > self.window:
            self.prev = self.m.solver.state(self.X[0], self.shapes)
            self.t.pop(0)
            self.kp3d.pop(0)
            self.X = self.X[1:]
        self._fit(np.stack(self.kp3d), new)
        parts["fit"] = 1000 * (time.perf_counter() - t1)

        n = len(self.t)
        if n <= self.delay:
            return {
                "state": "warmup",
                "t": t,
                "nTri": n_tri,
                "ms": 1000 * (time.perf_counter() - t0),
                "parts": parts,
            }
        i = n - 1 - self.delay
        x = self.X[i]
        j = self.m.joints(x, self.shapes)
        ki = self.kp3d[i]
        ok = ki[:, 3] > 0
        err = float(np.linalg.norm(j[ok] - ki[ok, :3], axis=1).mean())
        hip = (j[9] + j[12]) / 2
        abs17 = j[BODY_FROM_BODY25]
        return {
            "state": "pose",
            "t": self.t[i],
            "pts": abs17 - hip,
            "abs": abs17,
            "joints": j,
            "smpl": {
                "poses": np.concatenate([np.zeros(3), x[6:]]),
                "shapes": self.shapes[0],
                "Rh": x[:3],
                "Th": x[3:6],
            },
            "nTri": n_tri,
            "err": err,
            "ms": 1000 * (time.perf_counter() - t0),
            "parts": parts,
        }
