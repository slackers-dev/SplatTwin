"""Gauss-Newton fuer das gleitende Fenster (Entscheidung 0019).

Dieselben Terme und Gewichte wie optimizePose3D von EasyMocap (k3d, smooth_body, smooth_poses, smooth_Rh,
reg_poses, reg_poses_zero aus load_weight_pose), aber als kleinste Quadrate geloest. Mit warmem Start
(letztes Bild) reicht ein Schritt; LBFGS von EasyMocap braucht dafuer Dutzende Auswertungen und kommt live
nicht nach (gemessen: 90 ms pro Bild gegen 9 ms, bei gleichem oder kleinerem Fehler).

Parameter pro Bild x (75): Rh (3), Th (3), poses[3:72] (69). poses[0:3] bleibt 0 wie bei EasyMocap.
Die Jacobi-Matrix der Punkte kommt aus Vorwaertsdifferenzen in einem einzigen Aufruf des Koerpermodells
von EasyMocap (alle Bilder und alle 75 Richtungen als ein Stapel, float64). Das ist schneller als
torch.func, das bei so kleinen Rechnungen fast nur Verwaltung ist. Abweichung zu EasyMocap:
reg_poses_zero ist dort L1, hier quadratisch.
"""

from __future__ import annotations

import copy

import numpy as np
import scipy.linalg as sla

# reg_poses_zero von EasyMocap fuer SMPL mit Fuessen und Kopf (Gelenke, die kaum drehen)
ZERO_JOINTS = [3, 6, 9, 10, 11, 13, 14, 20, 21, 22, 23]
NX = 75
EPS = 1e-6


def rodrigues(r: np.ndarray) -> np.ndarray:
    """(n, 3) Achse-Winkel -> (n, 9) Drehmatrizen zeilenweise."""
    a = np.sqrt((r * r).sum(1, keepdims=True) + 1e-24)
    k = r / a
    z = np.zeros(len(r))
    K = np.stack(
        [z, -k[:, 2], k[:, 1], k[:, 2], z, -k[:, 0], -k[:, 1], k[:, 0], z], 1
    ).reshape(-1, 3, 3)
    s, c = np.sin(a)[:, :, None], np.cos(a)[:, :, None]
    return (np.eye(3) + s * K + (1 - c) * (K @ K)).reshape(-1, 9)


def interior(W: int, prev: bool) -> range:
    """Bilder mit Glaettung: nur mit Nachbarn auf beiden Seiten (wie bei EasyMocap: 1 .. n-2). Das feste
    Bild vor dem Fenster zaehlt als linker Nachbar von Bild 0."""
    return range(0 if prev else 1, W - 1)


class WindowSolver:
    """Teilt sich das Koerpermodell zwischen den Verbindungen; die Form kommt pro Aufruf."""

    def __init__(self, body, weights: dict[str, float], torch):
        self.torch = torch
        self.body = copy.deepcopy(body).double()
        w = weights
        self.s_k3d = np.sqrt(w.get("k3d", 1.0))
        self.s_body = np.sqrt(w.get("smooth_body", 0.0))
        self.s_poses = np.sqrt(w.get("smooth_poses", 0.0))
        self.s_rh = np.sqrt(w.get("smooth_Rh", 0.0))
        self.s_reg = np.sqrt(w.get("reg_poses", 0.0))
        self.s_zero = np.sqrt(w.get("reg_poses_zero", 0.0))
        self.zero_idx = np.array(
            [6 + 3 * (j - 1) + k for j in ZERO_JOINTS for k in range(3)]
        )
        # Gewicht der Regularisierung je Parameter (quadratisch, konstant)
        self.reg_diag = np.zeros(NX)
        self.reg_diag[6:] = self.s_reg**2
        self.reg_diag[self.zero_idx] += self.s_zero**2
        self._const: dict[tuple[int, bool], np.ndarray] = {}

    def keypoints(self, X: np.ndarray, shapes: np.ndarray) -> np.ndarray:
        """(n, 75) -> (n, 75): die 25 Punkte BODY25 flach."""
        torch = self.torch
        Xt = torch.from_numpy(np.ascontiguousarray(X, dtype=np.float64))
        poses = torch.cat([torch.zeros(len(X), 3, dtype=torch.float64), Xt[:, 6:]], 1)
        sh = torch.from_numpy(np.asarray(shapes, dtype=np.float64).reshape(1, 10))
        with torch.no_grad():
            k = self.body(
                return_verts=False,
                return_tensor=True,
                poses=poses,
                shapes=sh,
                Rh=Xt[:, :3],
                Th=Xt[:, 3:6],
            )
        return k.reshape(len(X), -1).numpy()

    def jacobian(
        self, X: np.ndarray, shapes: np.ndarray
    ) -> tuple[np.ndarray, np.ndarray]:
        """K (W, 75) und dK/dx (W, 75, 75) mit Vorwaertsdifferenzen, ein Aufruf."""
        W = len(X)
        Xs = np.repeat(X[:, None], NX + 1, 1)  # (W, 76, 75)
        Xs[:, 1:] += EPS * np.eye(NX)
        K = self.keypoints(Xs.reshape(-1, NX), shapes).reshape(W, NX + 1, -1)
        return K[:, 0], ((K[:, 1:] - K[:, :1]) / EPS).transpose(0, 2, 1)

    def state(self, x: np.ndarray, shapes: np.ndarray) -> dict:
        """Was ein Bild ausserhalb des Fensters fuer die Glaettung braucht."""
        return {
            "K": self.keypoints(x[None], shapes)[0],
            "R": rodrigues(x[None, :3])[0],
            "p": x[6:].copy(),
        }

    def _constant(self, W: int, prev: bool) -> np.ndarray:
        """Hesse-Anteil von reg_poses, reg_poses_zero und smooth_poses (haengt nicht von x ab)."""
        key = (W, prev)
        if key not in self._const:
            H = np.zeros((W, NX, W, NX))
            for f in range(W):
                H[f, :, f, :] += np.diag(self.reg_diag)
            sp = self.s_poses**2 / 9
            for f in interior(W, prev):
                coef = {f: 2.0, f + 1: -1.0}
                if f > 0:
                    coef[f - 1] = -1.0
                for a, ca in coef.items():
                    for b, cb in coef.items():
                        H[a, 6:, b, 6:] += sp * ca * cb * np.eye(69)
            self._const[key] = H.reshape(W * NX, W * NX)
        return self._const[key]

    def solve(
        self,
        X: np.ndarray,
        kp3d: np.ndarray,
        shapes: np.ndarray,
        prev: dict | None,
        iters: int = 1,
        damping: float = 1e-3,
    ) -> tuple[np.ndarray, float]:
        """X (W, 75) Startwerte, kp3d (W, 25, 4) mit Sicherheit, prev: Bild vor dem Fenster (fest) oder None.
        Rueckgabe (X, Kosten vor dem letzten Schritt)."""
        W = len(X)
        X = X.astype(np.float64).copy()
        target = kp3d[..., :3].reshape(W, -1)
        c = self.s_k3d * np.repeat(kp3d[..., 3], 3, axis=1)  # (W, 75)
        cost = np.inf
        frames = interior(W, prev is not None)
        sb, sp, sr = self.s_body, self.s_poses / 3, self.s_rh / 3
        for _ in range(iters):
            K, JK = self.jacobian(X, shapes)
            R = rodrigues(X[:, :3])
            JR = np.stack(
                [(rodrigues(X[:, :3] + EPS * e) - R) / EPS for e in np.eye(3)], 2
            )  # (W, 9, 3)
            H = self._constant(W, prev is not None).copy().reshape(W, NX, W, NX)
            g = np.zeros((W, NX))
            # k3d: Abstand zu den triangulierten Punkten, gewichtet mit ihrer Sicherheit
            Jc = c[:, :, None] * JK
            rc = c * (K - target)
            H[np.arange(W), :, np.arange(W), :] += np.einsum("fri,frj->fij", Jc, Jc)
            g += np.einsum("fri,fr->fi", Jc, rc)
            cost = float((rc**2).sum())
            # Regularisierung (Hesse konstant)
            g += self.reg_diag * X
            cost += float((self.reg_diag * X**2).sum())
            # Glaettung: Punkte (smooth_body), Posen (smooth_poses), Drehung als Matrix (smooth_Rh)
            for f in frames:
                if f == 0:
                    Kl, Rl, pl = prev["K"], prev["R"], prev["p"]
                else:
                    Kl, Rl, pl = K[f - 1], R[f - 1], X[f - 1, 6:]
                rb = sb * (K[f] - 0.5 * (Kl + K[f + 1]))
                rp = sp * (2 * X[f, 6:] - pl - X[f + 1, 6:])
                rr = sr * (2 * R[f] - Rl - R[f + 1])
                cost += float(rb @ rb + rp @ rp + rr @ rr)
                cb = {f: 1.0, f + 1: -0.5}
                cr = {f: 2.0, f + 1: -1.0}
                if f > 0:
                    cb[f - 1] = -0.5
                    cr[f - 1] = -1.0
                for a, ca in cb.items():
                    g[a] += sb * ca * (JK[a].T @ rb)
                    g[a, 6:] += sp * cr[a] * rp
                    g[a, :3] += sr * cr[a] * (JR[a].T @ rr)
                    for b, cbb in cb.items():
                        H[a, :, b, :] += sb * sb * ca * cbb * (JK[a].T @ JK[b])
                        H[a, :3, b, :3] += sr * sr * cr[a] * cr[b] * (JR[a].T @ JR[b])
            Hf = H.reshape(W * NX, W * NX)
            Hf[np.diag_indices_from(Hf)] += damping
            dx = sla.cho_solve(
                sla.cho_factor(Hf, check_finite=False),
                -g.reshape(-1),
                check_finite=False,
            )
            X += dx.reshape(W, NX)
        return X, cost
