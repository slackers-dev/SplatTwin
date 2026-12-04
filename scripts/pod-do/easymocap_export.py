"""Rechnet aus den SMPL-Parametern von EasyMocap die 24 SMPL-Gelenke pro Bild und schreibt sie als JSON,
dazu die Gelenke in der Ruhehaltung (`rest`, Achsen von SMPL: x links der Person, y oben, z nach vorn).

Laeuft AUF DEM POD in der Umgebung von EasyMocap (Arbeitsordner: EasyMocap), aufgerufen von
easymocap_lauf.sh. So braucht es lokal weder torch noch das lizenzierte SMPL-Modell, um die Bewegung
anzusehen oder umzurechnen.

Koordinaten wie in EasyMocap mit einer Kamera: Kamera im Ursprung, x nach rechts, y nach unten,
z in Blickrichtung, Meter.
"""

import json
import sys
from glob import glob
from os.path import join

import numpy as np
from easymocap.config import Config, load_object
from easymocap.mytools.reader import read_smpl

# Reihenfolge der Gelenke in SMPL
JOINTS = [
    "pelvis", "left_hip", "right_hip", "spine1", "left_knee", "right_knee", "spine2", "left_ankle",
    "right_ankle", "spine3", "left_foot", "right_foot", "neck", "left_collar", "right_collar", "head",
    "left_shoulder", "right_shoulder", "left_elbow", "right_elbow", "left_wrist", "right_wrist",
    "left_hand", "right_hand",
]  # fmt: skip


def main(smpl_dir: str, out: str) -> None:
    cfg = Config.load("config/model/smpl.yml")
    model = load_object(cfg.module, cfg.args)

    def joints(params: dict) -> list:
        j = model.keypoints(params, return_smpl_joints=True, return_tensor=False)[0]
        assert j.shape == (len(JOINTS), 3), j.shape
        return np.round(j.astype(float), 5).tolist()

    frames, rest = [], None
    for name in sorted(glob(join(smpl_dir, "*.json"))):
        p = read_smpl(name)[0]
        frames.append(joints({k: p[k] for k in ("poses", "shapes", "Rh", "Th")}))
        if rest is None:
            # Ruhehaltung mit der angepassten Koerperform: ohne Pose, im Ursprung des Modells
            zero = {k: np.zeros_like(p[k]) for k in ("poses", "Rh", "Th")}
            rest = joints({**zero, "shapes": p["shapes"]})
    with open(out, "w") as f:
        json.dump({"joints": JOINTS, "rest": rest, "frames": frames}, f)
    print(f"{len(frames)} Bilder mit je {len(JOINTS)} Gelenken in {out}")


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2])
