"""Ergebnis von EasyMocap (pod-do run easymocap, Ordner data/mocap/easymocap/<name>/) als Track lesen
und als track.json (contracts/track-smplx) daneben ablegen.

EasyMocap schreibt pro Bild smpl/<nnnnnn>.json mit poses (69 Werte: die 23 Gelenke nach dem Becken),
shapes, Rh und Th. Rh ist die Drehung der Wurzel, aber um den Ursprung des Modells und nicht um das
Becken wie bei SMPL ueblich: Punkt = R(Rh) * Modell + Th. Darum wird Th umgerechnet.
"""

import json
from pathlib import Path

import numpy as np

from . import track as tracks
from .track import JOINTS, Track, rotations


def convert(
    poses: np.ndarray, Rh: np.ndarray, Th: np.ndarray, rest: np.ndarray, fps: float, shapes: np.ndarray | None = None
) -> Track:
    """Rh, Th von EasyMocap -> global_orient, transl. Das Becken liegt bei R(Rh) * rest[0] + Th."""
    pelvis = np.einsum("nij,j->ni", rotations(Rh), rest[0]) + Th
    body = poses[:, -69:][:, :63]  # smplfull hat 72 Werte mit drei Nullen davor
    return Track(fps, Rh, body, pelvis - rest[0], rest[: len(JOINTS)], "easymocap", "smpl", shapes)


def read(folder: Path) -> Track:
    files = sorted((folder / "smpl").glob("*.json"))
    if not files:
        raise SystemExit(f"Keine Bewegung in {folder / 'smpl'} (zuerst: pod-do run easymocap <video>)")
    people = [json.loads(f.read_text())["annots"][0] for f in files]
    poses, Rh, Th = (np.array([p[key][0] for p in people], dtype=float) for key in ("poses", "Rh", "Th"))
    rest = np.array(json.loads((folder / "joints3d.json").read_text())["rest"], dtype=float)
    num, _, den = str(json.loads((folder / "meta.json").read_text())["fps"]).partition("/")
    shapes = np.array(people[0]["shapes"][0], dtype=float)  # EasyMocap passt eine Form fuer alle Bilder an
    return convert(poses, Rh, Th, rest, float(num) / float(den or 1), shapes)


def run(folder: Path) -> None:
    track = read(folder)
    tracks.write(folder / "track.json", track)
    print(f"{folder / 'track.json'}: {len(track)} Bilder mit {track.fps:g} pro Sekunde")
