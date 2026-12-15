"""EasyMocap mit einer Kamera (mono-smpl) lokal auf der CPU, fuer varianten_video.py.

Nimmt die Punkte von MediaPipe aus mediapipe.npz (wie mediapipe_punkte.py) statt MediaPipe Holistic, sonst wie
apps/demo/mocap.py --mono: Startwert pro Bild mit SPIN, dann config/fit/1v1p.yml ueber alle Bilder gemeinsam.
Braucht in EasyMocap/data/models spin_checkpoint.pt (auf CPU umgespeichert) und smpl_mean_params.npz.

  data/tools/easymocap/.venv/bin/python scripts/gvhmr-stream/easymocap_mono.py [--start 840] [--stop 1815]

Ergebnis in data/easymocap/beni-mono/: output-smpl/ (EasyMocap) und joints25.npz (BODY25 im System der Kamera).
"""

from __future__ import annotations

import argparse
import glob
import json
import os
import subprocess
import sys
from pathlib import Path

import cv2
import numpy as np

ROOT = Path(__file__).resolve().parents[2]
E = ROOT / "data" / "tools" / "easymocap" / "EasyMocap"
sys.path.insert(0, str(ROOT / "scripts" / "easymocap-live"))
from livefit import mp_to_body25

ap = argparse.ArgumentParser()
ap.add_argument(
    "--video", type=Path, default=ROOT / "data" / "exavatar" / "beni" / "video.mp4"
)
ap.add_argument(
    "--mediapipe", type=Path, default=ROOT / "data" / "gvhmr" / "beni" / "mediapipe.npz"
)
ap.add_argument("--out", type=Path, default=ROOT / "data" / "easymocap" / "beni-mono")
ap.add_argument("--start", type=int, default=840)
ap.add_argument("--stop", type=int, default=1815)
a = ap.parse_args()

img_d, ann_d = a.out / "images" / "beni", a.out / "annots" / "beni"
img_d.mkdir(parents=True, exist_ok=True)
ann_d.mkdir(parents=True, exist_ok=True)
m = np.load(a.mediapipe)
cap = cv2.VideoCapture(str(a.video))
cap.set(cv2.CAP_PROP_POS_FRAMES, a.start)
zero = np.zeros((21, 3)).tolist()
for k, i in enumerate(range(a.start, a.stop)):
    ok, img = cap.read()
    if not ok:
        break
    h, w = img.shape[:2]
    cv2.imwrite(str(img_d / f"{k:06d}.jpg"), img, [cv2.IMWRITE_JPEG_QUALITY, 90])
    kp = (
        mp_to_body25(m["image"][i].astype(np.float64))
        if m["found"][i]
        else np.zeros((25, 3))
    )
    kp[kp[:, 2] < 0.3, 2] = 0
    v = kp[kp[:, 2] > 0]
    if len(v):
        c = (v[:, :2].max(0) + v[:, :2].min(0)) / 2
        s = (v[:, :2].max(0) - v[:, :2].min(0)).max() * 1.2
        bbox = [
            c[0] - s / 2,
            c[1] - s / 2,
            c[0] + s / 2,
            c[1] + s / 2,
            float(v[:, 2].mean()),
        ]
    else:
        bbox = [0, 0, 1, 1, 0.0]
    person = {"personID": 0, "bbox": bbox, "keypoints": kp.tolist()}
    person.update(
        handl2d=zero,
        bbox_handl2d=[0, 0, 1, 1, 0.0],
        handr2d=zero,
        bbox_handr2d=[0, 0, 1, 1, 0.0],
    )
    ann = {
        "filename": f"beni/{k:06d}.jpg",
        "height": h,
        "width": w,
        "isKeyframe": False,
        "annots": [person],
    }
    (ann_d / f"{k:06d}.json").write_text(json.dumps(ann))
print(f"{k + 1} Bilder vorbereitet", flush=True)

env = dict(os.environ, PYTHONPATH=str(E), OPENBLAS_NUM_THREADS="4")
py = sys.executable
D = str(a.out.resolve())
subprocess.run(
    [py, "apps/calibration/create_blank_camera.py", D], cwd=E, env=env, check=True
)
model_opts = [
    "args.device",
    "cpu",
    "args.model_path",
    "data/smplx/smpl/SMPL_NEUTRAL.pkl",
]
data_opts = [
    "args.path",
    D,
    "args.out",
    f"{D}/output-smpl",
    "args.subs",
    "['beni']",
    "args.camera",
    D,
]
data_opts += ["args.writer.render.enable", "False"]
cmd = [
    py,
    "apps/fit/fit.py",
    "--cfg_model",
    "config/model/smpl.yml",
    "--cfg_data",
    "config/data/multivideo.yml",
]
cmd += [
    "--cfg_exp",
    "config/fit/1v1p.yml",
    "--opt_model",
    *model_opts,
    "--opt_data",
    *data_opts,
]
subprocess.run(cmd, cwd=E, env=env, check=True)

# Punkte BODY25 mit dem Koerpermodell von EasyMocap (poses[:3] und Rh wie beim Anpassen)
sys.path.insert(0, str(E))
os.chdir(E)
import torch
from easymocap.config.baseconfig import Config, load_object

cfg = Config.load("config/model/smpl.yml", model_opts)
body = load_object(cfg.module, cfg.args)
P: dict[str, list] = {k: [] for k in ("poses", "shapes", "Rh", "Th")}
for f in sorted(glob.glob(f"{D}/output-smpl/smpl/beni/*.json")):
    p = json.loads(Path(f).read_text())["annots"][0]
    for key, vals in P.items():
        vals.append(np.array(p[key], np.float32).reshape(-1))
with torch.no_grad():
    j = body(
        return_verts=False,
        return_tensor=False,
        **{k: torch.tensor(np.stack(v)) for k, v in P.items()},
    )
np.savez_compressed(
    a.out / "joints25.npz", joints=np.asarray(j)[:, :25], start=a.start, fps=30.0
)
print(a.out / "joints25.npz")
