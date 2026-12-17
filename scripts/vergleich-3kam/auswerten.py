"""MediaPipe, EasyMocap und GVHMR auf einer Aufnahme mit drei Kameras vergleichen (Schritt 2 von 2).

Laeuft in der Umgebung von EasyMocap (make easymocap-setup). Braucht punkte.npz aus vorbereiten.py.

  data/tools/easymocap/.venv/bin/python scripts/vergleich-3kam/auswerten.py data/vergleich/<name> \\
      [--gvhmr data/gvhmr/vergleich-<name>/posen_d10.npz] [--video]

Verfahren (alle liefern den Koerper im System von Kamera A, relativ zur Mitte der Huefte):
  MediaPipe 1 Kamera     Weltpunkte von MediaPipe aus A, wie das Live-Tracking mit einer Kamera (ohne Filter)
  MediaPipe 2 Kameras    A und B pro Bild trianguliert, ohne Filter und Koerpermodell
  EasyMocap 2 Kameras    LiveFit wie der Server (scripts/easymocap-live), aus A und B
  GVHMR 1 Kamera         SMPL-X-Posen von GVHMR aus A (poddo run gvhmr), im System von A

Kamera C rechnet bei keinem Verfahren mit, sie ist der Pruefstein:
  Sicht C    Punkte jedes Verfahrens an die Huefte aus allen drei Kameras gesetzt, in C projiziert und mit
             den Punkten verglichen, die MediaPipe in C sieht (mm in der Ebene der Person). Wer die Tiefe von
             A falsch schaetzt, liegt in C seitlich daneben.
  3D         gegen die Triangulation aus allen drei Kameras (A und B stecken darin: bevorzugt die
             Verfahren mit zwei Kameras etwas)
  Winkel     Knie und Ellbogen gegen die Triangulation aus drei Kameras, dazu der mittlere Kniewinkel
  Rumpf      Drehung des Rumpfs (Schultern, Hueften) gegen die Triangulation aus drei Kameras
  Zittern    mittlere Beschleunigung der Punkte (mm/Bild^2)

Ausgabe im Ordner: bericht.md, bericht.json, fehler.png und mit --video vergleich.mp4 (Sicht C).
"""

from __future__ import annotations

import os

for _var in ("OPENBLAS_NUM_THREADS", "OMP_NUM_THREADS", "MKL_NUM_THREADS"):
    os.environ.setdefault(_var, "1")

import argparse
import json
import sys
import time
import warnings
from pathlib import Path

import numpy as np

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
sys.path.insert(0, str(HERE.parent / "easymocap-live"))
from livefit import BODY_FROM_BODY25, LiveFit, Model, mp_to_body25

# Die 17 Punkte des Livebilds in MediaPipe (33), Reihenfolge wie BODY_FROM_BODY25
BODY33 = [0, 7, 8, 11, 12, 13, 14, 15, 16, 23, 24, 25, 26, 27, 28, 31, 32]
NAMES = [
    "Nase",
    "Ohr l",
    "Ohr r",
    "Schulter l",
    "Schulter r",
    "Ellbogen l",
    "Ellbogen r",
    "Handgelenk l",
    "Handgelenk r",
    "Huefte l",
    "Huefte r",
    "Knie l",
    "Knie r",
    "Knoechel l",
    "Knoechel r",
    "Fuss l",
    "Fuss r",
]
# Punkte fuer die Fehler: Glieder, die bei allen Verfahren dasselbe meinen (Ohren, Nase und Fuesse liegen bei
# SMPL und MediaPipe verschieden)
LIMBS = [3, 4, 5, 6, 7, 8, 11, 12, 13, 14]
# Winkel: (Name, Punkt oben, Gelenk, Punkt unten) in den 17 Punkten
ANGLES = [
    ("Knie l", 9, 11, 13),
    ("Knie r", 10, 12, 14),
    ("Ellbogen l", 3, 5, 7),
    ("Ellbogen r", 4, 6, 8),
]
BONES = [
    (3, 4),
    (3, 5),
    (5, 7),
    (4, 6),
    (6, 8),
    (3, 9),
    (4, 10),
    (9, 10),
    (9, 11),
    (11, 13),
    (10, 12),
    (12, 14),
]
COLORS = {  # BGR fuer das Video
    "MediaPipe 1 Kamera": (60, 180, 255),
    "MediaPipe 2 Kameras": (255, 160, 60),
    "EasyMocap 2 Kameras": (90, 220, 90),
    "GVHMR 1 Kamera": (220, 90, 220),
}


# MARK: Geometrie


def triangulate(kp: np.ndarray, P: np.ndarray, need: int = 2) -> np.ndarray:
    """kp (V, N, J, 3) normiert mit Sichtbarkeit, P (V, 3, 4) -> (N, J, 3), NaN wo weniger als need Kameras."""
    w = (kp[..., 2] > 0).astype(np.float64)  # (V, N, J)
    rows = np.concatenate(
        [
            kp[..., 0:1] * P[:, None, None, 2] - P[:, None, None, 0],
            kp[..., 1:2] * P[:, None, None, 2] - P[:, None, None, 1],
        ],
        axis=0,
    )  # (2V, N, J, 4)
    rows = rows * np.concatenate([w, w])[..., None]
    A = np.moveaxis(rows, 0, 2)  # (N, J, 2V, 4)
    _, _, vt = np.linalg.svd(A)
    X = vt[..., -1, :]
    X = X[..., :3] / X[..., 3:]
    X[w.sum(0) < need] = np.nan
    return X


def hip(j: np.ndarray) -> np.ndarray:
    return (j[..., 9, :] + j[..., 10, :]) / 2


def angle(j: np.ndarray, a: int, b: int, c: int) -> np.ndarray:
    u, v = j[..., a, :] - j[..., b, :], j[..., c, :] - j[..., b, :]
    cos = np.einsum("...i,...i", u, v) / (
        np.linalg.norm(u, axis=-1) * np.linalg.norm(v, axis=-1)
    )
    return 180 - np.degrees(np.arccos(np.clip(cos, -1, 1)))  # 0 = gestreckt


def torso(j: np.ndarray) -> np.ndarray:
    """Drehung des Rumpfs (..., 3, 3): x Huefte l->r, y Huefte->Schultern, z senkrecht."""
    x = j[..., 10, :] - j[..., 9, :]
    up = (j[..., 3, :] + j[..., 4, :]) / 2 - hip(j)
    z = np.cross(x, up)
    y = np.cross(z, x)
    m = np.stack([x, y, z], -1)
    return m / np.linalg.norm(m, axis=-2, keepdims=True)


def rot_deg(a: np.ndarray, b: np.ndarray) -> np.ndarray:
    tr = np.einsum("...ij,...ij", a, b)
    return np.degrees(np.arccos(np.clip((tr - 1) / 2, -1, 1)))


def jitter(j: np.ndarray) -> float:
    acc = np.linalg.norm(j[2:] - 2 * j[1:-1] + j[:-2], axis=-1)
    return float(np.nanmean(acc) * 1000)


# MARK: Verfahren


def method_mediapipe_mono(d: dict) -> tuple[np.ndarray, float]:
    w = d["world"][:, BODY33]
    return w - hip(w)[:, None], 0.0


def method_mediapipe_stereo(d: dict) -> tuple[np.ndarray, float]:
    t0 = time.perf_counter()
    X = triangulate(d["kp"][:2][:, :, BODY33], d["P"][:2])
    ms = 1000 * (time.perf_counter() - t0) / len(X)
    return X - hip(X)[:, None], ms


def method_easymocap(
    d: dict, model: Model, delay: int, window: int
) -> tuple[np.ndarray, float, list[float]]:
    fit = LiveFit(model, window=window, delay=delay)
    N = len(d["t"])
    out = np.full((N, 17, 3), np.nan)
    index = {}
    ms = []
    for i in range(N):
        t = float(d["t"][i] * 1000)
        index[t] = i
        kp = np.stack([mp_to_body25(d["kp"][v, i]) for v in (0, 1)])
        t0 = time.perf_counter()
        res = fit.push(t, kp, d["P"][:2])
        ms.append(1000 * (time.perf_counter() - t0))
        if res["state"] == "pose":
            out[index[res["t"]]] = res["pts"]
        if i % 300 == 0:
            print(f"  EasyMocap: Bild {i}/{N}", flush=True)
    return out, float(np.median(ms[30:] or ms)), ms


def method_gvhmr(path: Path, d: dict, model: Model) -> tuple[np.ndarray, dict]:
    """posen_d<D>.npz von gvhmr_stream_sim.py: incam-Parameter (SMPL-X, Koerper = die ersten 21 Gelenke von
    SMPL), Bilder mit 30 fps ab dem Anfang von Video A."""
    g = np.load(path)
    n = len(g["incam_body_pose"])
    x = np.zeros((n, 75))
    x[:, :3] = g["incam_global_orient"]
    x[:, 6:69] = g["incam_body_pose"]
    shapes = g["incam_betas"].mean(
        0, keepdims=True
    )  # SMPL-X-Form auf SMPL: nur ungefaehr
    j25 = model.solver.keypoints(x, shapes).reshape(n, 25, 3)
    j = j25[:, BODY_FROM_BODY25]
    j = j - hip(j)[:, None]
    fps_g = float(g["fps"]) if "fps" in g else 30.0
    k = np.round(d["t"] * fps_g).astype(int)
    out = np.full((len(d["t"]), 17, 3), np.nan)
    ok = (k >= 0) & (k < n)
    out[ok] = j[k[ok]]
    info = {"datei": str(path), "bilder": n}
    report = path.parent / "bericht.json"
    if report.exists():
        r = json.loads(report.read_text())
        delay = path.stem.removeprefix("posen_d")
        v = r.get("verzoegerungen", {}).get(delay, {})
        info.update(
            gpu=r.get("gpu"),
            verzoegerung_bilder=int(delay) if delay.isdigit() else None,
        )
        pre = r.get("vorverarbeitung_ms_pro_bild") or {}
        if "netz_ms_pro_bild" in v:
            # live pro Bild: ViTPose und HMR2-Merkmale fuer das neue Bild, dann das Netz auf dem Fenster
            info["netz_ms"] = v["netz_ms_pro_bild"]
            info["gesamt_ms"] = (
                v["netz_ms_pro_bild"]
                + pre.get("vitpose_ohne_flip_fp32", 0)
                + pre.get("hmr2_merkmale_fp32", 0)
            )
    return out, info


# MARK: Kennzahlen


def evaluate(name: str, X: np.ndarray, ref: dict, d: dict, seg: np.ndarray) -> dict:
    """X (N, 17, 3) relativ zur Huefte im System von A."""
    ok = seg & np.isfinite(X).all((1, 2))
    r = {"abdeckung": float(ok.sum() / max(seg.sum(), 1))}
    if ok.sum() < 10:
        return r
    # Sicht C: an die Huefte aus drei Kameras setzen und in C projizieren
    anchor = ref["hip"][ok]
    Xa = X[ok] + anchor[:, None]
    Xc = Xa @ d["R"][2].T + d["T"][2]
    proj = Xc[..., :2] / Xc[..., 2:]
    obs = d["kp"][2][ok][:, BODY33]
    depth = (anchor @ d["R"][2].T + d["T"][2])[:, 2]
    e2 = (
        np.linalg.norm(proj - obs[..., :2], axis=-1) * depth[:, None] * 1000
    )  # mm in der Ebene der Person
    e2[obs[..., 2] <= 0] = np.nan
    e2 = e2[:, LIMBS]
    r["sicht_c_mm"] = float(np.nanmean(e2))
    r["sicht_c_p95_mm"] = float(np.nanpercentile(e2, 95))
    # 3D gegen drei Kameras
    R3 = ref["rel"][ok]
    e3 = np.linalg.norm(X[ok] - R3, axis=-1)[:, LIMBS] * 1000
    r["mpjpe_3d_mm"] = float(np.nanmean(e3))
    r["pro_punkt_3d_mm"] = {
        NAMES[k]: float(np.nanmean(e3[:, i])) for i, k in enumerate(LIMBS)
    }
    # Winkel
    r["winkel"] = {}
    for label, a, b, c in ANGLES:
        est, gt = angle(X[ok], a, b, c), angle(R3, a, b, c)
        r["winkel"][label] = {
            "fehler_grad": float(np.nanmean(np.abs(est - gt))),
            "mittel_grad": float(np.nanmean(est)),
            "referenz_mittel_grad": float(np.nanmean(gt)),
        }
    r["knie_fehler_grad"] = float(
        np.mean([r["winkel"][k]["fehler_grad"] for k in ("Knie l", "Knie r")])
    )
    r["ellbogen_fehler_grad"] = float(
        np.mean([r["winkel"][k]["fehler_grad"] for k in ("Ellbogen l", "Ellbogen r")])
    )
    r["knie_beugung_mehr_grad"] = float(
        np.mean(
            [
                r["winkel"][k]["mittel_grad"] - r["winkel"][k]["referenz_mittel_grad"]
                for k in ("Knie l", "Knie r")
            ]
        )
    )
    r["rumpf_grad"] = float(np.nanmean(rot_deg(torso(X[ok]), torso(R3))))
    # Zittern ueber zusammenhaengende Stuecke: Luecken auf NaN lassen
    Y = np.where(ok[:, None, None], X, np.nan)[seg]
    r["zittern_mm"] = jitter(Y[:, LIMBS])
    r["_e3_zeit"] = np.nanmean(e3, 1)
    r["_ok"] = ok
    return r


def report_md(name: str, results: dict, info: dict) -> str:
    L = [f"# Vergleich mit drei Kameras: {name}", ""]
    L.append(
        f"{info['bilder']} Bilder ausgewertet ({info['sekunden']:.0f} s, {info['fps']:.1f} fps). "
        f"Referenz: Triangulation aus A, B und C in {info['referenz_anteil']:.0%} der Bilder."
    )
    L.append("")
    L.append(
        "| Verfahren | Kameras | Sicht C Ø (p95) | 3D Ø | Knie | Ellbogen | Knie mehr gebeugt | Rumpf | "
        "Zittern | Abdeckung | Rechenzeit/Bild | Verzögerung |"
    )
    L.append("|---|---|---|---|---|---|---|---|---|---|---|---|")
    for m, r in results.items():
        if "sicht_c_mm" not in r:
            L.append(f"| {m} | | zu wenige Bilder ({r['abdeckung']:.0%}) |||||||||")
            continue
        L.append(
            f"| {m} | {r['kameras']} | {r['sicht_c_mm']:.0f} mm ({r['sicht_c_p95_mm']:.0f}) | "
            f"{r['mpjpe_3d_mm']:.0f} mm | {r['knie_fehler_grad']:.1f}° | {r['ellbogen_fehler_grad']:.1f}° | "
            f"{r['knie_beugung_mehr_grad']:+.1f}° | {r['rumpf_grad']:.1f}° | {r['zittern_mm']:.1f} | "
            f"{r['abdeckung']:.0%} | {r['tempo']} | {r['verzoegerung']} |"
        )
    L.append(
        f"| Referenz (A+B+C trianguliert) | 3 | – | – | – | – | – | – | {info['referenz_zittern_mm']:.1f} | "
        f"{info['referenz_anteil']:.0%} | | offline |"
    )
    L += [
        "",
        (
            "- **Sicht C:** Kamera C rechnet bei keinem Verfahren mit. Punkte an die Hüfte aus drei Kameras gesetzt, "
            "in C projiziert, Abstand zu MediaPipe in C in der Ebene der Person. Nur Schultern, Ellbogen, "
            "Handgelenke, Knie und Knöchel."
        ),
        (
            "- **3D, Winkel, Rumpf:** gegen die Triangulation aus A, B und C. A und B stecken darin, das "
            "bevorzugt die Verfahren mit zwei Kameras. Die Punkte von SMPL (EasyMocap, GVHMR) liegen etwas anders "
            "als die von MediaPipe, das bevorzugt MediaPipe um einige mm."
        ),
        "- **Knie mehr gebeugt:** mittlerer Kniewinkel minus der der Referenz, positiv = Knie zu stark gebeugt.",
        (
            "- **Zittern:** mittlere Beschleunigung der Punkte in mm/Bild². Die Referenz zittert selbst, "
            "weil sie nicht geglättet ist."
        ),
        (
            "- **Rechenzeit:** MediaPipe in Python auf diesem Mac (die App nimmt CoreML), EasyMocap auf der CPU "
            "dieses Macs, GVHMR auf der GPU des Pods (aus dessen Bericht)."
        ),
        "",
        f"Zeitabgleich: {json.dumps(info['zeitabgleich'], ensure_ascii=False)}",
        f"Kalibrierung, Rest in px: Linsen {info['linsen_rest_px']}, Lage {info['lage_rest_px']}",
        "",
        "Fehler pro Punkt (3D, mm):",
        "",
        "| Verfahren | " + " | ".join(NAMES[k] for k in LIMBS) + " |",
        "|---|" + "---|" * len(LIMBS),
    ]
    for m, r in results.items():
        if "pro_punkt_3d_mm" in r:
            L.append(
                f"| {m} | "
                + " | ".join(f"{v:.0f}" for v in r["pro_punkt_3d_mm"].values())
                + " |"
            )
    return "\n".join(L) + "\n"


def plot(path: Path, t: np.ndarray, results: dict) -> None:
    try:
        import matplotlib

        matplotlib.use("Agg")
        import matplotlib.pyplot as plt
    except ImportError:
        print("matplotlib fehlt, kein fehler.png")
        return
    fig, ax = plt.subplots(figsize=(12, 4))
    for m, r in results.items():
        if "_e3_zeit" in r:
            y = np.full(len(t), np.nan)
            y[r["_ok"]] = r["_e3_zeit"]
            c = COLORS[m]
            ax.plot(t, y, lw=0.8, label=m, color=(c[2] / 255, c[1] / 255, c[0] / 255))
    ax.set_xlabel("Zeit in A (s)")
    ax.set_ylabel("Fehler 3D (mm)")
    ax.set_ylim(0, 250)
    ax.legend()
    fig.tight_layout()
    fig.savefig(path, dpi=120)


def video(
    folder: Path, d: dict, meta: dict, methods: dict, ref: dict, seg: np.ndarray
) -> Path:
    """Sicht C: MediaPipe in C weiss, jedes Verfahren in seiner Farbe, an der Huefte aus drei Kameras."""
    import cv2

    path = folder / meta["videos"]["c"]
    cap = cv2.VideoCapture(str(path))
    size = tuple(int(x) for x in d["size"][2])
    out_path = folder / "vergleich.mp4"
    fps = float(d["fps"])
    writer = cv2.VideoWriter(str(out_path), cv2.VideoWriter_fourcc(*"mp4v"), fps, size)
    K, dist = d["K"][2], d["dist"][2]
    rvec = cv2.Rodrigues(d["R"][2])[0]
    tvec = d["T"][2].reshape(3, 1)
    frame_t, img = -1.0, None
    for i in np.flatnonzero(seg):
        tc = d["t"][i] + d["offset"][2]
        while frame_t < tc - 0.5 / fps:
            ok, img_ = cap.read()
            if not ok:
                break
            frame_t, img = cap.get(cv2.CAP_PROP_POS_MSEC) / 1000, img_
        if img is None:
            break
        canvas = cv2.resize(img, size, interpolation=cv2.INTER_AREA)
        obs = d["px"][2, i][BODY33]
        draw(canvas, obs[:, :2], obs[:, 2] > 0, (255, 255, 255), 3)
        y = 30
        for m, X in methods.items():
            if np.isfinite(X[i]).all() and np.isfinite(ref["hip"][i]).all():
                pts = (X[i] + ref["hip"][i]).reshape(-1, 1, 3)
                p, _ = cv2.projectPoints(pts, rvec, tvec, K, dist)
                draw(canvas, p.reshape(-1, 2), np.ones(17, bool), COLORS[m], 2)
            cv2.putText(
                canvas,
                m,
                (16, y),
                cv2.FONT_HERSHEY_SIMPLEX,
                0.7,
                COLORS[m],
                2,
                cv2.LINE_AA,
            )
            y += 28
        cv2.putText(
            canvas,
            "MediaPipe in C",
            (16, y),
            cv2.FONT_HERSHEY_SIMPLEX,
            0.7,
            (255, 255, 255),
            2,
        )
        writer.write(canvas)
    writer.release()
    return out_path


def draw(img, p: np.ndarray, ok: np.ndarray, color, width: int) -> None:
    import cv2

    for a, b in BONES:
        if ok[a] and ok[b] and np.isfinite(p[[a, b]]).all():
            pa, pb = tuple(int(v) for v in p[a]), tuple(int(v) for v in p[b])
            cv2.line(img, pa, pb, color, width, cv2.LINE_AA)


# MARK: Ablauf


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("ordner", type=Path)
    ap.add_argument(
        "--gvhmr", type=Path, help="posen_d<D>.npz von poddo run gvhmr auf Video A"
    )
    ap.add_argument(
        "--start",
        type=float,
        help="ab Sekunde in A (Standard: 1 s nach dem letzten Brett)",
    )
    ap.add_argument("--ende", type=float, help="bis Sekunde in A")
    ap.add_argument(
        "--delay", type=int, default=3, help="Verzoegerung von EasyMocap in Bildern"
    )
    ap.add_argument("--window", type=int, default=10)
    ap.add_argument(
        "--video",
        action="store_true",
        help="vergleich.mp4 aus der Sicht von C schreiben",
    )
    ap.add_argument(
        "--easymocap", default=str(ROOT / "data" / "tools" / "easymocap" / "EasyMocap")
    )
    a = ap.parse_args()
    warnings.filterwarnings("ignore", category=RuntimeWarning)

    npz = np.load(a.ordner / "punkte.npz")
    d = {k: npz[k] for k in npz.files}
    meta = json.loads((a.ordner / "vorbereitung.json").read_text())
    d["P"] = np.concatenate([d["R"], d["T"][..., None]], -1)
    t = d["t"]
    start = (
        a.start
        if a.start is not None
        else (d["board_t"].max() + 1 if len(d["board_t"]) else t[0])
    )
    seg = (t >= start) & (t <= (a.ende if a.ende is not None else t[-1]))
    print(
        f"Auswertung {t[seg][0]:.1f} s bis {t[seg][-1]:.1f} s in A, {seg.sum()} Bilder"
    )

    # Referenz: Punkte, die alle drei Kameras sehen
    X3 = triangulate(d["kp"][:, :, BODY33], d["P"], need=3)
    Xh = triangulate(d["kp"][:, :, [23, 24]], d["P"], need=3)
    ref = {"hip": Xh.mean(1), "rel": X3 - Xh.mean(1)[:, None]}
    ref_ok = seg & np.isfinite(ref["hip"]).all(1)

    model = Model(a.easymocap)
    methods: dict[str, np.ndarray] = {}
    results: dict[str, dict] = {}
    mp_ms = d["mp_ms"]

    X, _ = method_mediapipe_mono(d)
    methods["MediaPipe 1 Kamera"] = X
    results["MediaPipe 1 Kamera"] = {
        "kameras": 1,
        "tempo": f"{mp_ms[0]:.0f} ms (MediaPipe)",
        "verzoegerung": "0",
    }

    X, ms = method_mediapipe_stereo(d)
    methods["MediaPipe 2 Kameras"] = X
    results["MediaPipe 2 Kameras"] = {
        "kameras": 2,
        "tempo": f"2× {mp_ms[:2].mean():.0f} ms + {ms:.2f} ms",
        "verzoegerung": "0",
    }

    X, ms, _ = method_easymocap(d, model, a.delay, a.window)
    methods["EasyMocap 2 Kameras"] = X
    results["EasyMocap 2 Kameras"] = {
        "kameras": 2,
        "tempo": f"2× {mp_ms[:2].mean():.0f} ms + {ms:.1f} ms (CPU)",
        "verzoegerung": f"{a.delay} Bilder ({a.delay * 1000 / float(d['fps']):.0f} ms)",
    }

    gv_info = None
    if a.gvhmr:
        X, gv_info = method_gvhmr(a.gvhmr, d, model)
        methods["GVHMR 1 Kamera"] = X
        delay = gv_info.get("verzoegerung_bilder")
        total = gv_info.get("gesamt_ms")
        results["GVHMR 1 Kamera"] = {
            "kameras": 1,
            "tempo": f"{total:.0f} ms (GPU Pod)" if total else "siehe Pod-Bericht",
            "verzoegerung": f"{delay} Bilder + Netz und Netzwerk"
            if delay is not None
            else "?",
        }

    for m, X in methods.items():
        results[m].update(evaluate(m, X, ref, d, seg & ref_ok))
        r = results[m]
        if "sicht_c_mm" in r:
            print(
                f"{m:22s} Sicht C {r['sicht_c_mm']:5.0f} mm  3D {r['mpjpe_3d_mm']:5.0f} mm  "
                f"Knie {r['knie_fehler_grad']:4.1f}°  Rumpf {r['rumpf_grad']:4.1f}°  Zittern {r['zittern_mm']:5.1f}"
            )

    info = {
        "bilder": int(seg.sum()),
        "sekunden": float(t[seg][-1] - t[seg][0]),
        "fps": float(d["fps"]),
        "referenz_anteil": float(ref_ok.sum() / max(seg.sum(), 1)),
        "referenz_zittern_mm": jitter(
            np.where(ref_ok[:, None, None], ref["rel"], np.nan)[seg][:, LIMBS]
        ),
        "zeitabgleich": meta.get("zeitabgleich"),
        "linsen_rest_px": {
            k: round(v, 2) for k, v in meta.get("linsen_rest_px", {}).items()
        },
        "lage_rest_px": {
            k: round(v, 2) for k, v in meta.get("lage_rest_px", {}).items()
        },
        "gvhmr": gv_info,
    }
    name = a.ordner.resolve().name
    (a.ordner / "bericht.md").write_text(report_md(name, results, info))
    clean = {
        m: {k: v for k, v in r.items() if not k.startswith("_")}
        for m, r in results.items()
    }
    (a.ordner / "bericht.json").write_text(
        json.dumps({"info": info, "verfahren": clean}, indent=2, ensure_ascii=False)
    )
    plot(a.ordner / "fehler.png", t, results)
    print(f"{a.ordner / 'bericht.md'}")
    if a.video:
        print(f"{video(a.ordner, d, meta, methods, ref, seg & ref_ok)}")


if __name__ == "__main__":
    main()
