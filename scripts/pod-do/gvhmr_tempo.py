"""Misst, wo die Zeit von GVHMR im Live-Betrieb hingeht und was sie senkt. Laeuft AUF DEM POD (Aufgabe
gvhmr-tempo). Eingaben sind Zufallsdaten in den richtigen Formen: Die Rechenzeit haengt nicht vom Inhalt ab.

Gemessen pro Aufruf, jeweils Wandzeit (mit synchronize) und reine GPU-Zeit (CUDA-Events). Ist die
GPU-Zeit viel kleiner als die Wandzeit, wartet die GPU auf Python (Overhead), nicht umgekehrt.

1. GVHMR auf einem Fenster von 120 Bildern, aufgeteilt in Netz, Dekodieren, Weltkoordinaten,
   Fusskontakte und IK. Varianten: mit Nachbearbeitung (wie demo.py), ohne, nur Netz, Netz in fp16.
2. ViTPose und HMR2-Merkmale mit 1, 2 und 4 Bildern pro Aufruf: eager fp32, eager fp16 (Modell in
   half), torch.compile (reduce-overhead, nutzt CUDA Graphs).
3. Ein Profil (torch.profiler) eines vollen GVHMR-Aufrufs, die teuersten Operationen.

Ausgabe in --out: tempo.md, tempo.json, profil.txt
"""

from __future__ import annotations

import argparse
import json
import os
import platform
import subprocess
import sys
import time
import traceback
from collections import defaultdict
from pathlib import Path

import numpy as np


def parse_args() -> argparse.Namespace:
    p = argparse.ArgumentParser()
    p.add_argument("--gvhmr", required=True)
    p.add_argument("--out", required=True)
    p.add_argument("--window", type=int, default=120)
    p.add_argument("--reps", type=int, default=40)
    return p.parse_args()


def main() -> None:
    args = parse_args()
    out = Path(args.out).resolve()
    out.mkdir(parents=True, exist_ok=True)
    sys.path.insert(0, str(Path(args.gvhmr).resolve()))
    os.chdir(args.gvhmr)

    import torch
    from hmr4d.configs import register_store_gvhmr

    # meldet model/gvhmr/gvhmr_pl_demo bei Hydra an (MainStore.store beim Import)
    from hmr4d.model.gvhmr.gvhmr_pl_demo import DemoPL  # noqa: F401
    from hydra import compose, initialize_config_module
    from hydra.utils import instantiate

    torch.backends.cudnn.benchmark = True
    with initialize_config_module(version_base="1.3", config_module="hmr4d.configs"):
        register_store_gvhmr()
        cfg = compose(
            config_name="demo", overrides=["video_name=tempo", "static_cam=True"]
        )
    model = instantiate(cfg.model, _recursive_=False)
    model.load_pretrained_model(cfg.ckpt_path)
    model = model.eval().cuda()

    report: dict = {
        "gpu": torch.cuda.get_device_name(),
        "cpu": cpu_name(),
        "torch": torch.__version__,
    }
    report["gvhmr"] = bench_gvhmr(model, args, torch)
    (out / "profil.txt").write_text(profile_gvhmr(model, args, torch))
    report["vit"] = bench_vits(args, torch)
    (out / "tempo.json").write_text(json.dumps(report, indent=2))
    write_markdown(report, out / "tempo.md")
    print((out / "tempo.md").read_text(), flush=True)


def cpu_name() -> str:
    try:
        lines = subprocess.run(
            ["lscpu"], check=False, capture_output=True, text=True
        ).stdout.splitlines()
        name = next(
            (
                ln.split(":", 1)[1].strip()
                for ln in lines
                if ln.startswith("Model name")
            ),
            "",
        )
        return f"{name}, {os.cpu_count()} Kerne"
    except Exception:  # noqa: BLE001
        return platform.processor()


def timed(fn, reps: int, torch, warmup: int = 5) -> dict:
    """Median von Wandzeit und GPU-Zeit in ms. Bei einem Fehler {"fehler": ...} statt Abbruch."""
    try:
        return _timed(fn, reps, torch, warmup)
    except Exception as e:  # noqa: BLE001
        # z. B. pp_static_joint_cam: assert B == 1 (Nachbearbeitung nur fuer eine Person)
        msg = f"{type(e).__name__}: {e}" if str(e) else type(e).__name__
        print("Messung fehlgeschlagen:", msg, flush=True)
        return {"fehler": msg}


def _timed(fn, reps: int, torch, warmup: int) -> dict:
    for _ in range(warmup):
        fn()
    torch.cuda.synchronize()
    wall, gpu = [], []
    for _ in range(reps):
        a, b = (
            torch.cuda.Event(enable_timing=True),
            torch.cuda.Event(enable_timing=True),
        )
        t0 = time.perf_counter()
        a.record()
        fn()
        b.record()
        torch.cuda.synchronize()
        wall.append(1000 * (time.perf_counter() - t0))
        gpu.append(a.elapsed_time(b))
    return {"wand_ms": float(np.median(wall)), "gpu_ms": float(np.median(gpu))}


def fake_batch(torch, window: int, b: int = 1) -> dict:
    from hmr4d.utils.geo.hmr_cam import estimate_K, normalize_kp2d

    g = torch.Generator().manual_seed(0)
    kp = torch.rand(b, window, 17, 2, generator=g) * 400 + 340
    kp2d = torch.cat([kp, torch.ones(b, window, 17, 1)], -1)
    bbx = torch.tensor([540.0, 960.0, 900.0]).repeat(b, window, 1)
    angvel = torch.tensor([1.0, 0, 0, 0, 1, 0]).repeat(b, window, 1)
    return {
        "length": torch.full((b,), window),
        "obs": normalize_kp2d(kp2d, bbx),
        "bbx_xys": bbx,
        "K_fullimg": estimate_K(1080, 1920).repeat(b, window, 1, 1),
        "cam_angvel": angvel,
        "f_imgseq": torch.randn(b, window, 1024, generator=g),
    }


def bench_gvhmr(model, args, torch) -> dict:
    import hmr4d.model.gvhmr.pipeline.gvhmr_pipeline as gp

    pipe = model.pipeline
    res: dict = {}
    # Teile einzeln stoppen: Funktionen im Modul der Pipeline umhuellen
    parts: dict[str, list] = defaultdict(list)

    def wrap(owner, name, label):
        orig = getattr(owner, name)

        def inner(*a, **k):
            torch.cuda.synchronize()
            t0 = time.perf_counter()
            r = orig(*a, **k)
            torch.cuda.synchronize()
            parts[label].append(1000 * (time.perf_counter() - t0))
            return r

        setattr(owner, name, inner)
        return lambda: setattr(owner, name, orig)

    for b in (1, 2):
        batch = {k: v.cuda() for k, v in fake_batch(torch, args.window, b).items()}
        tag = f"b{b}"
        with torch.no_grad():
            res[f"mit_nachbearbeitung_{tag}"] = timed(
                lambda batch=batch: pipe.forward(
                    batch, train=False, postproc=True, static_cam=True
                ),
                args.reps,
                torch,
            )
            res[f"ohne_nachbearbeitung_{tag}"] = timed(
                lambda batch=batch: pipe.forward(
                    batch, train=False, postproc=False, static_cam=True
                ),
                args.reps,
                torch,
            )
            cond = conditions(pipe, batch, gp)
            res[f"nur_netz_{tag}"] = timed(
                lambda batch=batch, cond=cond: pipe.denoiser3d(
                    length=batch["length"], **cond
                ),
                args.reps,
                torch,
            )
            with torch.autocast("cuda", dtype=torch.float16):
                res[f"nur_netz_fp16_{tag}"] = timed(
                    lambda batch=batch, cond=cond: pipe.denoiser3d(
                        length=batch["length"], **cond
                    ),
                    args.reps,
                    torch,
                )

    # Netz mit torch.compile (CUDA Graphs), Fenster fest 120 Bilder
    netc = torch.compile(pipe.denoiser3d, mode="reduce-overhead")
    for b in (1, 2):
        batch = {k: v.cuda() for k, v in fake_batch(torch, args.window, b).items()}
        cond = conditions(pipe, batch, gp)
        with torch.no_grad():
            res[f"netz_compile_b{b}"] = timed(
                lambda batch=batch, cond=cond: netc(length=batch["length"], **cond),
                args.reps,
                torch,
            )
            with torch.autocast("cuda", dtype=torch.float16):
                res[f"netz_compile_fp16_b{b}"] = timed(
                    lambda batch=batch, cond=cond: netc(length=batch["length"], **cond),
                    args.reps,
                    torch,
                )

    # Aufteilung eines vollen Aufrufs (Batch 1)
    batch = {k: v.cuda() for k, v in fake_batch(torch, args.window, 1).items()}
    undo = [
        wrap(pipe.denoiser3d, "forward", "netz"),
        wrap(pipe.endecoder, "decode", "dekodieren"),
        wrap(gp, "get_smpl_params_w_Rt_v2", "weltkoordinaten"),
        wrap(gp, "pp_static_joint_cam", "fusskontakte"),
        wrap(gp, "process_ik", "ik"),
    ]
    with torch.no_grad():
        for _ in range(args.reps):
            pipe.forward(batch, train=False, postproc=True, static_cam=True)
    for u in undo:
        u()
    res["aufteilung_ms"] = {k: float(np.median(v[5:])) for k, v in parts.items()}
    return res


def conditions(pipe, batch, gp) -> dict:
    """Wie Pipeline.forward die Eingaben fuer das Netz aufbereitet."""
    cliff = gp.compute_bbox_info_bedlam(batch["bbx_xys"], batch["K_fullimg"])
    angvel = batch["cam_angvel"]
    if pipe.args.normalize_cam_angvel:
        angvel = (angvel - pipe.cam_angvel_mean) / pipe.cam_angvel_std
    return {
        "obs": batch["obs"],
        "f_cliffcam": cliff,
        "f_cam_angvel": angvel,
        "f_imgseq": batch["f_imgseq"],
    }


def profile_gvhmr(model, args, torch) -> str:
    from torch.profiler import ProfilerActivity, profile

    batch = {k: v.cuda() for k, v in fake_batch(torch, args.window, 1).items()}
    pipe = model.pipeline
    with torch.no_grad():
        for _ in range(3):
            pipe.forward(batch, train=False, postproc=True, static_cam=True)
        with profile(activities=[ProfilerActivity.CPU, ProfilerActivity.CUDA]) as prof:
            pipe.forward(batch, train=False, postproc=True, static_cam=True)
            torch.cuda.synchronize()
    return prof.key_averages().table(sort_by="cpu_time_total", row_limit=30)


def bench_vits(args, torch) -> dict:
    from hmr4d.utils.preproc import Extractor, VitPoseExtractor

    vitpose = VitPoseExtractor(tqdm_leave=False).pose
    hmr2 = Extractor(tqdm_leave=False).extractor
    res: dict = {}

    def run(label: str, fn, x):
        try:
            with torch.no_grad():
                res[label] = timed(lambda: fn(x), args.reps, torch)
        except Exception as e:  # noqa: BLE001
            res[label] = {"fehler": f"{type(e).__name__}: {e}"}
            traceback.print_exc()
        print(label, res[label], flush=True)

    for b in (1, 2, 4):
        crop = torch.randn(b, 3, 256, 256, device="cuda")
        run(f"vitpose_fp32_b{b}", vitpose, crop[:, :, :, 32:224].contiguous())
        run(f"hmr2_fp32_b{b}", lambda x: hmr2({"img": x}), crop)

    # HMR2 nicht ganz auf half stellen (einzelne Gewichte bleiben float): Autocast statt .half()
    def hmr2_amp(x, m=hmr2):
        with torch.autocast("cuda", dtype=torch.float16):
            return m({"img": x})

    vp16 = vitpose.half()
    for b in (1, 2, 4):
        crop = torch.randn(b, 3, 256, 256, device="cuda")
        run(f"vitpose_fp16_b{b}", vp16, crop[:, :, :, 32:224].contiguous().half())
        run(f"hmr2_fp16_b{b}", hmr2_amp, crop)

    # torch.compile mit CUDA Graphs. Jede Batchgroesse wird neu kompiliert (dauert).
    try:
        vpc = torch.compile(vp16, mode="reduce-overhead")
        hc = torch.compile(hmr2, mode="reduce-overhead")
    except Exception as e:  # noqa: BLE001
        res["compile"] = {"fehler": f"{type(e).__name__}: {e}"}
        return res
    for b in (1, 2):
        crop = torch.randn(b, 3, 256, 256, device="cuda")
        run(
            f"vitpose_compile_fp16_b{b}", vpc, crop[:, :, :, 32:224].contiguous().half()
        )
        run(f"hmr2_compile_fp16_b{b}", lambda x: hmr2_amp(x, hc), crop)
        run(f"hmr2_compile_fp32_b{b}", lambda x: hc({"img": x}), crop)
    return res


def write_markdown(r: dict, path: Path) -> None:
    def cell(v: dict) -> str:
        if "fehler" in v:
            return "geht nicht (" + v["fehler"][:40] + ")"
        return f"{v['wand_ms']:.1f} ms (GPU {v['gpu_ms']:.1f})"

    g = r["gvhmr"]
    lines = [
        "# GVHMR: Rechenzeit im Live-Betrieb",
        "",
        f"GPU {r['gpu']}, CPU {r['cpu']}, torch {r['torch']}. Median der Wandzeit pro Aufruf.",
        "«GPU» misst mit CUDA-Events und zählt Wartezeit auf die CPU mit, reine GPU-Zeit in profil.txt.",
        "",
        "## GVHMR auf einem Fenster",
        "",
        "| Variante | 1 Person | 2 Personen (Batch 2) |",
        "|---|---|---|",
    ]
    for key, name in [
        ("mit_nachbearbeitung", "mit Nachbearbeitung (wie demo.py)"),
        ("ohne_nachbearbeitung", "ohne Nachbearbeitung"),
        ("nur_netz", "nur Netz"),
        ("nur_netz_fp16", "nur Netz, fp16"),
        ("netz_compile", "Netz, torch.compile"),
        ("netz_compile_fp16", "Netz, torch.compile, fp16"),
    ]:
        lines.append(f"| {name} | {cell(g[f'{key}_b1'])} | {cell(g[f'{key}_b2'])} |")
    lines += ["", "Aufteilung eines Aufrufs mit Nachbearbeitung:", ""]
    for k, v in g["aufteilung_ms"].items():
        lines.append(f"- {k}: {v:.1f} ms")
    lines += [
        "",
        "## ViTPose und HMR2 pro Aufruf",
        "",
        "| Variante | ViTPose | HMR2 |",
        "|---|---|---|",
    ]
    v = r["vit"]
    for tag in [
        "fp32_b1",
        "fp32_b2",
        "fp32_b4",
        "fp16_b1",
        "fp16_b2",
        "fp16_b4",
        "compile_fp16_b1",
        "compile_fp16_b2",
    ]:
        a, b = v.get(f"vitpose_{tag}"), v.get(f"hmr2_{tag}")
        if a or b:
            a, b = a or {"fehler": "nicht gemessen"}, b or {"fehler": "nicht gemessen"}
            lines.append(f"| {tag} | {cell(a)} | {cell(b)} |")
    if "compile" in v:
        lines.append(f"\ntorch.compile: {v['compile']['fehler']}")
    lines.append("")
    path.write_text("\n".join(lines))


if __name__ == "__main__":
    main()
