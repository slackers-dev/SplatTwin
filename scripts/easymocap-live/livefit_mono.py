"""EasyMocap live mit einer Kamera: SMPL im gleitenden Fenster an die 2D-Punkte von MediaPipe.

Wie config/fit/1v1p.yml (mono-smpl), Stufe «joints», aber pro Bild statt ueber das ganze Video: Jedes neue Bild
kommt hinten ins Fenster (Start beim letzten Bild), dann rechnet ein Schritt Gauss-Newton das ganze Fenster nach.
Zurueck geht das Bild `delay` Bilder vor dem neuesten. Die Bilder vor dem Fenster bleiben fest und zaehlen fuer
die Glaettung mit.

Terme und Gewichte wie 1v1p.yml, normiert wie die Verluste von EasyMocap (Mittel ueber die Bilder):
  k2d 1000            Abstand der projizierten Punkte (normiert, K^-1) zu MediaPipe, gewichtet mit der Sicherheit
  init 1              Abstand der Posen zu SPIN (pro Bild, ueber +-2 Bilder gemittelt wie SmoothPoses)
  smoothposes 100     zweite Ableitung der Posen ueber 1 bis 4 Bilder (Gewichte 0.5, 0.3, 0.1, 0.1)
  pf-smoothtorso 100  dasselbe nur fuer Rumpf und Schultern
  smoothTh 100, smoothDepth 1000, smoothRh 100

SPIN rechnet pro Bild (live etwa 28 ms auf der CPU des Macs); hier kommen seine Ergebnisse von aussen.

Koordinaten: Kamera (x rechts, y unten, z Blickrichtung). Parameter pro Bild x (75): Rh, Th, poses (69).
"""

from __future__ import annotations

import time

import numpy as np
import scipy.linalg as sla
from gauss_newton import EPS, NX, rodrigues
from livefit import BODY_FROM_BODY25, Model

SMOOTH_W = (0.5, 0.3, 0.1, 0.1)
# pf-smoothtorso: Indizes in poses_full (72) ohne die Wurzel (0..2, bei EasyMocap immer 0) -> poses (69)
TORSO = [i - 3 for i in (9, 10, 11, 12, 13, 14, 18, 19, 20, 39, 40, 41, 42, 43, 44)]
HIST = (
    5  # feste Bilder vor dem Fenster fuer die Glaettung (4 Breiten, zweite Ableitung)
)
SHAPE_FRAMES = 60  # Form = Mittel von SPIN ueber die ersten Bilder, danach fest


def smooth_matrix(S: int) -> np.ndarray:
    """M (S, S): sum_w c_w D_w^T D_w / n_w fuer die zweite Ableitung ueber w Bilder, wie AnySmooth (order 2)."""
    M = np.zeros((S, S))
    if S <= len(SMOOTH_W):
        return M  # EasyMocap gibt dann 0 zurueck
    for w, c in enumerate(SMOOTH_W, start=1):
        n = S - w - 1
        if n <= 0:
            continue
        D = np.zeros((n, S))
        for t in range(n):
            D[t, t + w + 1] += 1
            D[t, t + w] -= 1
            D[t, t + 1] -= 1
            D[t, t] += 1
        M += c * D.T @ D / n
    return M


class LiveFitMono:
    """Eine Person, eine Kamera. Nicht threadsicher."""

    def __init__(
        self,
        model: Model,
        window: int = 10,
        delay: int = 3,
        iters: int = 1,
        gap: float = 0.5,
    ):
        self.m = model
        self.window, self.delay, self.iters, self.gap = (
            window,
            max(0, min(delay, window - 1)),
            iters,
            gap,
        )
        self.solver = model.solver
        self.shape_sum = np.zeros(10)
        self.shape_n = 0
        self.reset()

    def reset(self) -> None:
        self.t: list[float] = []
        self.kp: list[np.ndarray] = []  # (25, 3) normiert
        self.spin: list[np.ndarray] = []  # (69,) Posen von SPIN
        self.X: np.ndarray | None = None
        self.hist: list[np.ndarray] = []  # feste Bilder vor dem Fenster
        self.last_t: float | None = None

    @property
    def shapes(self) -> np.ndarray:
        return (self.shape_sum / max(self.shape_n, 1))[None]

    def init_poses(self) -> np.ndarray:
        """SPIN ueber +-2 Bilder gemittelt (SmoothPoses), am Rand wiederholt."""
        P = np.stack(self.spin)
        pad = np.concatenate([P[:1].repeat(2, 0), P, P[-1:].repeat(2, 0)])
        return np.stack([pad[i : i + 5].mean(0) for i in range(len(P))])

    def solve(self, iters: int, damping: float = 1e-4) -> None:
        X = self.X
        W = len(X)
        Hn = len(self.hist)
        S = Hn + W
        M = smooth_matrix(S)
        Mv = M[Hn:]  # Zeilen der freien Bilder
        Mvv = M[Hn:, Hn:]
        kp = np.stack(self.kp)  # (W, 25, 3)
        conf = kp[..., 2]
        wk = 1000.0 / max(conf.sum(), 1e-5)
        init = self.init_poses()
        shapes = self.shapes
        fixed = np.stack(self.hist) if Hn else np.zeros((0, NX))
        for _ in range(iters):
            H = np.zeros((W * NX, W * NX))
            g = np.zeros(W * NX)
            # k2d: Projektion der Punkte, Ableitung ueber die Punkte des Koerpermodells
            K, JK = self.solver.jacobian(X, shapes)  # (W, 75), (W, 75, 75)
            P = K.reshape(W, 25, 3)
            z = np.maximum(P[..., 2:], 1e-3)
            proj = P[..., :2] / z
            e = (proj - kp[..., :2]) * np.sqrt(wk * conf)[..., None]  # (W, 25, 2)
            Jp = np.zeros((W, 25, 2, 3))
            Jp[..., 0, 0] = Jp[..., 1, 1] = 1 / z[..., 0]
            Jp[..., 0, 2] = -P[..., 0] / z[..., 0] ** 2
            Jp[..., 1, 2] = -P[..., 1] / z[..., 0] ** 2
            J2 = (
                np.einsum("fjab,fjbx->fjax", Jp, JK.reshape(W, 25, 3, NX))
                * np.sqrt(wk * conf)[..., None, None]
            )
            J2 = J2.reshape(W, 50, NX)
            for f in range(W):
                sl = slice(f * NX, (f + 1) * NX)
                H[sl, sl] += J2[f].T @ J2[f]
                g[sl] += J2[f].T @ e[f].reshape(-1)
            # init: Posen nahe bei SPIN
            lam = 1.0 / W
            for f in range(W):
                i0 = f * NX + 6
                H[i0 : i0 + 69, i0 : i0 + 69] += lam * np.eye(69)
                g[i0 : i0 + 69] += lam * (X[f, 6:] - init[f])
            # lineare Glaettung: Posen, Rumpf, Th, Tiefe
            V = np.concatenate([fixed, X]) if Hn else X
            for lam, idx in (
                (100.0, np.arange(6, NX)),
                (100.0, 6 + np.array(TORSO)),
                (100.0, np.arange(3, 6)),
                (1000.0, np.array([5])),
            ):
                rows = (np.arange(W)[:, None] * NX + idx[None]).reshape(-1)
                H[np.ix_(rows, rows)] += lam * np.kron(Mvv, np.eye(len(idx)))
                g[rows] += lam * (Mv @ V[:, idx]).reshape(-1)
            # smoothRh: Drehmatrizen, linearisiert
            Rall = rodrigues(V[:, :3])  # (S, 9)
            R = Rall[Hn:]
            JR = np.stack(
                [(rodrigues(X[:, :3] + EPS * u) - R) / EPS for u in np.eye(3)], 2
            )  # (W, 9, 3)
            lam = 100.0 / 3
            MR = Mv @ Rall  # (W, 9)
            for a in range(W):
                ra = slice(a * NX, a * NX + 3)
                g[ra] += lam * JR[a].T @ MR[a]
                for b in range(W):
                    if Mvv[a, b] != 0:
                        H[ra, b * NX : b * NX + 3] += lam * Mvv[a, b] * JR[a].T @ JR[b]
            H[np.diag_indices_from(H)] += damping
            dx = sla.cho_solve(
                sla.cho_factor(H, check_finite=False), -g, check_finite=False
            )
            X = X + dx.reshape(W, NX)
        self.X = X

    def push(self, t: float, kp: np.ndarray, spin: dict) -> dict:
        """t in ms, kp (25, 3) normiert mit Sicherheit, spin {"poses" (69), "shapes" (10), "Rh", "Th"}."""
        t0 = time.perf_counter()
        if (kp[:, 2] > 0).sum() < 6:
            return {"state": "lost", "t": t}
        if self.last_t is not None and not 0 <= (t - self.last_t) / 1000 <= self.gap:
            self.reset()
        self.last_t = t
        if self.shape_n < SHAPE_FRAMES:
            self.shape_sum += np.asarray(spin["shapes"]).reshape(-1)
            self.shape_n += 1
        x0 = np.zeros(NX)
        x0[:3], x0[3:6], x0[6:] = spin["Rh"], spin["Th"], spin["poses"]
        new = self.X is None
        self.X = x0[None] if new else np.concatenate([self.X, self.X[-1:]])
        self.t.append(t)
        self.kp.append(kp)
        self.spin.append(np.asarray(spin["poses"]).reshape(-1))
        if len(self.t) > self.window:
            self.hist = (self.hist + [self.X[0]])[-HIST:]
            self.t.pop(0)
            self.kp.pop(0)
            self.spin.pop(0)
            self.X = self.X[1:]
        self.solve(5 if new else self.iters)
        n = len(self.t)
        ms = 1000 * (time.perf_counter() - t0)
        if n <= self.delay:
            return {"state": "warmup", "t": t, "ms": ms}
        i = n - 1 - self.delay
        j = self.m.joints(self.X[i], self.shapes)
        hip = (j[9] + j[12]) / 2
        return {
            "state": "pose",
            "t": self.t[i],
            "joints": j,
            "pts": j[BODY_FROM_BODY25] - hip,
            "ms": ms,
        }
