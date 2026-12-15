"""Video: MediaPipe, GVHMR und EasyMocap mit einer Kamera, auf derselben echten Aufnahme.

Drei Teile: (1) gleiche Bildzeit, von vorne und von der Seite (die Seite zeigt die geschaetzte Tiefe),
(2) wie live, GVHMR so spaet wie im Stream gemessen, EasyMocap live (livefit_mono.py) so spaet wie gerechnet,
EasyMocap offline gar nicht, (3) Tafel mit Vor- und Nachteilen und Zahlen. EasyMocap kommt aus joints25.npz (BODY25 im System der Kamera, mit start = erstes Bild),
gerechnet mit apps/fit/fit.py und config/fit/1v1p.yml (mono-smpl) auf den Punkten von MediaPipe.
Laeuft in der Umgebung von EasyMocap (SMPL fuer die Posen von GVHMR):

  data/tools/easymocap/.venv/bin/python scripts/gvhmr-stream/varianten_video.py \\
      [--video data/exavatar/beni/video.mp4] [--gvhmr data/gvhmr/beni] [--easymocap-mono data/easymocap/beni-mono]
"""

from __future__ import annotations

import os

for _var in ("OPENBLAS_NUM_THREADS", "OMP_NUM_THREADS", "MKL_NUM_THREADS"):
    os.environ.setdefault(_var, "1")

import argparse
import json
import subprocess
import sys
import warnings
from pathlib import Path

import cv2
import numpy as np
from PIL import Image, ImageDraw, ImageFont

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts" / "easymocap-live"))
from livefit import BODY_FROM_BODY25, Model

W, H = 1920, 1080
BODY33 = [0, 7, 8, 11, 12, 13, 14, 15, 16, 23, 24, 25, 26, 27, 28, 31, 32]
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
BONES += [(13, 15), (14, 16), (0, 1), (0, 2)]
MP_COL = (255, 170, 40)  # RGB
GV_COL = (200, 90, 255)
EM_COL = (90, 220, 120)
EL_COL = (70, 200, 235)
SPIN_MS = 28.0  # SPIN pro Bild auf der CPU des Macs (gemessen)
BG = (24, 26, 30)
PANEL = (34, 37, 43)
FONT = "/System/Library/Fonts/Supplemental/Arial.ttf"
FONT_B = "/System/Library/Fonts/Supplemental/Arial Bold.ttf"


def font(size: int, bold: bool = False) -> ImageFont.FreeTypeFont:
    return ImageFont.truetype(FONT_B if bold else FONT, size)


def hip(j: np.ndarray) -> np.ndarray:
    return (j[..., 9, :] + j[..., 10, :]) / 2


def knee(j: np.ndarray) -> np.ndarray:
    """Beugung beider Knie in Grad (0 = gestreckt), (..., 2)."""
    out = []
    for a, b, c in ((9, 11, 13), (10, 12, 14)):
        u, v = j[..., a, :] - j[..., b, :], j[..., c, :] - j[..., b, :]
        cos = np.einsum("...i,...i", u, v) / (
            np.linalg.norm(u, axis=-1) * np.linalg.norm(v, axis=-1)
        )
        out.append(180 - np.degrees(np.arccos(np.clip(cos, -1, 1))))
    return np.stack(out, -1)


def depth_jitter(j: np.ndarray) -> np.ndarray:
    """Beschleunigung der Tiefe pro Bild (mm/Bild^2), Glieder gemittelt, (N,)."""
    z = j[..., [5, 6, 7, 8, 11, 12, 13, 14], 2]
    acc = np.full(len(j), np.nan)
    acc[1:-1] = np.nanmean(np.abs(z[2:] - 2 * z[1:-1] + z[:-2]), -1) * 1000
    return acc


def draw_skel(img: np.ndarray, p: np.ndarray, color, width: int) -> None:
    bgr = color[::-1]
    for a, b in BONES:
        if np.isfinite(p[[a, b]]).all():
            cv2.line(
                img,
                tuple(int(v) for v in p[a]),
                tuple(int(v) for v in p[b]),
                bgr,
                width,
                cv2.LINE_AA,
            )
    for k in range(3, 15):
        if np.isfinite(p[k]).all():
            cv2.circle(
                img, tuple(int(v) for v in p[k]), width + 2, bgr, -1, cv2.LINE_AA
            )


def view(j: np.ndarray, axis: str, cx: int, cy: int, s: float) -> np.ndarray:
    """Huefte-relative Punkte (17, 3) im System der Kamera -> Pixel; vorne (x, y), Seite (z, y)."""
    h = 0 if axis == "x" else 2
    return np.stack([cx + j[:, h] * s, cy + j[:, 1] * s], -1)


def panel_bg(img: np.ndarray, x: int, y: int, w: int, h: int) -> None:
    cv2.rectangle(img, (x, y), (x + w, y + h), PANEL[::-1], -1)


def side_panel(img, x, y, w, h, s, cy):
    """Hilfslinien fuer die Seitenansicht: Kamera links, Tiefe nach rechts."""
    for dz in (-0.5, 0.0, 0.5):
        gx = int(x + w / 2 + dz * s)
        cv2.line(img, (gx, y + 70), (gx, y + h - 20), (60, 64, 72), 1, cv2.LINE_AA)


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument(
        "--video", type=Path, default=ROOT / "data" / "exavatar" / "beni" / "video.mp4"
    )
    ap.add_argument("--gvhmr", type=Path, default=ROOT / "data" / "gvhmr" / "beni")
    ap.add_argument(
        "--easymocap-mono", type=Path, default=ROOT / "data" / "easymocap" / "beni-mono"
    )
    ap.add_argument(
        "--out", type=Path, default=ROOT / "data" / "vergleich" / "varianten.mp4"
    )
    ap.add_argument(
        "--teil1", default="900:1815", help="Bilder fuer den Teil gleiche Bildzeit"
    )
    ap.add_argument(
        "--teil2", default="1500:1815", help="Bilder fuer den Teil wie live"
    )
    ap.add_argument(
        "--easymocap", default=str(ROOT / "data" / "tools" / "easymocap" / "EasyMocap")
    )
    a = ap.parse_args()
    warnings.filterwarnings("ignore", category=RuntimeWarning)

    # MediaPipe: Weltpunkte (Meter, Huefte im Ursprung, Achsen wie die Kamera)
    mp = np.load(a.gvhmr / "mediapipe.npz")
    fps = float(mp["fps"])
    N = len(mp["world"])
    mpw = mp["world"][:, BODY33].astype(np.float64)
    mpw[~mp["found"]] = np.nan
    mp_img = mp["image"]

    # GVHMR live mit 10 Bildern Verzoegerung (gvhmr_stream_sim.py), im System der Kamera
    g = np.load(a.gvhmr / "posen_d10.npz")
    n = len(g["incam_body_pose"])
    x = np.zeros((n, 75))
    x[:, :3] = g["incam_global_orient"]
    x[:, 6:69] = g["incam_body_pose"]
    model = Model(a.easymocap)
    gv = np.full((N, 17, 3), np.nan)
    k25 = model.solver.keypoints(x, g["incam_betas"].mean(0, keepdims=True)).reshape(
        n, 25, 3
    )
    gv[: min(n, N)] = k25[: min(n, N), BODY_FROM_BODY25]

    # EasyMocap mit einer Kamera, offline ueber den ganzen Abschnitt
    em = np.full((N, 17, 3), np.nan)
    em_file = a.easymocap_mono / "joints25.npz"
    if em_file.exists():
        e = np.load(em_file)
        st0 = int(e["start"])
        j = e["joints"][:, BODY_FROM_BODY25]
        em[st0 : st0 + len(j)] = j[: N - st0]
    # EasyMocap live mit einer Kamera (scripts/easymocap-live/mono_sim.py)
    el = np.full((N, 17, 3), np.nan)
    el_file = a.easymocap_mono / "joints25_live.npz"
    el_ms, el_delay = 0.0, 3
    if el_file.exists():
        e = np.load(el_file)
        st0 = int(e["start"])
        j = e["joints"][:, BODY_FROM_BODY25]
        el[st0 : st0 + len(j)] = j[: N - st0]
        el_ms, el_delay = float(np.median(e["ms"])) + SPIN_MS, int(e["delay"])
    el_lag_ms = el_delay * 1000 / fps + el_ms

    stream = ROOT / "data" / "gvhmr" / "stream-beni" / "stream.json"
    st = json.loads(stream.read_text()) if stream.exists() else {}
    lag_ms = float(st.get("verzoegerung_ms_median", 533.8))
    lag = round(lag_ms / 1000 * fps)
    mp_ms = float(st.get("mediapipe_ms_median", 14.0))

    methods = [
        {"name": "MediaPipe", "col": MP_COL, "J": mpw, "lag": 0},
        {"name": "GVHMR", "col": GV_COL, "J": gv, "lag": lag, "lag_s": lag_ms / 1000},
        # lag None: live nicht moeglich
        {"name": "EasyMocap offline", "col": EM_COL, "J": em, "lag": None},
        {
            "name": "EasyMocap live",
            "col": EL_COL,
            "J": el,
            "lag": round(el_lag_ms / 1000 * fps),
            "lag_s": el_lag_ms / 1000,
        },
    ]
    methods = [m for m in methods if np.isfinite(m["J"]).any()]
    s1 = slice(*(int(v) for v in a.teil1.split(":")))
    for m in methods:
        m["J"] = m["J"] - hip(m["J"])[:, None]
        m["knee"] = knee(m["J"])
        m["jit"] = depth_jitter(m["J"])
        m["mean_jit"] = float(np.nanmean(m["jit"][s1]))
        m["mean_knee"] = float(np.nanmean(m["knee"][s1]))
        print(
            m["name"],
            round(m["mean_jit"], 1),
            "mm/Bild²",
            round(m["mean_knee"], 1),
            "° Knie",
        )
    by = {m["name"]: m for m in methods}

    a.out.parent.mkdir(parents=True, exist_ok=True)
    cmd = [
        "ffmpeg",
        "-v",
        "error",
        "-y",
        "-f",
        "rawvideo",
        "-pix_fmt",
        "rgb24",
        "-s",
        f"{W}x{H}",
    ]
    cmd += [
        "-r",
        f"{fps}",
        "-i",
        "-",
        "-c:v",
        "libx264",
        "-pix_fmt",
        "yuv420p",
        "-crf",
        "20",
        str(a.out),
    ]
    enc = subprocess.Popen(cmd, stdin=subprocess.PIPE)
    cap = cv2.VideoCapture(str(a.video))
    pos = {"next": 0}

    def frame(i: int) -> np.ndarray:
        if i != pos["next"]:
            cap.set(cv2.CAP_PROP_POS_FRAMES, i)
        ok, img = cap.read()
        pos["next"] = i + 1
        return img if ok else np.zeros((1920, 1080, 3), np.uint8)

    def write(img_rgb: np.ndarray, times: int = 1) -> None:
        for _ in range(times):
            enc.stdin.write(np.ascontiguousarray(img_rgb).tobytes())

    white, grey = (235, 235, 235), (160, 165, 175)

    def card(
        lines: list[tuple[str, int, bool, tuple]], seconds: float, top: int = 130
    ) -> None:
        im = Image.new("RGB", (W, H), BG)
        d = ImageDraw.Draw(im)
        y = top
        for text, size, bold, col in lines:
            d.text((140, y), text, font=font(size, bold), fill=col)
            y += int(size * 1.5)
        write(np.array(im), int(seconds * fps))

    intro = [
        ("Körper mit einer Kamera: vier Varianten", 58, True, white),
        ("Echte Aufnahme (Beni, 30 fps), alle auf demselben Video.", 34, False, grey),
        ("", 20, False, grey),
        ("MediaPipe  –  auf dem Mac, sofort", 40, True, MP_COL),
        ("GVHMR  –  auf dem Pod (GPU), live mit 10 Bildern Vorlauf", 40, True, GV_COL),
    ]
    if "EasyMocap offline" in by:
        intro.append(
            (
                "EasyMocap offline  –  auf dem Mac, über das ganze Video",
                36,
                True,
                EM_COL,
            )
        )
    if "EasyMocap live" in by:
        intro.append(
            (
                f"EasyMocap live (neu)  –  auf dem Mac, {el_lag_ms / 1000:.2f} s später",
                36,
                True,
                EL_COL,
            )
        )
    intro += [
        ("", 20, False, grey),
        (
            "Teil 1: gleiche Bildzeit, von vorne und von der Seite (Tiefe)",
            34,
            False,
            grey,
        ),
        (
            f"Teil 2: wie live, GVHMR {lag_ms / 1000:.2f} s später (im Stream gemessen)",
            34,
            False,
            grey,
        ),
        ("Teil 3: Vor- und Nachteile", 34, False, grey),
    ]
    card(intro, 6, top=170)

    def render(i: int, title: str, sub: str, live: bool) -> np.ndarray:
        img = np.full((H, W, 3), BG[::-1], np.uint8)
        cam = frame(i)
        ch = H - 150
        cw = int(cam.shape[1] * ch / cam.shape[0])
        small = cv2.resize(cam, (cw, ch), interpolation=cv2.INTER_AREA)
        sc = ch / cam.shape[0]
        p2 = mp_img[i, BODY33, :2] * sc
        p2[mp_img[i, BODY33, 2] < 0.5] = np.nan
        draw_skel(small, p2, MP_COL, 2)
        img[90 : 90 + ch, 30 : 30 + cw] = small
        px0 = 30 + cw + 30
        pw = (W - px0 - 30 - 30) // 2
        s = 330
        shown = []
        for m in methods:
            if live and m["lag"] is None:
                shown.append((m, None))
                continue
            k = i - (m["lag"] if live else 0)
            shown.append(
                (m, k if 0 <= k < N and np.isfinite(m["J"][k]).all() else None)
            )
        for k_panel, axis in enumerate(("x", "z")):
            x0 = px0 + k_panel * (pw + 30)
            panel_bg(img, x0, 90, pw, ch)
            cx, cy = x0 + pw // 2, 90 + ch // 2 - 80
            if axis == "z":
                side_panel(img, x0, 90, pw, ch - 140, s, cy)
            for m, k in reversed(shown):
                if k is not None:
                    draw_skel(img, view(m["J"][k], axis, cx, cy, s), m["col"], 4)
        im = Image.fromarray(img[..., ::-1].copy())
        d = ImageDraw.Draw(im)
        d.text((30, 18), title, font=font(38, True), fill=white)
        d.text(
            (30 + d.textlength(title, font=font(38, True)) + 24, 30),
            sub,
            font=font(26),
            fill=grey,
        )
        for k_panel, label in enumerate(
            ("Von vorne", "Von der Seite  (Kamera links, Tiefe nach rechts)")
        ):
            d.text(
                (px0 + k_panel * (pw + 30) + 20, 104),
                label,
                font=font(26, True),
                fill=grey,
            )
        y = 90 + ch - 40 * len(shown) - 10
        for m, k in shown:
            label = m["name"] + (
                f" (live, {m['lag_s']:.2f} s später)" if live and m["lag"] else ""
            )
            d.text((px0 + 20, y), label, font=font(24, True), fill=m["col"])
            if k is None:
                info = (
                    "live nicht möglich (rechnet über das ganze Video)"
                    if live and m["lag"] is None
                    else "–"
                )
            else:
                kn = m["knee"][k]
                jit = np.nanmean(m["jit"][max(0, k - 15) : k + 1])
                info = f"Knie l/r {kn[0]:.0f}° / {kn[1]:.0f}°     Tiefe zittert {jit:.1f} mm/Bild²"
            d.text((px0 + 470, y + 2), info, font=font(22), fill=grey)
            y += 40
        legend = ", ".join(
            f"{m['name']} {c}"
            for m, c in zip(
                methods, ("orange", "violett", "grün", "blau"), strict=False
            )
        )
        d.text(
            (30, H - 44), f"{legend}. Alle relativ zur Hüfte.", font=font(22), fill=grey
        )
        return np.array(im)

    print("Teil 1", flush=True)
    for i in range(s1.start, min(s1.stop, N)):
        write(
            render(
                i,
                "Teil 1: gleiche Bildzeit",
                "Wie unterscheiden sich die Posen?",
                False,
            )
        )

    live_card = [
        ("Teil 2: wie live", 58, True, white),
        ("Alle gleichzeitig gezeigt, so wie sie live ankommen:", 34, False, grey),
        ("MediaPipe sofort,", 40, True, MP_COL),
        (
            f"GVHMR {lag_ms / 1000:.2f} s später (10 Bilder Vorlauf, Pod, Netz),",
            40,
            True,
            GV_COL,
        ),
    ]
    if "EasyMocap live" in by:
        live_card.append(
            (
                f"EasyMocap live {el_lag_ms / 1000:.2f} s später (3 Bilder Vorlauf, SPIN, Mac),",
                40,
                True,
                EL_COL,
            )
        )
    if "EasyMocap offline" in by:
        live_card.append(
            (
                "EasyMocap offline gar nicht: es braucht das ganze Video.",
                40,
                True,
                EM_COL,
            )
        )
    live_card.append(
        ("Bei schnellen Bewegungen läuft GVHMR sichtbar hinterher.", 34, False, grey)
    )
    card(live_card, 4, top=200)
    s2 = slice(*(int(v) for v in a.teil2.split(":")))
    print("Teil 2", flush=True)
    for i in range(s2.start, min(s2.stop, N)):
        write(
            render(
                i,
                "Teil 2: wie live",
                f"GVHMR zeigt das Bild von vor {lag_ms / 1000:.2f} s",
                True,
            )
        )

    mpj, gvj = by["MediaPipe"]["mean_jit"], by["GVHMR"]["mean_jit"]
    knees = ", ".join(f"{m['name']} {m['mean_knee']:.0f}°" for m in methods)
    L, T = 24, 32  # Zeilen, Ueberschriften
    lines = [
        ("Teil 3: Vor- und Nachteile", 44, True, white),
        ("MediaPipe", T, True, MP_COL),
        (
            f"+ sofort (0 s Verzögerung, etwa {mp_ms:.0f} ms pro Bild), auf dem Mac, ohne Pod und Kosten",
            L,
            False,
            white,
        ),
        ("+ Hände und Gesicht aus demselben Modell", L, False, white),
        (
            (
                f"– Tiefe aus einem Bild geraten: zittert {mpj / max(gvj, 1e-6):.1f}× so stark wie GVHMR "
                f"({mpj:.1f} gegen {gvj:.1f} mm/Bild²)"
            ),
            L,
            False,
            white,
        ),
        ("GVHMR", T, True, GV_COL),
        (
            "+ Körpermodell und Bewegung über die Zeit: Tiefe ruhig und zusammenhängend",
            L,
            False,
            white,
        ),
        (
            f"– live {lag_ms / 1000:.2f} s später, braucht den Pod mit GPU (RTX 4090, etwa 0.89 $/h)",
            L,
            False,
            white,
        ),
        (
            "– fällt das Netz aus, übernimmt nach 1 s wieder MediaPipe; Hände bleiben von MediaPipe",
            L,
            False,
            white,
        ),
    ]
    if "EasyMocap offline" in by:
        emj = by["EasyMocap offline"]["mean_jit"]
        lines += [
            ("EasyMocap offline", T, True, EM_COL),
            (
                f"+ auf dem Mac ohne Pod, sehr ruhig ({emj:.1f} mm/Bild²): glättet über das ganze Video",
                L,
                False,
                white,
            ),
            (
                "– nur offline: braucht das ganze Video vorher (hier 78 s Rechnen für 33 s Video), live nicht möglich",
                L,
                False,
                white,
            ),
            (
                "– Tiefe nur aus 2D-Punkten, Glättung und einem Startwert (SPIN); nur SMPL, keine Hände",
                L,
                False,
                white,
            ),
        ]
    if "EasyMocap live" in by:
        elj = by["EasyMocap live"]["mean_jit"]
        lines += [
            ("EasyMocap live (neu)", T, True, EL_COL),
            (
                (
                    f"+ auf dem Mac ohne Pod, {el_lag_ms / 1000:.2f} s später (GVHMR {lag_ms / 1000:.2f} s), "
                    f"Tiefe ruhig ({elj:.1f} mm/Bild², GVHMR {gvj:.1f})"
                ),
                L,
                False,
                white,
            ),
            (
                (
                    f"– pro Bild SPIN ({SPIN_MS:.0f} ms) und Anpassung ({el_ms - SPIN_MS:.0f} ms) "
                    "zusätzlich zu MediaPipe: knapp für 30 fps"
                ),
                L,
                False,
                white,
            ),
            (
                "– Tiefe nur aus 2D-Punkten und SPIN; nur SMPL, Hände weiter von MediaPipe; noch nicht in der App",
                L,
                False,
                white,
            ),
        ]
    lines += [
        ("", 12, False, white),
        (f"Knie im Mittel gebeugt: {knees}", L, False, grey),
        (
            "Ohne Bezug gemessen (eine Kamera): Zahlen zeigen Verhalten, nicht den wahren Fehler.",
            24,
            False,
            grey,
        ),
    ]
    card(lines, 18, top=36)
    enc.stdin.close()
    enc.wait()
    print(a.out)


if __name__ == "__main__":
    main()
