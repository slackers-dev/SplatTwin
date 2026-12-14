"""WiLoR ueber ein Video (Entscheidung 0021): pro Bild die Haende als MANO-Winkel.

Laeuft AUF DEM POD (poddo-Aufgabe wilor). Pro Bild findet der Detektor von WiLoR die Haende, das Netz
schaetzt global_orient (Handgelenk, Kameraachsen OpenCV) und hand_pose (15 Gelenke, lokal) als Drehmatrizen.
Linke Haende rechnet WiLoR gespiegelt als rechte: Hier stehen sie schon zurueckgespiegelt als linke Hand
(M R M mit M = diag(-1, 1, 1)).

Pruefung, ob die Winkel so gemeint sind: eigene Vorwaertskinematik aus den Winkeln gegen die Gelenke des
MANO-Modells von WiLoR. Ergebnis und Rechenzeit in out/bericht.json.

  python wilor_video.py --wilor $POD_DO_ENV/WiLoR --video video.mp4 --out out [--frames 900]
"""

from __future__ import annotations

import argparse
import json
import os
import sys
import time
from pathlib import Path

import numpy as np

M = np.diag([-1.0, 1.0, 1.0])


def main() -> None:
    p = argparse.ArgumentParser()
    p.add_argument("--wilor", required=True)
    p.add_argument("--video", required=True)
    p.add_argument("--out", required=True, type=Path)
    p.add_argument("--frames", type=int, default=0, help="nur die ersten N Bilder (0 = alle)")
    p.add_argument("--conf", type=float, default=0.3)
    args = p.parse_args()
    args.out.mkdir(parents=True, exist_ok=True)

    os.chdir(args.wilor)
    sys.path.insert(0, args.wilor)
    import cv2
    import torch
    from ultralytics import YOLO
    from wilor.datasets.vitdet_dataset import ViTDetDataset
    from wilor.models import load_wilor
    from wilor.utils import recursive_to

    dev = torch.device("cuda")
    model, cfg = load_wilor(
        checkpoint_path="./pretrained_models/wilor_final.ckpt",
        cfg_path="./pretrained_models/model_config.yaml",
    )
    model = model.to(dev).eval()
    detector = YOLO("./pretrained_models/detector.pt").to(dev)
    mano = model.mano
    info = {
        "mano_cfg": {k: str(v) for k, v in dict(cfg.MANO).items()},
        "flat_hand_mean": bool(getattr(mano, "flat_hand_mean", False)),
        "pose_mean_norm": float(torch.as_tensor(getattr(mano, "pose_mean", torch.zeros(1))).norm()),
    }
    print("MANO:", info, flush=True)

    # Eigene Vorwaertskinematik (Gelenke der Ruhehaltung aus dem Modell)
    parents = mano.parents.cpu().numpy().astype(int)

    def fk(go: np.ndarray, hp: np.ndarray, betas: np.ndarray) -> np.ndarray:
        v = (mano.v_template + torch.einsum("vcd,d->vc", mano.shapedirs, torch.as_tensor(betas, device=mano.v_template.device, dtype=mano.v_template.dtype)))
        J = (mano.J_regressor @ v).detach().cpu().numpy()
        R = np.concatenate([go[None], hp], 0)
        G = np.zeros((16, 3, 3)); T = np.zeros((16, 3))
        G[0], T[0] = R[0], J[0]
        for i in range(1, 16):
            G[i] = G[parents[i]] @ R[i]
            T[i] = G[parents[i]] @ (J[i] - J[parents[i]]) + T[parents[i]]
        return T - T[0]

    cap = cv2.VideoCapture(args.video)
    fps = cap.get(cv2.CAP_PROP_FPS) or 30
    frames, checks, times = [], [], []
    i = 0
    while True:
        ok, img = cap.read()
        if not ok or (args.frames and i >= args.frames):
            break
        t0 = time.perf_counter()
        det = detector(img, conf=args.conf, verbose=False)[0]
        hands = []
        if len(det.boxes):
            boxes = det.boxes.data.cpu().numpy()
            right = det.boxes.cls.cpu().numpy().reshape(-1)
            ds = ViTDetDataset(cfg, img, boxes[:, :4], right, rescale_factor=2.0)
            loader = torch.utils.data.DataLoader(ds, batch_size=16, shuffle=False)
            for batch in loader:
                batch = recursive_to(batch, dev)
                with torch.no_grad():
                    out = model(batch)
                mp = out["pred_mano_params"]
                for n in range(batch["img"].shape[0]):
                    is_right = bool(batch["right"][n].item() > 0.5)
                    go = mp["global_orient"][n].reshape(3, 3).float().cpu().numpy()
                    hp = mp["hand_pose"][n].reshape(15, 3, 3).float().cpu().numpy()
                    betas = mp["betas"][n].reshape(-1).float().cpu().numpy()
                    # Pruefung im Raum des Netzes (rechte Hand): eigene Kinematik gegen das MANO-Modell
                    if len(checks) < 200:
                        mo = super(type(mano), mano).forward(
                            global_orient=mp["global_orient"][n : n + 1], hand_pose=mp["hand_pose"][n : n + 1],
                            betas=mp["betas"][n : n + 1], pose2rot=False,
                        )
                        ref = mo.joints[0, :16].float().cpu().numpy()
                        checks.append(float(np.abs(fk(go, hp, betas) - (ref - ref[0])).max()))
                    if not is_right:
                        go, hp = M @ go @ M, M @ hp @ M
                    k = out["pred_keypoints_3d"][n].float().cpu().numpy()
                    if not is_right:
                        k[:, 0] *= -1
                    hands.append({
                        "right": is_right,
                        "conf": float(det.boxes.conf[len(hands)].item()) if len(hands) < len(det.boxes) else None,
                        "box": boxes[len(hands), :4].round(1).tolist() if len(hands) < len(boxes) else None,
                        "global_orient": go.round(5).tolist(),
                        "hand_pose": hp.round(5).tolist(),
                        "keypoints_3d": k.round(4).tolist(),
                    })
        torch.cuda.synchronize()
        times.append(1000 * (time.perf_counter() - t0))
        frames.append({"frame": i, "hands": hands})
        if i % 100 == 0:
            print(f"Bild {i}: {len(hands)} Haende, {times[-1]:.1f} ms", flush=True)
        i += 1

    report = {
        **info,
        "fps": fps,
        "frames": len(frames),
        "with_hands": sum(1 for f in frames if f["hands"]),
        "ms_median": float(np.median(times[5:])) if len(times) > 5 else None,
        "fk_max_error_m": max(checks) if checks else None,
        "gpu": torch.cuda.get_device_name(0),
    }
    (args.out / "haende.json").write_text(json.dumps({"fps": fps, "frames": frames}))
    (args.out / "bericht.json").write_text(json.dumps(report, indent=2))
    print(json.dumps(report, indent=2), flush=True)


if __name__ == "__main__":
    main()
