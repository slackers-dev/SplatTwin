"""Nur das GVHMR-Netz, ohne die grossen Bildmodelle: Wie gut wird es mit den Punkten von MediaPipe?

Frage: GVHMR wurde zum Teil ohne Bildmerkmale trainiert (AMASS, f_imgseq = 0). Reicht das Netz allein mit
den 2D-Punkten von MediaPipe, um die Posen von MediaPipe natuerlicher zu machen, ganz ohne Pod?

Live simuliert wie gvhmr_stream_sim.py (Fenster 120, Verzoegerung D), ohne Nachbearbeitung wie der Server.
Varianten (Punkte, Box, Bildmerkmale):
  voll         ViTPose, YOLO, HMR2           = heutiger Server
  vitpose_0    ViTPose, YOLO, Nullen
  vitpose_none ViTPose, YOLO, keine (Embedder aus)
  mp_hmr2      MediaPipe, Box aus MediaPipe, HMR2
  mp_0         MediaPipe, Box aus MediaPipe, Nullen        = Netz auf dem Mac
  mp_none      MediaPipe, Box aus MediaPipe, keine
Verglichen wird mit GVHMR offline (ganzes Video, mit Nachbearbeitung), dazu die Weltpunkte von MediaPipe
selbst ueber Knochenrichtungen und schwankende Knochenlaengen.

Braucht die Vorverarbeitung von tools/demo/demo.py (bbx.pt, vitpose.pt, vit_features.pt) und die Punkte
von scripts/gvhmr-stream/mediapipe_punkte.py.
"""

from __future__ import annotations

import argparse
import json
import os
import sys
import time
from pathlib import Path

import numpy as np

WINDOW = 120
# MediaPipe-Index je COCO-17-Punkt (Reihenfolge von ViTPose)
COCO_FROM_MP = [0, 2, 5, 7, 8, 11, 12, 13, 14, 15, 16, 23, 24, 25, 26, 27, 28]
# Knochen (von, nach): SMPL-X-Gelenk und MediaPipe-Punkt
BONES_SMPLX = [(16, 18), (18, 20), (17, 19), (19, 21), (1, 4), (4, 7), (2, 5), (5, 8)]
BONES_MP = [
    (11, 13),
    (13, 15),
    (12, 14),
    (14, 16),
    (23, 25),
    (25, 27),
    (24, 26),
    (26, 28),
]
BONE_NAMES = [
    "Oberarm l",
    "Unterarm l",
    "Oberarm r",
    "Unterarm r",
    "Oberschenkel l",
    "Unterschenkel l",
    "Oberschenkel r",
    "Unterschenkel r",
]
# 12 Gelenke, die beide haben: Schultern, Ellbogen, Handgelenke, Hueften, Knie, Knoechel
J12_SMPLX = [16, 17, 18, 19, 20, 21, 1, 2, 4, 5, 7, 8]
J12_MP = [11, 12, 13, 14, 15, 16, 23, 24, 25, 26, 27, 28]


def parse_args() -> argparse.Namespace:
    p = argparse.ArgumentParser()
    p.add_argument("--gvhmr", required=True)
    p.add_argument("--video", required=True)
    p.add_argument("--output-root", required=True)
    p.add_argument("--mediapipe", required=True)
    p.add_argument("--out", required=True)
    p.add_argument("--delays", default="0,10")
    p.add_argument("--warmup", type=int, default=90)
    return p.parse_args()


def gvhmr_box(pts: np.ndarray) -> list[float]:
    """Box wie scripts/gvhmr-stream/client.py und GvhmrClient.swift."""
    x0, y0 = pts.min(0)
    x1, y1 = pts.max(0)
    y0 -= 0.08 * (y1 - y0)
    bw, bh = x1 - x0, y1 - y0
    if bw > 0.75 * bh:
        bh = bw / 0.75
    else:
        bw = bh * 0.75
    return [float((x0 + x1) / 2), float((y0 + y1) / 2), float(max(bw, bh) * 1.2)]


def main() -> None:
    args = parse_args()
    out = Path(args.out).resolve()
    out.mkdir(parents=True, exist_ok=True)
    output_root = Path(args.output_root).resolve()
    video = Path(args.video).resolve()
    mpz = np.load(Path(args.mediapipe).resolve())
    sys.path.insert(0, str(Path(args.gvhmr).resolve()))
    os.chdir(args.gvhmr)

    import torch
    from hmr4d.configs import register_store_gvhmr
    from hmr4d.model.gvhmr.gvhmr_pl_demo import DemoPL  # noqa: F401
    from hmr4d.utils.geo.hmr_cam import (
        compute_bbox_info_bedlam,
        estimate_K,
        normalize_kp2d,
    )
    from hmr4d.utils.geo_transform import compute_cam_angvel
    from hmr4d.utils.smplx_utils import make_smplx
    from hmr4d.utils.video_io_utils import get_video_lwh
    from hydra import compose, initialize_config_module
    from hydra.utils import instantiate
    from pytorch3d.transforms import axis_angle_to_matrix

    with initialize_config_module(version_base="1.3", config_module="hmr4d.configs"):
        register_store_gvhmr()
        cfg = compose(
            config_name="demo",
            overrides=[
                f"video_name={video.stem}",
                "static_cam=True",
                "verbose=False",
                "use_dpvo=False",
                f"output_root={output_root}",
            ],
        )
    n, width, height = get_video_lwh(cfg.video_path)
    n = min(n, len(mpz["image"]))
    K = estimate_K(width, height).float()
    bbx_yolo = torch.load(cfg.paths.bbx)["bbx_xys"].float()[:n]
    kp_vitpose = torch.load(cfg.paths.vitpose).float()[:n]
    feats = torch.load(cfg.paths.vit_features).float()[:n]

    # MediaPipe: COCO-17 mit visibility als Sicherheit, Box wie live (ohne Person: letzte Box, Punkte unsicher)
    img = mpz["image"][:n]
    found = mpz["found"][:n]
    kp_mp = torch.from_numpy(img[:, COCO_FROM_MP]).float()
    boxes, last = [], [width / 2, height / 2, float(max(width, height))]
    for i in range(n):
        vis = img[i, :, 2] > 0.3
        if found[i] and vis.sum() >= 4:
            last = gvhmr_box(img[i, vis, :2])
        boxes.append(last)
    bbx_mp = torch.tensor(boxes).float()
    kp_mp[~torch.from_numpy(found)] = 0

    model = instantiate(cfg.model, _recursive_=False)
    model.load_pretrained_model(cfg.ckpt_path)
    model = model.eval().cuda()
    pipe = model.pipeline
    net = pipe.denoiser3d
    n_params = sum(p.numel() for p in net.parameters())
    print(f"Netz: {n_params / 1e6:.1f} Mio. Parameter", flush=True)

    # --- Referenz: offline mit Nachbearbeitung, wie demo.py ---
    with torch.no_grad():
        pred = model.predict(
            {
                "length": torch.tensor(n),
                "kp2d": kp_vitpose,
                "bbx_xys": bbx_yolo,
                "K_fullimg": K.repeat(n, 1, 1),
                "cam_angvel": compute_cam_angvel(torch.eye(3).repeat(n, 1, 1)),
                "f_imgseq": feats,
            },
            static_cam=True,
        )
    offline = {k: v.float().cpu().numpy() for k, v in pred["smpl_params_incam"].items()}

    angvel = torch.tensor([1.0, 0, 0, 0, 1, 0], device="cuda")
    if pipe.args.normalize_cam_angvel:
        angvel = (angvel - pipe.cam_angvel_mean) / pipe.cam_angvel_std

    @torch.no_grad()
    def simulate(kp, bbx, feat_mode: str, d: int) -> dict:
        """Live mit Verzoegerung d: pro Bild t ein Fenster [b-120, b), b = t+d+1. feat_mode: hmr2|0|none"""
        obs_all = normalize_kp2d(kp.cuda(), bbx.cuda())  # (n, 17, 3)
        cliff_all = compute_bbox_info_bedlam(bbx[None].cuda(), K[None].cuda())[0]
        feat_all = feats.cuda()
        rows = []
        chunk = 128
        for s in range(0, n, chunk):
            ts = list(range(s, min(n, s + chunk)))
            B = len(ts)
            obs = torch.zeros(B, WINDOW, 17, 3, device="cuda")
            cliff = torch.zeros(B, WINDOW, 3, device="cuda")
            f_img = torch.zeros(B, WINDOW, 1024, device="cuda")
            length = torch.zeros(B, dtype=torch.long, device="cuda")
            idx = []
            for i, t in enumerate(ts):
                b = min(n, t + d + 1)
                a = max(0, b - WINDOW)
                obs[i, : b - a] = obs_all[a:b]
                cliff[i, : b - a] = cliff_all[a:b]
                if feat_mode == "hmr2":
                    f_img[i, : b - a] = feat_all[a:b]
                length[i] = b - a
                idx.append(t - a)
            o = net(
                length=length,
                obs=obs,
                f_cliffcam=cliff,
                f_cam_angvel=angvel.reshape(1, 1, 6).expand(B, WINDOW, 6),
                f_imgseq=None if feat_mode == "none" else f_img,
            )
            rows.append(o["pred_x"][torch.arange(B), torch.tensor(idx)])
        x = torch.cat(rows)[None]  # (1, n, 151)
        dec = pipe.endecoder.decode(x)
        return {
            k: dec[k][0].float().cpu().numpy()
            for k in ("body_pose", "betas", "global_orient")
        }

    variants = {
        "voll": (kp_vitpose, bbx_yolo, "hmr2"),
        "vitpose_0": (kp_vitpose, bbx_yolo, "0"),
        "vitpose_none": (kp_vitpose, bbx_yolo, "none"),
        "mp_hmr2": (kp_mp, bbx_mp, "hmr2"),
        "mp_0": (kp_mp, bbx_mp, "0"),
        "mp_none": (kp_mp, bbx_mp, "none"),
    }
    delays = [int(x) for x in args.delays.split(",")]
    results: dict[str, dict] = {}
    for name, (kp, bbx, fm) in variants.items():
        for d in delays:
            t0 = time.perf_counter()
            results[f"{name}_d{d}"] = simulate(kp, bbx, fm, d)
            print(
                f"{name} D={d}: {time.perf_counter() - t0:.1f} s",
                flush=True,
            )

    # --- Kennzahlen ---
    smplx = make_smplx("supermotion").cuda().eval()

    @torch.no_grad()
    def joints(p: dict) -> np.ndarray:
        """22 Gelenke im Kamerasystem, Becken im Ursprung (mm)."""
        res = []
        for s in range(0, len(p["body_pose"]), 512):
            sl = slice(s, s + 512)
            o = smplx(
                body_pose=torch.from_numpy(p["body_pose"][sl]).cuda(),
                betas=torch.from_numpy(p["betas"][sl]).cuda(),
                global_orient=torch.from_numpy(p["global_orient"][sl]).cuda(),
            )
            j = o.joints[:, :22]
            res.append((j - j[:, :1]).cpu().numpy() * 1000)
        return np.concatenate(res)

    def rot_deg(a: np.ndarray, b: np.ndarray) -> np.ndarray:
        ra = axis_angle_to_matrix(torch.from_numpy(a).reshape(-1, 3))
        rb = axis_angle_to_matrix(torch.from_numpy(b).reshape(-1, 3))
        tr = (ra.transpose(-1, -2) @ rb).diagonal(dim1=-2, dim2=-1).sum(-1)
        return torch.rad2deg(torch.arccos(((tr - 1) / 2).clamp(-1, 1))).numpy()

    def bone_dirs(j: np.ndarray, bones) -> np.ndarray:
        v = np.stack([j[:, b] - j[:, a] for a, b in bones], 1)
        return v / (np.linalg.norm(v, axis=-1, keepdims=True) + 1e-9)

    def bone_err(da: np.ndarray, db: np.ndarray) -> np.ndarray:
        return np.degrees(np.arccos(np.clip((da * db).sum(-1), -1, 1)))  # (n, 8)

    def jitter(j: np.ndarray) -> float:
        acc = j[2:] - 2 * j[1:-1] + j[:-2]
        return float(np.linalg.norm(acc, axis=-1).mean() / 1000 * 30**2)

    ev = np.arange(n) >= args.warmup
    ev_mp = ev & found
    j_off = joints(offline)
    dir_off = bone_dirs(j_off, BONES_SMPLX)
    report: dict = {
        "video": video.name,
        "bilder": n,
        "netz_parameter_mio": n_params / 1e6,
        "offline_jitter_12_m_s2": jitter(j_off[ev][:, J12_SMPLX]),
        "varianten": {},
    }

    # MediaPipe selbst (Weltpunkte): Knochenrichtung, Jitter, Knochenlaengen
    world = mpz["world"][:n] * 1000  # mm
    dir_mp = bone_dirs(world, BONES_MP)
    e_mp = bone_err(dir_mp, dir_off)
    lens = np.stack(
        [np.linalg.norm(world[:, b] - world[:, a], axis=-1) for a, b in BONES_MP], 1
    )
    lens = lens[ev_mp]
    report["mediapipe_welt"] = {
        "knochenrichtung_grad_mittel": float(e_mp[ev_mp].mean()),
        "knochenrichtung_grad_p95": float(np.percentile(e_mp[ev_mp], 95)),
        "knochenrichtung_grad_je_knochen": {
            k: float(v) for k, v in zip(BONE_NAMES, e_mp[ev_mp].mean(0), strict=True)
        },
        "jitter_12_m_s2": jitter(world[ev_mp][:, J12_MP]),
        "knochenlaenge_schwankung_prozent": float(
            (lens.std(0) / lens.mean(0)).mean() * 100
        ),
    }
    for key, p in results.items():
        j = joints(p)
        e_dir = bone_err(bone_dirs(j, BONES_SMPLX), dir_off)
        mpjpe = np.linalg.norm(j - j_off, axis=-1).mean(-1)
        pose_err = rot_deg(p["body_pose"], offline["body_pose"]).reshape(n, 21)
        orient_err = rot_deg(p["global_orient"], offline["global_orient"])
        report["varianten"][key] = {
            "mpjpe_mm_mittel": float(mpjpe[ev].mean()),
            "mpjpe_mm_p95": float(np.percentile(mpjpe[ev], 95)),
            "gelenkwinkel_grad_mittel": float(pose_err[ev].mean()),
            "ausrichtung_grad_mittel": float(orient_err[ev].mean()),
            "knochenrichtung_grad_mittel": float(e_dir[ev_mp].mean()),
            "knochenrichtung_grad_p95": float(np.percentile(e_dir[ev_mp], 95)),
            "knochenrichtung_grad_je_knochen": {
                k: float(v)
                for k, v in zip(BONE_NAMES, e_dir[ev_mp].mean(0), strict=True)
            },
            "jitter_12_m_s2": jitter(j[ev][:, J12_SMPLX]),
        }
        if key.endswith(("_d10", "_d0")):
            np.savez_compressed(out / f"posen_{key}.npz", **p)

    report["netz_ms"] = bench(torch, net, angvel)
    (out / "bericht_lift.json").write_text(json.dumps(report, indent=2))
    write_markdown(report, out / "bericht_lift.md")
    print((out / "bericht_lift.md").read_text(), flush=True)


def bench(torch, net, angvel) -> dict:
    """Ein Fenster (Batch 1, 120 Bilder) ohne Bildmerkmale: GPU fp32 und CPU mit 1, 4 und 8 Strängen."""
    res = {}

    def inputs(dev):
        return {
            "length": torch.tensor([WINDOW], device=dev),
            "obs": torch.rand(1, WINDOW, 17, 3, device=dev),
            "f_cliffcam": torch.rand(1, WINDOW, 3, device=dev),
            "f_cam_angvel": angvel.to(dev).reshape(1, 1, 6).expand(1, WINDOW, 6),
            "f_imgseq": torch.zeros(1, WINDOW, 1024, device=dev),
        }

    with torch.no_grad():
        x = inputs("cuda")
        for _ in range(5):
            net(**x)
        torch.cuda.synchronize()
        t0 = time.perf_counter()
        for _ in range(50):
            net(**x)
        torch.cuda.synchronize()
        res["gpu_fp32"] = 1000 * (time.perf_counter() - t0) / 50
        cpu = net.float().cpu()
        x = inputs("cpu")
        for threads in (1, 4, 8):
            torch.set_num_threads(threads)
            for _ in range(3):
                cpu(**x)
            t0 = time.perf_counter()
            for _ in range(20):
                cpu(**x)
            res[f"cpu_{threads}_straenge"] = 1000 * (time.perf_counter() - t0) / 20
        net.cuda()
    return {k: round(v, 2) for k, v in res.items()}


def write_markdown(r: dict, path: Path) -> None:
    m = r["mediapipe_welt"]
    lines = [
        f"# Nur das GVHMR-Netz, mit Punkten von MediaPipe ({r['video']}, {r['bilder']} Bilder)",
        "",
        f"Netz: {r['netz_parameter_mio']:.1f} Mio. Parameter. Rechenzeit pro Fenster: {r['netz_ms']}",
        "",
        "Verglichen mit GVHMR offline (ganzes Video, Nachbearbeitung). Knochenrichtung: Winkel von Ober- und",
        "Unterarm, Ober- und Unterschenkel im Kamerasystem, auch fuer die Weltpunkte von MediaPipe.",
        "",
        "| Variante | MPJPE mm | Gelenkwinkel ° | Ausrichtung ° | Knochenrichtung ° (p95) | Jitter m/s² |",
        "|---|---|---|---|---|---|",
        (
            f"| MediaPipe Weltpunkte | – | – | – | {m['knochenrichtung_grad_mittel']:.1f} "
            f"({m['knochenrichtung_grad_p95']:.1f}) | {m['jitter_12_m_s2']:.1f} |"
        ),
    ]
    for k, v in r["varianten"].items():
        lines.append(
            f"| {k} | {v['mpjpe_mm_mittel']:.1f} | {v['gelenkwinkel_grad_mittel']:.1f} | "
            f"{v['ausrichtung_grad_mittel']:.1f} | {v['knochenrichtung_grad_mittel']:.1f} "
            f"({v['knochenrichtung_grad_p95']:.1f}) | {v['jitter_12_m_s2']:.1f} |"
        )
    lines += [
        f"| offline (Referenz) | 0 | 0 | 0 | 0 | {r['offline_jitter_12_m_s2']:.1f} |",
        "",
        (
            f"Knochenlängen von MediaPipe schwanken im Mittel um {m['knochenlaenge_schwankung_prozent']:.1f} %"
            " (SMPL-X: fest)."
        ),
        "",
        "Knochenrichtung je Knochen (Grad): MediaPipe Weltpunkte / mp_0_d10 / voll_d10",
        "",
    ]
    a = m["knochenrichtung_grad_je_knochen"]
    b = r["varianten"].get("mp_0_d10", {}).get("knochenrichtung_grad_je_knochen", {})
    c = r["varianten"].get("voll_d10", {}).get("knochenrichtung_grad_je_knochen", {})
    for k in a:
        lines.append(f"- {k}: {a[k]:.1f} / {b.get(k, 0):.1f} / {c.get(k, 0):.1f}")
    path.write_text("\n".join(lines) + "\n")


if __name__ == "__main__":
    main()
