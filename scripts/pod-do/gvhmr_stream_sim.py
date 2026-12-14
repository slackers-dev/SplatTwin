"""Simuliert GVHMR als Live-Tracker mit kurzer Verzoegerung. Laeuft AUF DEM POD (poddo-Aufgabe gvhmr).

Voraussetzung: tools/demo/demo.py -s ist schon gelaufen und hat die Vorverarbeitung (Box, ViTPose,
HMR2-Merkmale) und das volle Offline-Ergebnis abgelegt. Dieses Skript rechnet dann jedes Bild t so, wie es
live ginge: Das Netz sieht nur die letzten Bilder bis t+D (D = Verzoegerung in Bildern), hoechstens
`--window` Bilder, und gibt die Pose von Bild t aus. Verglichen wird mit dem vollen Offline-Ergebnis.

Dazu misst es, wie lange die Teile pro Bild brauchen, die live fuer jedes neue Bild laufen muessten
(ViTPose, HMR2-Merkmale, Netz auf einem Fenster).

Ausgabe in --out:
  bericht.md, bericht.json   Kennzahlen pro Verzoegerung und Rechenzeiten
  fehler.png                 Fehler ueber die Zeit pro Verzoegerung
  posen_offline.npz, posen_d<D>.npz   SMPL-X-Parameter pro Bild (incam und global), zum Abspielen
"""

from __future__ import annotations

import argparse
import json
import os
import sys
import time
from pathlib import Path

import numpy as np


def parse_args() -> argparse.Namespace:
    p = argparse.ArgumentParser()
    p.add_argument("--gvhmr", required=True, help="GVHMR-Ordner (Repo)")
    p.add_argument("--video", required=True, help="dasselbe Video wie fuer demo.py")
    p.add_argument("--out", required=True)
    p.add_argument(
        "--output-root", required=True, help="dasselbe --output_root wie fuer demo.py"
    )
    p.add_argument(
        "--delays", default="0,5,10,15,30", help="Verzoegerungen in Bildern, mit Komma"
    )
    p.add_argument(
        "--window", type=int, default=120, help="Bilder im Fenster (max_len des Netzes)"
    )
    p.add_argument(
        "--fps", type=float, default=30.0, help="demo.py schreibt das Video mit 30 fps"
    )
    p.add_argument(
        "--warmup",
        type=int,
        default=30,
        help="erste Bilder nicht auswerten (Fenster zu kurz)",
    )
    p.add_argument("--max-frames", type=int, default=0, help="0 = alle")
    p.add_argument("--f-mm", type=int, default=None)
    return p.parse_args()


def main() -> None:
    args = parse_args()
    out = Path(args.out).resolve()
    output_root = Path(args.output_root).resolve()
    video = Path(args.video).resolve()
    out.mkdir(parents=True, exist_ok=True)

    # hmr4d wechselt beim Import ins Repo (os.chdir), darum vorher alle Pfade absolut machen
    sys.path.insert(0, str(Path(args.gvhmr).resolve()))
    os.chdir(args.gvhmr)

    import torch
    from hmr4d.configs import register_store_gvhmr

    # meldet model/gvhmr/gvhmr_pl_demo bei Hydra an (MainStore.store beim Import), wie in demo.py
    from hmr4d.model.gvhmr.gvhmr_pl_demo import DemoPL  # noqa: F401
    from hmr4d.utils.geo.hmr_cam import create_camera_sensor, estimate_K
    from hmr4d.utils.geo_transform import compute_cam_angvel
    from hmr4d.utils.smplx_utils import make_smplx
    from hmr4d.utils.video_io_utils import get_video_lwh
    from hydra import compose, initialize_config_module
    from hydra.utils import instantiate
    from pytorch3d.transforms import axis_angle_to_matrix

    with initialize_config_module(version_base="1.3", config_module="hmr4d.configs"):
        overrides = [
            f"video_name={video.stem}",
            "static_cam=True",
            "verbose=False",
            "use_dpvo=False",
            f"output_root={output_root}",
        ]
        if args.f_mm is not None:
            overrides.append(f"f_mm={args.f_mm}")
        register_store_gvhmr()
        cfg = compose(config_name="demo", overrides=overrides)

    paths = cfg.paths
    for key in ("bbx", "vitpose", "vit_features"):
        if not Path(paths[key]).exists():
            sys.exit(
                f"FEHLER: {paths[key]} fehlt, zuerst tools/demo/demo.py --video {video} -s laufen lassen"
            )

    length, width, height = get_video_lwh(cfg.video_path)
    K = (
        create_camera_sensor(width, height, args.f_mm)[2]
        if args.f_mm
        else estimate_K(width, height)
    )
    data = {
        "bbx_xys": torch.load(paths.bbx)["bbx_xys"].float(),
        "kp2d": torch.load(paths.vitpose).float(),
        "K_fullimg": K.repeat(length, 1, 1).float(),
        # feste Kamera: keine Drehung zwischen den Bildern
        "cam_angvel": compute_cam_angvel(torch.eye(3).repeat(length, 1, 1)),
        "f_imgseq": torch.load(paths.vit_features).float(),
    }
    n = length if args.max_frames <= 0 else min(length, args.max_frames)
    data = {k: v[:n] for k, v in data.items()}
    print(
        f"Video {video.name}: {n} Bilder, {width}x{height}, Fenster {args.window}",
        flush=True,
    )

    model = instantiate(cfg.model, _recursive_=False)
    model.load_pretrained_model(cfg.ckpt_path)
    model = model.eval().cuda()

    def predict(a: int, b: int) -> dict:
        part = {k: v[a:b] for k, v in data.items()}
        part["length"] = torch.tensor(b - a)
        return model.predict(part, static_cam=True)

    def collect(pred: dict, idx: slice | int) -> dict:
        res = {}
        for space in ("incam", "global"):
            for k, v in pred[f"smpl_params_{space}"].items():
                res[f"{space}_{k}"] = v[idx].detach().float().cpu().numpy()
        return res

    # --- Offline: ganzes Video auf einmal, wie demo.py ---
    torch.cuda.synchronize()
    t0 = time.perf_counter()
    offline = collect(predict(0, n), slice(None))
    torch.cuda.synchronize()
    offline_s = time.perf_counter() - t0
    np.savez_compressed(out / "posen_offline.npz", **offline, fps=args.fps)
    print(f"Offline: {offline_s:.2f} s fuer {n} Bilder", flush=True)

    # --- Live mit Verzoegerung D: Fenster [max(0, t+D+1-W), t+D+1), Pose von Bild t ---
    delays = [int(x) for x in args.delays.split(",") if x.strip()]
    online: dict[int, dict] = {}
    call_ms: dict[int, float] = {}
    for d in delays:
        rows: list[dict] = []
        times = []
        for t in range(n):
            b = min(n, t + d + 1)
            a = max(0, b - args.window)
            if b - a < 2:  # ein einzelnes Bild geht durch die Glaettung nicht
                a, b = 0, min(n, 2)
            torch.cuda.synchronize()
            t0 = time.perf_counter()
            pred = predict(a, b)
            torch.cuda.synchronize()
            times.append(time.perf_counter() - t0)
            rows.append(collect(pred, t - a))
            if t % 300 == 0:
                print(f"  D={d}: Bild {t}/{n}", flush=True)
        online[d] = {k: np.stack([r[k] for r in rows]) for k in rows[0]}
        call_ms[d] = 1000 * float(np.median(times[args.warmup :] or times))
        np.savez_compressed(out / f"posen_d{d}.npz", **online[d], fps=args.fps)
        print(f"D={d}: Netz pro Bild (Median) {call_ms[d]:.1f} ms", flush=True)

    # --- Kennzahlen ---
    smplx = make_smplx("supermotion").cuda().eval()

    @torch.no_grad()
    def joints(p: dict) -> np.ndarray:
        """22 Koerpergelenke im Kamerasystem, Becken im Ursprung (mm)."""
        res = []
        for s in range(0, len(p["incam_body_pose"]), 512):
            sl = slice(s, s + 512)
            o = smplx(
                body_pose=torch.from_numpy(p["incam_body_pose"][sl]).cuda(),
                betas=torch.from_numpy(p["incam_betas"][sl]).cuda(),
                global_orient=torch.from_numpy(p["incam_global_orient"][sl]).cuda(),
            )
            j = o.joints[:, :22]
            res.append((j - j[:, :1]).cpu().numpy() * 1000)
        return np.concatenate(res)

    def rot_deg(a: np.ndarray, b: np.ndarray) -> np.ndarray:
        """Winkel zwischen Drehungen (Achse-Winkel, letzte Achse 3) in Grad."""
        ra = axis_angle_to_matrix(torch.from_numpy(a).reshape(-1, 3))
        rb = axis_angle_to_matrix(torch.from_numpy(b).reshape(-1, 3))
        tr = (ra.transpose(-1, -2) @ rb).diagonal(dim1=-2, dim2=-1).sum(-1)
        ang = torch.rad2deg(torch.arccos(((tr - 1) / 2).clamp(-1, 1)))
        return ang.reshape(
            a.shape[:-1] if a.shape[-1] == 3 else (a.shape[0], -1)
        ).numpy()

    def jitter(j: np.ndarray) -> float:
        """mittlere Beschleunigung der Gelenke in m/s^2."""
        acc = j[2:] - 2 * j[1:-1] + j[:-2]
        return float(np.linalg.norm(acc, axis=-1).mean() / 1000 * args.fps**2)

    ev = slice(args.warmup, n)
    j_off = joints(offline)
    report = {
        "video": video.name,
        "bilder": n,
        "fps": args.fps,
        "fenster": args.window,
        "gpu": torch.cuda.get_device_name(),
        "offline_s": offline_s,
        "offline_jitter_m_s2": jitter(j_off[ev]),
        "verzoegerungen": {},
    }
    curves = {}
    for d, p in online.items():
        j_on = joints(p)
        mpjpe = np.linalg.norm(j_on - j_off, axis=-1).mean(-1)  # pro Bild, mm
        pose_err = rot_deg(
            p["incam_body_pose"].reshape(n, 21, 3),
            offline["incam_body_pose"].reshape(n, 21, 3),
        )
        orient_err = rot_deg(p["incam_global_orient"], offline["incam_global_orient"])
        curves[d] = mpjpe
        report["verzoegerungen"][str(d)] = {
            "verzoegerung_ms": 1000 * d / args.fps,
            "mpjpe_mm_mittel": float(mpjpe[ev].mean()),
            "mpjpe_mm_p95": float(np.percentile(mpjpe[ev], 95)),
            "gelenkwinkel_grad_mittel": float(pose_err[ev].mean()),
            "ausrichtung_grad_mittel": float(orient_err[ev].mean()),
            "ausrichtung_grad_p95": float(np.percentile(orient_err[ev], 95)),
            "jitter_m_s2": jitter(j_on[ev]),
            "netz_ms_pro_bild": call_ms[d],
        }

    report["vorverarbeitung_ms_pro_bild"] = time_frontend(cfg, video, data["bbx_xys"])
    (out / "bericht.json").write_text(json.dumps(report, indent=2))
    write_markdown(report, out / "bericht.md")
    plot(curves, args, out / "fehler.png")
    print((out / "bericht.md").read_text(), flush=True)


def time_frontend(cfg, video: Path, bbx_xys, frames: int = 64) -> dict:
    """Rechenzeit pro Bild mit Batch 1, wie live: ViTPose (mit und ohne Flip) und HMR2-Merkmale."""
    import torch
    from hmr4d.utils.preproc import Extractor, VitPoseExtractor
    from hmr4d.utils.preproc.vitfeat_extractor import get_batch
    from hmr4d.utils.video_io_utils import read_video_np

    frames = min(frames, len(bbx_xys))
    imgs_np = read_video_np(cfg.video_path, start_frame=0, end_frame=frames)
    imgs, _ = get_batch(imgs_np, bbx_xys[:frames], img_ds=1.0, path_type="np")
    imgs = imgs.cuda()
    vitpose = VitPoseExtractor(tqdm_leave=False).pose
    hmr2 = Extractor(tqdm_leave=False).extractor

    def bench(fn, half: bool) -> float:
        ts = []
        for i in range(frames):
            x = imgs[i : i + 1]
            torch.cuda.synchronize()
            t0 = time.perf_counter()
            with (
                torch.no_grad(),
                torch.autocast("cuda", dtype=torch.float16, enabled=half),
            ):
                fn(x)
            torch.cuda.synchronize()
            ts.append(time.perf_counter() - t0)
        return 1000 * float(np.median(ts[5:]))

    def vp_flip(x):
        c = x[:, :, :, 32:224]
        return vitpose(torch.cat([c, c.flip(3)]))

    def vp(x):
        return vitpose(x[:, :, :, 32:224])

    def feat(x):
        return hmr2({"img": x})

    res = {}
    for half in (False, True):
        tag = "fp16" if half else "fp32"
        res[f"vitpose_flip_{tag}"] = bench(vp_flip, half)
        res[f"vitpose_ohne_flip_{tag}"] = bench(vp, half)
        res[f"hmr2_merkmale_{tag}"] = bench(feat, half)
    return res


def write_markdown(r: dict, path: Path) -> None:
    lines = [
        f"# GVHMR live simuliert: {r['video']}",
        "",
        f"{r['bilder']} Bilder mit {r['fps']:.0f} fps, Fenster {r['fenster']} Bilder, GPU {r['gpu']}.",
        f"Offline (ganzes Video): {r['offline_s']:.2f} s, Jitter {r['offline_jitter_m_s2']:.2f} m/s².",
        "",
        "Fehler gegenüber dem vollen Offline-Ergebnis (nicht gegenüber der Wahrheit):",
        "",
        "| Verzögerung | MPJPE Ø | MPJPE p95 | Gelenkwinkel Ø | Ausrichtung Ø | Ausrichtung p95 | Jitter | Netz/Bild |",
        "|---|---|---|---|---|---|---|---|",
    ]
    for d, v in r["verzoegerungen"].items():
        lines.append(
            f"| {d} Bilder ({v['verzoegerung_ms']:.0f} ms) | {v['mpjpe_mm_mittel']:.1f} mm | "
            f"{v['mpjpe_mm_p95']:.1f} mm | {v['gelenkwinkel_grad_mittel']:.1f}° | "
            f"{v['ausrichtung_grad_mittel']:.1f}° | {v['ausrichtung_grad_p95']:.1f}° | "
            f"{v['jitter_m_s2']:.2f} m/s² | {v['netz_ms_pro_bild']:.1f} ms |"
        )
    lines += ["", "Vorverarbeitung pro Bild (Batch 1, Median):", ""]
    for k, v in r["vorverarbeitung_ms_pro_bild"].items():
        lines.append(f"- {k}: {v:.1f} ms")
    lines += [
        "",
        "MPJPE: mittlerer Abstand der 22 Körpergelenke, Becken im Ursprung, im Kamerasystem.",
        "Ausrichtung: Drehung des ganzen Körpers gegenüber der Kamera. Jitter: mittlere Beschleunigung der Gelenke.",
        "",
    ]
    path.write_text("\n".join(lines))


def plot(curves: dict, args, path: Path) -> None:
    import matplotlib

    matplotlib.use("Agg")
    import matplotlib.pyplot as plt

    fig, ax = plt.subplots(figsize=(10, 4))
    for d, c in curves.items():
        t = np.arange(len(c)) / args.fps
        ax.plot(t, c, lw=0.8, label=f"D = {d} ({1000 * d / args.fps:.0f} ms)")
    ax.set_xlabel("Zeit (s)")
    ax.set_ylabel("Abstand zu offline (mm)")
    ax.legend()
    ax.grid(alpha=0.3)
    fig.tight_layout()
    fig.savefig(path, dpi=120)


if __name__ == "__main__":
    main()
