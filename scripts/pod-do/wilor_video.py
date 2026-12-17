"""WiLoR ueber ein Video (Entscheidung 0021): pro Bild die Haende als MANO-Winkel.

Laeuft AUF DEM POD (poddo-Aufgabe wilor). Pro Bild findet der Detektor von WiLoR die Haende, das Netz
schaetzt global_orient (Handgelenk, Kameraachsen OpenCV) und hand_pose (15 Gelenke, lokal) als Drehmatrizen.
Linke Haende rechnet WiLoR gespiegelt als rechte: Hier stehen sie schon zurueckgespiegelt als linke Hand
(M R M mit M = diag(-1, 1, 1)).

Pruefung, ob die Winkel so gemeint sind: eigene Vorwaertskinematik aus den Winkeln gegen die Gelenke des
MANO-Modells von WiLoR. Ergebnis und Rechenzeit in out/bericht.json.

  python wilor_video.py --wilor $POD_DO_ENV/WiLoR --video video.mp4 --out out [--frames 900]

Mit --punkte (Pose-Punkte von MediaPipe, npz mit image und found) laeuft kein Detektor ueber das ganze Bild.
Die Hand-Boxen kommen aus Handgelenk, Zeigefinger, kleinem Finger und Ellbogen, wie live auf dem Mac. Jede
Hand wird wie live ausgeschnitten, auf --crop Pixel verkleinert und als JPEG kodiert und dekodiert.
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
    p.add_argument(
        "--frames", type=int, default=0, help="nur die ersten N Bilder (0 = alle)"
    )
    p.add_argument("--conf", type=float, default=0.3)
    p.add_argument(
        "--punkte", type=Path, help="Pose-Punkte von MediaPipe statt Detektor"
    )
    p.add_argument(
        "--crop", type=int, default=256, help="Seitenlaenge des Hand-Ausschnitts"
    )
    p.add_argument(
        "--jpeg", type=int, default=85, help="JPEG-Qualitaet des Ausschnitts"
    )
    args = p.parse_args()
    args.out.mkdir(parents=True, exist_ok=True)

    pts = np.load(args.punkte) if args.punkte else None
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
    detector = (
        None if pts is not None else YOLO("./pretrained_models/detector.pt").to(dev)
    )
    mano = model.mano
    info = {
        "mano_cfg": {k: str(v) for k, v in dict(cfg.MANO).items()},
        "flat_hand_mean": bool(getattr(mano, "flat_hand_mean", False)),
        "pose_mean_norm": float(
            torch.as_tensor(getattr(mano, "pose_mean", torch.zeros(1))).norm()
        ),
    }
    print("MANO:", info, flush=True)

    # Eigene Vorwaertskinematik (Gelenke der Ruhehaltung aus dem Modell)
    parents = mano.parents.cpu().numpy().astype(int)

    def fk(go: np.ndarray, hp: np.ndarray, betas: np.ndarray) -> np.ndarray:
        v = mano.v_template + torch.einsum(
            "vcd,d->vc",
            mano.shapedirs,
            torch.as_tensor(
                betas, device=mano.v_template.device, dtype=mano.v_template.dtype
            ),
        )
        J = (mano.J_regressor @ v).detach().cpu().numpy()
        R = np.concatenate([go[None], hp], 0)
        G = np.zeros((16, 3, 3))
        T = np.zeros((16, 3))
        G[0], T[0] = R[0], J[0]
        for i in range(1, 16):
            G[i] = G[parents[i]] @ R[i]
            T[i] = G[parents[i]] @ (J[i] - J[parents[i]]) + T[parents[i]]
        return T - T[0]

    def pose_boxes(i: int) -> list[tuple[bool, np.ndarray]]:
        """Hand-Boxen (x0, y0, x1, y1) aus den Pose-Punkten, angepasst an die Boxen des Detektors."""
        if i >= len(pts["found"]) or not pts["found"][i]:
            return []
        P = pts["image"][i]
        res = []
        for right, o in ((False, 0), (True, 1)):
            w, pk, ix, el = (P[k + o] for k in (15, 17, 19, 13))
            if min(w[2], pk[2], ix[2]) < 0.5:
                continue
            mid = (pk[:2] + ix[:2]) / 2
            size = 0.5 * (
                0.8 * np.linalg.norm(w[:2] - el[:2]) + 2.5 * np.linalg.norm(mid - w[:2])
            )
            if size < 8:
                continue
            res.append((right, np.r_[mid - size / 2, mid + size / 2]))
        return res

    def live_crop(img: np.ndarray, box: np.ndarray) -> tuple[np.ndarray, np.ndarray]:
        """Ausschnitt wie live: doppelte Box, auf crop Pixel, JPEG hin und zurueck. Box im Ausschnitt."""
        c, s = (box[:2] + box[2:]) / 2, box[2] - box[0]
        n = args.crop
        A = np.array(
            [
                [n / (2 * s), 0, n / 2 - c[0] * n / (2 * s)],
                [0, n / (2 * s), n / 2 - c[1] * n / (2 * s)],
            ]
        )
        crop = cv2.warpAffine(
            img, A, (n, n), flags=cv2.INTER_AREA, borderValue=(0, 0, 0)
        )
        _, buf = cv2.imencode(".jpg", crop, [cv2.IMWRITE_JPEG_QUALITY, args.jpeg])
        return cv2.imdecode(buf, cv2.IMREAD_COLOR), np.array(
            [n / 4, n / 4, 3 * n / 4, 3 * n / 4]
        )

    cap = cv2.VideoCapture(args.video)
    fps = cap.get(cv2.CAP_PROP_FPS) or 30
    frames, checks, times, net_times, kb = [], [], [], [], []
    i = 0
    while True:
        ok, img = cap.read()
        if not ok or (args.frames and i >= args.frames):
            break
        t0 = time.perf_counter()
        hands = []
        if detector is not None:
            det = detector(img, conf=args.conf, verbose=False)[0]
            confs = det.boxes.conf.cpu().numpy().reshape(-1)
            boxes = det.boxes.data.cpu().numpy()[:, :4]
            right = det.boxes.cls.cpu().numpy().reshape(-1)
            sets = (
                [ViTDetDataset(cfg, img, boxes, right, rescale_factor=2.0)]
                if len(boxes)
                else []
            )
        else:
            pb = pose_boxes(i)
            confs = np.full(len(pb), np.nan)
            boxes = np.array([b for _, b in pb]).reshape(-1, 4)
            sets, offsets, scales = [], [], []
            for r, b in pb:
                crop, cb = live_crop(img, b)
                sc = args.crop / (2 * (b[2] - b[0]))
                scales.append(sc)
                offsets.append(args.crop / 2 - (b[:2] + b[2:]) / 2 * sc)
                kb.append(
                    len(
                        cv2.imencode(
                            ".jpg", crop, [cv2.IMWRITE_JPEG_QUALITY, args.jpeg]
                        )[1]
                    )
                    / 1024
                )
                sets.append(
                    ViTDetDataset(
                        cfg, crop, cb[None], np.array([float(r)]), rescale_factor=2.0
                    )
                )
            t0 = time.perf_counter()  # Ausschnitt macht live der Mac
        if sets:
            ds = torch.utils.data.ConcatDataset(sets)
            loader = torch.utils.data.DataLoader(ds, batch_size=16, shuffle=False)
            for batch in loader:
                batch = recursive_to(batch, dev)
                torch.cuda.synchronize()
                tn = time.perf_counter()
                with torch.no_grad():
                    out = model(batch)
                torch.cuda.synchronize()
                net_times.append(1000 * (time.perf_counter() - tn))
                mp = out["pred_mano_params"]
                for n in range(batch["img"].shape[0]):
                    is_right = bool(batch["right"][n].item() > 0.5)
                    go = mp["global_orient"][n].reshape(3, 3).float().cpu().numpy()
                    hp = mp["hand_pose"][n].reshape(15, 3, 3).float().cpu().numpy()
                    betas = mp["betas"][n].reshape(-1).float().cpu().numpy()
                    # Pruefung im Raum des Netzes (rechte Hand): eigene Kinematik gegen das MANO-Modell
                    if len(checks) < 200:
                        mo = super(type(mano), mano).forward(
                            global_orient=mp["global_orient"][n : n + 1],
                            hand_pose=mp["hand_pose"][n : n + 1],
                            betas=mp["betas"][n : n + 1],
                            pose2rot=False,
                        )
                        ref = mo.joints[0, :16].float().cpu().numpy()
                        checks.append(
                            float(np.abs(fk(go, hp, betas) - (ref - ref[0])).max())
                        )
                    if not is_right:
                        go, hp = M @ go @ M, M @ hp @ M
                    k = out["pred_keypoints_3d"][n].float().cpu().numpy()
                    if not is_right:
                        k[:, 0] *= -1
                    # 2D-Punkte im Bild (Pixel): normiert im Ausschnitt des Netzes, linke Haende gespiegelt
                    k2 = out["pred_keypoints_2d"][n].float().cpu().numpy().copy()
                    k2[:, 0] *= 1 if is_right else -1
                    k2 = (
                        k2 * float(batch["box_size"][n])
                        + batch["box_center"][n].float().cpu().numpy()
                    )
                    if detector is None:
                        k2 = (k2 - offsets[len(hands)]) / scales[len(hands)]
                    hands.append(
                        {
                            "right": is_right,
                            "conf": None
                            if np.isnan(confs[len(hands)])
                            else float(confs[len(hands)]),
                            "box": boxes[len(hands)].round(1).tolist(),
                            "global_orient": go.round(5).tolist(),
                            "hand_pose": hp.round(5).tolist(),
                            "keypoints_3d": k.round(4).tolist(),
                            "keypoints_2d": k2.round(1).tolist(),
                        }
                    )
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
        "mode": "punkte" if detector is None else "detektor",
        "ms_median": float(np.median(times[5:])) if len(times) > 5 else None,
        "ms_net_median": float(np.median(net_times[5:]))
        if len(net_times) > 5
        else None,
        "crop_kb_median": float(np.median(kb)) if kb else None,
        "fk_max_error_m": max(checks) if checks else None,
        "gpu": torch.cuda.get_device_name(0),
    }
    (args.out / "haende.json").write_text(json.dumps({"fps": fps, "frames": frames}))
    (args.out / "bericht.json").write_text(json.dumps(report, indent=2))
    print(json.dumps(report, indent=2), flush=True)


if __name__ == "__main__":
    main()
