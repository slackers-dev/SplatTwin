"""Bewegung als SMPL-Parameter pro Bild (contracts/track-smplx) und daraus die Gelenke im Raum.

Das gemeinsame Format von EasyMocap und GVHMR: Parameter mit den Namen des Pakets smplx (global_orient,
body_pose, transl), dazu die Gelenke der Ruhehaltung. Mit ihnen lassen sich die Gelenke pro Bild
ausrechnen, ohne das lizenzierte Koerpermodell und ohne torch.

Koordinaten der Bewegung: Kamera (x nach rechts, y nach unten, z in Blickrichtung), Meter. Ruhehaltung
in den Achsen von SMPL (x links der Person, y oben, z nach vorn).
"""

from dataclasses import dataclass
from pathlib import Path

import numpy as np

from splattwin import contracts, paths

# Die 22 Koerpergelenke, bei SMPL und SMPL-X gleich (SMPL hat danach zwei Handgelenke, SMPL-X Kiefer,
# Augen und Finger)
JOINTS = (
    "pelvis", "left_hip", "right_hip", "spine1", "left_knee", "right_knee", "spine2", "left_ankle",
    "right_ankle", "spine3", "left_foot", "right_foot", "neck", "left_collar", "right_collar", "head",
    "left_shoulder", "right_shoulder", "left_elbow", "right_elbow", "left_wrist", "right_wrist",
)  # fmt: skip
PARENTS = (-1, 0, 0, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 9, 9, 12, 13, 14, 16, 17, 18, 19)


@dataclass
class Track:
    """N Bilder. Drehungen als Achse mal Winkel (rad), wie in SMPL."""

    fps: float
    global_orient: np.ndarray  # (N, 3) Drehung der Wurzel um das Becken
    body_pose: np.ndarray  # (N, 63) die 21 Gelenke nach dem Becken
    transl: np.ndarray  # (N, 3) Verschiebung; das Becken liegt bei rest[0] + transl
    rest: np.ndarray  # (22, 3) Gelenke der Ruhehaltung mit der Koerperform der Person
    source: str = ""  # Verfahren, z. B. easymocap
    model: str = "smpl"  # smpl oder smplx
    betas: np.ndarray | None = None  # Koerperform

    def __len__(self) -> int:
        return len(self.global_orient)


def rotations(rotvec: np.ndarray) -> np.ndarray:
    """Drehmatrizen (..., 3, 3) aus Achse mal Winkel (..., 3), Formel von Rodrigues."""
    angle = np.linalg.norm(rotvec, axis=-1, keepdims=True)
    x, y, z = np.moveaxis(rotvec / np.maximum(angle, 1e-12), -1, 0)
    zero = np.zeros_like(x)
    K = np.stack([zero, -z, y, z, zero, -x, -y, x, zero], axis=-1).reshape(*rotvec.shape[:-1], 3, 3)
    s, c = np.sin(angle)[..., None], np.cos(angle)[..., None]
    return np.eye(3) + s * K + (1 - c) * (K @ K)


def forward(track: Track) -> tuple[np.ndarray, np.ndarray]:
    """Gelenke (N, 22, 3) und ihre Drehungen im Raum (N, 22, 3, 3): Kette vom Becken nach aussen."""
    n = len(track)
    local = rotations(np.concatenate([track.global_orient, track.body_pose], axis=1).reshape(n, len(JOINTS), 3))
    world = np.empty_like(local)
    joints = np.empty((n, len(JOINTS), 3))
    world[:, 0] = local[:, 0]
    joints[:, 0] = track.rest[0] + track.transl
    for j, parent in enumerate(PARENTS[1:], start=1):
        world[:, j] = world[:, parent] @ local[:, j]
        joints[:, j] = joints[:, parent] + world[:, parent] @ (track.rest[j] - track.rest[parent])
    return joints, world


def read(path: Path) -> Track:
    data = contracts.read(path, "track-smplx")
    orient, body, transl = (np.array(data[key], dtype=float) for key in ("global_orient", "body_pose", "transl"))
    if not len(orient) == len(body) == len(transl):
        raise contracts.ContractError(f"track-smplx: ungleich viele Bilder ({len(orient)}, {len(body)}, {len(transl)})")
    betas = np.array(data["betas"], dtype=float) if "betas" in data else None
    return Track(
        data["fps"], orient, body, transl, np.array(data["rest"], dtype=float), data["source"], data["model"], betas
    )


def write(path: Path, track: Track) -> None:
    """Auf 0,01 mm und 0,00001 rad gerundet."""
    data = {"source": track.source, "model": track.model, "fps": track.fps}
    if track.betas is not None:
        data["betas"] = np.round(track.betas, 5).tolist()
    for key in ("rest", "global_orient", "body_pose", "transl"):
        data[key] = np.round(getattr(track, key), 5).tolist()
    contracts.write(path, "track-smplx", data, indent=None)


def locate(track: str) -> Path:
    """track.json zu einer Datei, einem Ordner oder einem Namen unter data/mocap/<quelle>/<name>/."""
    path = Path(track)
    if path.is_dir():
        path = path / "track.json"
    if path.is_file():
        return path
    found = sorted(paths.MOCAP.glob(f"*/{track}/track.json"))
    if len(found) == 1:
        return found[0]
    if found:
        raise SystemExit(
            f"Mehrere Bewegungen heissen {track}, bitte den Ordner angeben: " + ", ".join(str(f.parent) for f in found)
        )
    raise SystemExit(f"Keine Bewegung {track} (track.json) unter {paths.MOCAP}")
