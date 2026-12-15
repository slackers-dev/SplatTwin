"""Video: MediaPipe gegen GVHMR mit einer Kamera, auf derselben echten Aufnahme.

Drei Teile: (1) gleiche Bildzeit, von vorne und von der Seite (die Seite zeigt die geschaetzte Tiefe),
(2) wie live, GVHMR so spaet wie im Stream gemessen, (3) Tafel mit Vor- und Nachteilen und Zahlen.
Laeuft in der Umgebung von EasyMocap (SMPL fuer die Posen von GVHMR):

  data/tools/easymocap/.venv/bin/python scripts/gvhmr-stream/varianten_video.py \\
      [--video data/exavatar/beni/video.mp4] [--gvhmr data/gvhmr/beni] [--out data/vergleich/varianten.mp4]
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
    mpw = mp["world"][:, BODY33].astype(np.float64)
    mpw[~mp["found"]] = np.nan
    mpw = mpw - hip(mpw)[:, None]
    mp_img = mp["image"]

    # GVHMR live mit 10 Bildern Verzoegerung (gvhmr_stream_sim.py), im System der Kamera
    g = np.load(a.gvhmr / "posen_d10.npz")
    n = len(g["incam_body_pose"])
    x = np.zeros((n, 75))
    x[:, :3] = g["incam_global_orient"]
    x[:, 6:69] = g["incam_body_pose"]
    model = Model(a.easymocap)
    gv = model.solver.keypoints(x, g["incam_betas"].mean(0, keepdims=True)).reshape(
        n, 25, 3
    )[:, BODY_FROM_BODY25]
    gv = gv - hip(gv)[:, None]
    N = min(len(mpw), n)

    stream = ROOT / "data" / "gvhmr" / "stream-beni" / "stream.json"
    st = json.loads(stream.read_text()) if stream.exists() else {}
    lag_ms = float(st.get("verzoegerung_ms_median", 533.8))
    lag = round(lag_ms / 1000 * fps)
    mp_ms = float(st.get("mediapipe_ms_median", 14.0))

    k_mp, k_gv = knee(mpw[:N]), knee(gv[:N])
    j_mp, j_gv = depth_jitter(mpw[:N]), depth_jitter(gv[:N])
    s1 = slice(*(int(v) for v in a.teil1.split(":")))
    stats = {
        "mp_jit": float(np.nanmean(j_mp[s1])),
        "gv_jit": float(np.nanmean(j_gv[s1])),
        "mp_knee": float(np.nanmean(k_mp[s1])),
        "gv_knee": float(np.nanmean(k_gv[s1])),
        "mp_found": float(np.mean(mp["found"][s1])),
    }
    print(stats)

    a.out.parent.mkdir(parents=True, exist_ok=True)
    enc = subprocess.Popen(
        [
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
        + [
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
        ],
        stdin=subprocess.PIPE,
    )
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

    def card(lines: list[tuple[str, int, bool, tuple]], seconds: float) -> None:
        im = Image.new("RGB", (W, H), BG)
        d = ImageDraw.Draw(im)
        y = 170
        for text, size, bold, col in lines:
            d.text((160, y), text, font=font(size, bold), fill=col)
            y += int(size * 1.55)
        write(np.array(im), int(seconds * fps))

    white, grey = (235, 235, 235), (160, 165, 175)
    card(
        [
            ("Körper mit einer Kamera: MediaPipe gegen GVHMR", 58, True, white),
            (
                "Echte Aufnahme (Beni, 30 fps). Beide Verfahren auf demselben Video.",
                34,
                False,
                grey,
            ),
            ("", 20, False, grey),
            ("MediaPipe 1 Kamera  –  auf dem Mac, sofort", 40, True, MP_COL),
            (
                "GVHMR 1 Kamera  –  auf dem Pod (GPU), live mit 10 Bildern Vorlauf",
                40,
                True,
                GV_COL,
            ),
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
        ],
        5,
    )

    def render(i: int, title: str, sub: str, gv_index: int) -> np.ndarray:
        img = np.full((H, W, 3), BG[::-1], np.uint8)
        # Kamera links mit den Bildpunkten von MediaPipe
        cam = frame(i)
        ch = H - 150
        cw = int(cam.shape[1] * ch / cam.shape[0])
        small = cv2.resize(cam, (cw, ch), interpolation=cv2.INTER_AREA)
        sc = ch / cam.shape[0]
        p2 = mp_img[i, BODY33, :2] * sc
        p2[mp_img[i, BODY33, 2] < 0.5] = np.nan
        draw_skel(small, p2, MP_COL, 2)
        img[90 : 90 + ch, 30 : 30 + cw] = small
        # vorne und Seite
        px0 = 30 + cw + 30
        pw = (W - px0 - 30 - 30) // 2
        s = 330
        for k, (axis, label) in enumerate(
            (("x", "von vorne"), ("z", "von der Seite: Tiefe ←Kamera"))
        ):
            x0 = px0 + k * (pw + 30)
            panel_bg(img, x0, 90, pw, ch)
            cx, cy = x0 + pw // 2, 90 + ch // 2 - 40
            if axis == "z":
                side_panel(img, x0, 90, pw, ch, s, cy)
            if 0 <= gv_index < N and np.isfinite(gv[gv_index]).all():
                draw_skel(img, view(gv[gv_index], axis, cx, cy, s), GV_COL, 4)
            if np.isfinite(mpw[i]).all():
                draw_skel(img, view(mpw[i], axis, cx, cy, s), MP_COL, 4)
        im = Image.fromarray(img[..., ::-1].copy())
        d = ImageDraw.Draw(im)
        d.text((30, 18), title, font=font(38, True), fill=white)
        d.text(
            (30 + d.textlength(title, font=font(38, True)) + 24, 30),
            sub,
            font=font(26),
            fill=grey,
        )
        for k, label in enumerate(
            ("Von vorne", "Von der Seite  (Kamera links, Tiefe nach rechts)")
        ):
            d.text(
                (px0 + k * (pw + 30) + 20, 104), label, font=font(26, True), fill=grey
            )
        # Zahlen pro Bild unten in den Feldern
        w0 = max(0, i - 15)
        rows = [
            (
                "MediaPipe",
                MP_COL,
                k_mp[i] if i < N else (np.nan, np.nan),
                np.nanmean(j_mp[w0 : i + 1]) if i < N else np.nan,
            ),
            (
                "GVHMR" + (" (live)" if gv_index != i else ""),
                GV_COL,
                k_gv[gv_index] if 0 <= gv_index < N else (np.nan, np.nan),
                np.nanmean(j_gv[max(0, gv_index - 15) : gv_index + 1])
                if gv_index >= 0
                else np.nan,
            ),
        ]
        y = 90 + ch - 80
        for k, (name, col, kn, jit) in enumerate(rows):
            x0 = px0 + k * (pw + 30) + 20
            d.text((x0, y), name, font=font(26, True), fill=col)
            d.text(
                (x0, y + 32),
                f"Knie l/r {kn[0]:.0f}° / {kn[1]:.0f}°   Tiefe zittert {jit:.1f} mm/Bild²",
                font=font(22),
                fill=grey,
            )
        d.text(
            (30, H - 44),
            "MediaPipe orange, GVHMR violett. Beide relativ zur Hüfte.",
            font=font(22),
            fill=grey,
        )
        return np.array(im)

    print("Teil 1", flush=True)
    for i in range(s1.start, min(s1.stop, N)):
        write(
            render(
                i, "Teil 1: gleiche Bildzeit", "Wie unterscheiden sich die Posen?", i
            )
        )

    card(
        [
            ("Teil 2: wie live", 58, True, white),
            ("Beide gleichzeitig gezeigt, so wie sie live ankommen:", 34, False, grey),
            ("MediaPipe sofort,", 40, True, MP_COL),
            (
                f"GVHMR {lag_ms / 1000:.2f} s später (10 Bilder Vorlauf, Pod, Netz).",
                40,
                True,
                GV_COL,
            ),
            (
                "Bei schnellen Bewegungen läuft GVHMR sichtbar hinterher.",
                34,
                False,
                grey,
            ),
        ],
        3,
    )
    s2 = slice(*(int(v) for v in a.teil2.split(":")))
    print("Teil 2", flush=True)
    for i in range(s2.start, min(s2.stop, N)):
        write(
            render(
                i,
                "Teil 2: wie live",
                f"GVHMR zeigt das Bild von vor {lag_ms / 1000:.2f} s",
                i - lag,
            )
        )

    d_jit = stats["mp_jit"] / max(stats["gv_jit"], 1e-6)
    card(
        [
            ("Teil 3: Vor- und Nachteile", 58, True, white),
            ("MediaPipe 1 Kamera", 40, True, MP_COL),
            (
                f"+ sofort (0 s Verzögerung, etwa {mp_ms:.0f} ms pro Bild), auf dem Mac, ohne Pod und Kosten",
                30,
                False,
                white,
            ),
            ("+ Hände und Gesicht aus demselben Modell", 30, False, white),
            (
                (
                    f"– Tiefe aus einem Bild geraten: zittert {d_jit:.1f}× so stark wie GVHMR "
                    f"({stats['mp_jit']:.1f} gegen {stats['gv_jit']:.1f} mm/Bild²)"
                ),
                30,
                False,
                white,
            ),
            (
                f"– Knie im Mittel {stats['mp_knee']:.0f}° gebeugt (GVHMR {stats['gv_knee']:.0f}°): "
                + (
                    "stärker gebeugt"
                    if stats["mp_knee"] > stats["gv_knee"] + 5
                    else "kaum Unterschied, der liegt in der Tiefe"
                ),
                30,
                False,
                white,
            ),
            ("", 14, False, white),
            ("GVHMR 1 Kamera", 40, True, GV_COL),
            (
                "+ Körpermodell und Bewegung über die Zeit: Tiefe ruhig und zusammenhängend",
                30,
                False,
                white,
            ),
            (
                f"– live {lag_ms / 1000:.2f} s später, braucht den Pod mit GPU (RTX 4090, etwa 0.89 $/h)",
                30,
                False,
                white,
            ),
            (
                "– fällt das Netz aus, übernimmt nach 1 s wieder MediaPipe; Hände bleiben von MediaPipe",
                30,
                False,
                white,
            ),
            ("", 14, False, white),
            (
                "Ohne Bezug gemessen (eine Kamera): Zahlen zeigen Verhalten, nicht den wahren Fehler.",
                26,
                False,
                grey,
            ),
        ],
        12,
    )
    enc.stdin.close()
    enc.wait()
    print(a.out)


if __name__ == "__main__":
    main()
