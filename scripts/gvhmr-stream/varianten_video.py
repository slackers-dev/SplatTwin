"""Video: Koerper mit einer Kamera live (MediaPipe, GVHMR, EasyMocap live) gegen den Bestwert offline.

Eine Reihe: links das Kamerabild mit den drei Live-Varianten darueber, daneben dieselben von der Seite (die
Seite zeigt die geschaetzte Tiefe), rechts GVHMR offline und EasyMocap offline (ganzes Video, live nicht
moeglich) als 3D-Figuren, um die die Kamera langsam kreist. Drei Teile: (1) gleiche Bildzeit, (2) wie live,
jede Variante so spaet wie gemessen, (3) Tafel mit Vor- und Nachteilen und Zahlen.

Quellen: mediapipe.npz und posen_d10.npz / posen_offline.npz (GVHMR, SMPL-X im System der Kamera, K aus
hmr4d_results.pt; gezeigt mit SMPL, das Becken an die Stelle von SMPL-X gesetzt), joints25_live.npz
(scripts/easymocap-live/mono_sim.py) und output-smpl/ mit joints25.npz (scripts/gvhmr-stream/easymocap_mono.py)
im Ordner --easymocap-mono. SMPL-X (models_smplx_v1_1.zip) nur fuer das Becken in Ruhehaltung. Laeuft in der
Umgebung von EasyMocap:

  data/tools/easymocap/.venv/bin/python scripts/gvhmr-stream/varianten_video.py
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
GO_COL = (240, 150, 210)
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


LIMBS = [
    3,
    4,
    5,
    6,
    7,
    8,
    11,
    12,
    13,
    14,
]  # Schultern, Ellbogen, Handgelenke, Knie, Knoechel
K_EASYMOCAP = np.array(
    [[1296.0, 0, 540], [0, 1296, 960], [0, 0, 1]]
)  # create_blank_camera: 1.2 x kurze Seite


SMPLX_ZIP = ROOT / "data" / "models" / "mpi" / "models_smplx_v1_1.zip"


def smplx_pelvis(betas: np.ndarray) -> np.ndarray:
    """Becken von SMPL-X neutral in Ruhehaltung fuer diese Form (dort dreht global_orient)."""
    import io
    import zipfile

    z = zipfile.ZipFile(SMPLX_ZIP)
    d = np.load(io.BytesIO(z.read("models/smplx/SMPLX_NEUTRAL.npz")), allow_pickle=True)
    v = d["v_template"] + d["shapedirs"][:, :, : len(betas)] @ betas
    return d["J_regressor"][0] @ v


def gvhmr_params(path: Path, model: Model) -> tuple[np.ndarray, np.ndarray]:
    """GVHMR incam (SMPL-X, Drehung um das Becken) -> Parameter x (n, 75) fuer SMPL von EasyMocap, das um den
    Ursprung dreht: Th so, dass das Becken von SMPL dort liegt, wo GVHMR das Becken von SMPL-X hat."""
    g = np.load(path)
    n = len(g["incam_body_pose"])
    betas = g["incam_betas"].mean(0).astype(np.float64)
    shapes = betas[None]
    j0_s = model.body(
        poses=np.zeros((1, 72)),
        shapes=shapes,
        Rh=np.zeros((1, 3)),
        Th=np.zeros((1, 3)),
        return_verts=False,
        return_smpl_joints=True,
        return_tensor=False,
    )[0, 0]
    j0_x = smplx_pelvis(betas)
    R = np.stack(
        [cv2.Rodrigues(r.astype(np.float64))[0] for r in g["incam_global_orient"]]
    )
    x = np.zeros((n, 75))
    x[:, :3] = g["incam_global_orient"]
    x[:, 3:6] = j0_x + g["incam_transl"] - R @ j0_s
    x[:, 6:69] = g["incam_body_pose"]
    return x, shapes


def place(a: np.ndarray, N: int, start: int = 0) -> np.ndarray:
    out = np.full(
        (N,) + a.shape[1:],
        np.nan,
        dtype=np.float32 if a.ndim == 3 and a.shape[1] > 100 else float,
    )
    m = min(len(a), N - start)
    out[start : start + m] = a[:m]
    return out


def project(X: np.ndarray, K: np.ndarray) -> np.ndarray:
    p = X @ K.T
    return p[..., :2] / p[..., 2:]


def rot_y(deg: float) -> np.ndarray:
    a = np.radians(deg)
    return np.array([[np.cos(a), 0, np.sin(a)], [0, 1, 0], [-np.sin(a), 0, np.cos(a)]])


def draw_mesh(
    img: np.ndarray, V: np.ndarray, faces: np.ndarray, cx: int, cy: int, s: float, color
) -> None:
    """Figur mit dem Maleralgorithmus: Dreiecke von hinten nach vorne, Licht von vorne. V (n, 3) relativ zur
    Huefte, schon gedreht; Blick entlang +z, y nach unten."""
    T = V[faces]  # (F, 3, 3)
    nrm = np.cross(T[:, 1] - T[:, 0], T[:, 2] - T[:, 0])
    nrm /= np.linalg.norm(nrm, axis=1, keepdims=True) + 1e-12
    front = nrm[:, 2] < 0
    T, nrm = T[front], nrm[front]
    order = np.argsort(-T[:, :, 2].mean(1))
    shade = 0.3 + 0.7 * np.clip(-nrm[order, 2], 0, 1)
    pts = np.round(
        np.stack([cx + T[order, :, 0] * s, cy + T[order, :, 1] * s], -1)
    ).astype(np.int32)
    base = np.array(color[::-1], np.float64)
    cols = (shade[:, None] * base).astype(np.int32)
    for p, c in zip(pts, cols, strict=True):
        cv2.fillConvexPoly(img, p, (int(c[0]), int(c[1]), int(c[2])), cv2.LINE_8)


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
        "--drehung",
        type=float,
        default=24.0,
        help="Grad pro Sekunde fuer die 3D-Figuren",
    )
    ap.add_argument(
        "--easymocap", default=str(ROOT / "data" / "tools" / "easymocap" / "EasyMocap")
    )
    a = ap.parse_args()
    warnings.filterwarnings("ignore", category=RuntimeWarning)
    import glob

    import torch

    mp = np.load(a.gvhmr / "mediapipe.npz")
    fps = float(mp["fps"])
    N = len(mp["world"])
    mpw = mp["world"][:, BODY33].astype(np.float64)
    mpw[~mp["found"]] = np.nan
    mp_img = mp["image"]
    s1 = slice(*(int(v) for v in a.teil1.split(":")))
    s2 = slice(*(int(v) for v in a.teil2.split(":")))
    lo = min(s1.start, s2.start)

    model = Model(a.easymocap)
    K_gv = torch.load(
        a.gvhmr / "hmr4d_results.pt", map_location="cpu", weights_only=False
    )["K_fullimg"][0]
    K_gv = K_gv.numpy().astype(np.float64)
    x, sh = gvhmr_params(a.gvhmr / "posen_d10.npz", model)
    gv_live = place(model.solver.keypoints(x, sh).reshape(-1, 25, 3), N)
    x, sh = gvhmr_params(a.gvhmr / "posen_offline.npz", model)
    gv_off = place(model.solver.keypoints(x, sh).reshape(-1, 25, 3), N)
    # Figur GVHMR offline: SMPL-Netz mit denselben Parametern
    with torch.no_grad():
        poses = np.concatenate([np.zeros((len(x), 3)), x[:, 6:]], 1)
        verts = model.body(
            poses=poses[lo:],
            shapes=sh,
            Rh=x[lo:, :3],
            Th=x[lo:, 3:6],
            return_tensor=False,
        )
    gv_verts = place(np.asarray(verts, np.float32), N, lo)
    e = np.load(a.easymocap_mono / "joints25_live.npz")
    el = place(e["joints"], N, int(e["start"]))
    el_ms, el_delay = float(np.median(e["ms"])) + SPIN_MS, int(e["delay"])
    e = np.load(a.easymocap_mono / "joints25.npz")
    em_start = int(e["start"])
    em = place(e["joints"], N, em_start)
    # Figur EasyMocap offline: Netz mit dem Koerpermodell, mit dem EasyMocap angepasst hat
    sys.path.insert(0, a.easymocap)
    from easymocap.config.baseconfig import Config, load_object

    cwd = os.getcwd()
    os.chdir(a.easymocap)
    cfg = Config.load(
        "config/model/smpl.yml",
        ["args.device", "cpu", "args.model_path", "data/smplx/smpl/SMPL_NEUTRAL.pkl"],
    )
    body = load_object(cfg.module, cfg.args)
    os.chdir(cwd)
    P: dict[str, list] = {k: [] for k in ("poses", "shapes", "Rh", "Th")}
    for f in sorted(
        glob.glob(str(a.easymocap_mono / "output-smpl" / "smpl" / "*" / "*.json"))
    ):
        p = json.loads(Path(f).read_text())["annots"][0]
        for key, vals in P.items():
            vals.append(np.array(p[key], np.float32).reshape(-1))
    with torch.no_grad():
        ev = body(
            return_verts=True,
            return_tensor=False,
            **{k: torch.tensor(np.stack(v)) for k, v in P.items()},
        )
    em_verts = place(np.asarray(ev, np.float32), N, em_start)
    faces = {
        "gv": np.asarray(model.body.faces, np.int64),
        "em": np.asarray(body.faces, np.int64),
    }

    st = json.loads(
        (ROOT / "data" / "gvhmr" / "stream-beni" / "stream.json").read_text()
    )
    gv_lag_ms = float(st.get("verzoegerung_ms_median", 533.8))
    mp_ms = float(st.get("mediapipe_ms_median", 14.0))
    el_lag_ms = el_delay * 1000 / fps + el_ms

    def method(name, col, j25, K, lag_ms):
        rel = j25[:, BODY_FROM_BODY25] if j25.shape[1] == 25 else j25
        return {
            "name": name,
            "col": col,
            "rel": rel - hip(rel)[:, None],
            "abs": j25 if K is not None else None,
            "K": K,
            "lag_ms": lag_ms,
            "lag": round(lag_ms / 1000 * fps),
        }

    live = [
        method("MediaPipe", MP_COL, mpw, None, 0.0),
        method("GVHMR live", GV_COL, gv_live, K_gv, gv_lag_ms),
        method("EasyMocap live", EL_COL, el, K_EASYMOCAP, el_lag_ms),
    ]
    offline = [
        method("GVHMR offline", GO_COL, gv_off, K_gv, 0.0),
        method("EasyMocap offline", EM_COL, em, K_EASYMOCAP, 0.0),
    ]
    offline[0]["verts"], offline[0]["faces"] = gv_verts, faces["gv"]
    offline[1]["verts"], offline[1]["faces"] = em_verts, faces["em"]
    for m in offline:
        j = m["abs"]
        m["hip_abs"] = (j[:, 9] + j[:, 12]) / 2
    for m in live + offline:
        m["knee"] = knee(m["rel"])
        m["jit"] = depth_jitter(m["rel"])
        m["mean_jit"] = float(np.nanmean(m["jit"][s1]))
        m["mean_knee"] = float(np.nanmean(m["knee"][s1]))
        for o, key in ((offline[0], "to_gv"), (offline[1], "to_em")):
            dist = np.linalg.norm(m["rel"][:, LIMBS] - o["rel"][:, LIMBS], axis=-1)
            m[key] = np.nanmean(dist, -1) * 1000
            m["mean_" + key] = float(np.nanmean(m[key][s1]))
        print(
            f"{m['name']:18s} Tiefe zittert {m['mean_jit']:4.1f}  Knie {m['mean_knee']:4.1f}°  "
            f"zu GVHMR offline {m['mean_to_gv']:5.1f}, zu EasyMocap offline {m['mean_to_em']:5.1f} mm"
        )
    off_gap = offline[0]["mean_to_em"]
    by = {m["name"]: m for m in live + offline}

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

    def card(lines, seconds: float, top: int = 130) -> None:
        im = Image.new("RGB", (W, H), BG)
        d = ImageDraw.Draw(im)
        y = top
        for text, size, bold, col in lines:
            d.text((140, y), text, font=font(size, bold), fill=col)
            y += int(size * 1.5)
        write(np.array(im), int(seconds * fps))

    card(
        [
            ("Körper mit einer Kamera: live gegen den Bestwert", 54, True, white),
            (
                "Echte Aufnahme (Beni, 30 fps), alle auf demselben Video.",
                32,
                False,
                grey,
            ),
            ("", 16, False, grey),
            ("Live (im Bild und von der Seite)", 38, True, white),
            ("MediaPipe  –  Mac, sofort", 34, True, MP_COL),
            (
                f"GVHMR live  –  Pod mit GPU, {gv_lag_ms / 1000:.2f} s später (im Stream gemessen)",
                34,
                True,
                GV_COL,
            ),
            (
                f"EasyMocap live  –  Mac, {el_lag_ms / 1000:.2f} s später (Fenster von 10 Bildern, neu)",
                34,
                True,
                EL_COL,
            ),
            ("", 16, False, grey),
            (
                "Bestwert offline (als 3D-Figur, rechnet über das ganze Video, live nicht möglich)",
                38,
                True,
                white,
            ),
            ("GVHMR offline", 34, True, GO_COL),
            ("EasyMocap offline", 34, True, EM_COL),
            ("", 16, False, grey),
            (
                "Teil 1: gleiche Bildzeit   Teil 2: wie live   Teil 3: Vor- und Nachteile",
                30,
                False,
                grey,
            ),
        ],
        7,
        top=110,
    )

    CH, Y0 = 960, 90  # Kamerabild
    X1 = 30 + 540 + 20  # Live von der Seite
    W1 = 520
    X2 = X1 + W1 + 20  # Bestwert offline
    W2 = W - X2 - 30
    S_SIDE, S_MESH = 280, 260  # Pixel pro Meter
    frames_done = {"n": 0}

    def render(i: int, title: str, sub: str, as_live: bool) -> np.ndarray:
        img = np.full((H, W, 3), BG[::-1], np.uint8)
        cam = frame(i)
        sc = CH / cam.shape[0]
        cw = int(cam.shape[1] * sc)
        small = cv2.resize(cam, (cw, CH), interpolation=cv2.INTER_AREA)
        idx = {m["name"]: (i - m["lag"] if as_live else i) for m in live + offline}
        for m in reversed(live):
            k = idx[m["name"]]
            if not 0 <= k < N:
                continue
            if m["K"] is None:
                p2 = mp_img[k, BODY33, :2].astype(np.float64)
                p2[mp_img[k, BODY33, 2] < 0.5] = np.nan
            else:
                p2 = project(m["abs"][k], m["K"])[BODY_FROM_BODY25]
            draw_skel(small, p2 * sc, m["col"], 3)
        img[Y0 : Y0 + CH, 30 : 30 + cw] = small
        texts = []
        # Live von der Seite
        panel_bg(img, X1, Y0, W1, CH)
        cx, cy = X1 + W1 // 2, Y0 + CH // 2 - 80
        for dz in (-0.5, 0.0, 0.5):
            gx = int(cx + dz * S_SIDE)
            cv2.line(
                img, (gx, Y0 + 60), (gx, Y0 + CH - 170), (60, 64, 72), 1, cv2.LINE_AA
            )
        for m in reversed(live):
            k = idx[m["name"]]
            if 0 <= k < N and np.isfinite(m["rel"][k]).all():
                draw_skel(img, view(m["rel"][k], "z", cx, cy, S_SIDE), m["col"], 4)
        texts.append(((X1 + 18, Y0 + 14), "Live von der Seite", 26, True, white))
        texts.append(
            ((X1 + 18, Y0 + 46), "Kamera links, Tiefe nach rechts", 19, False, grey)
        )
        ty = Y0 + CH - 150
        for m in live:
            k = idx[m["name"]]
            lag = f"  +{m['lag_ms'] / 1000:.2f} s" if as_live and m["lag"] else ""
            texts.append(((X1 + 18, ty), m["name"] + lag, 21, True, m["col"]))
            if 0 <= k < N and np.isfinite(m["rel"][k]).all():
                kn = m["knee"][k]
                jit = np.nanmean(m["jit"][max(0, k - 15) : k + 1])
                info = (
                    f"Knie {kn[0]:.0f}°/{kn[1]:.0f}°  Tiefe {jit:.1f}  "
                    f"zu offline GV {m['to_gv'][k]:.0f} / EM {m['to_em'][k]:.0f} mm"
                )
            else:
                info = "–"
            texts.append(((X1 + 18, ty + 25), info, 17, False, grey))
            ty += 50
        # Bestwert offline als Figuren, Kamera kreist um die Hochachse
        panel_bg(img, X2, Y0, W2, CH)
        ang = (frames_done["n"] / fps * a.drehung) % 360
        Rv = rot_y(ang)
        half = W2 // 2
        for col, m in enumerate(offline):
            k = idx[m["name"]]
            ccx, ccy = X2 + col * half + half // 2, Y0 + CH // 2 + 20
            if 0 <= k < N and np.isfinite(m["verts"][k]).all():
                V = (m["verts"][k].astype(np.float64) - m["hip_abs"][k]) @ Rv.T
                draw_mesh(img, V, m["faces"], ccx, ccy, S_MESH, m["col"])
            texts.append(
                ((X2 + col * half + 18, Y0 + 60), m["name"], 24, True, m["col"])
            )
            if 0 <= k < N and np.isfinite(m["rel"][k]).all():
                kn = m["knee"][k]
                jit = np.nanmean(m["jit"][max(0, k - 15) : k + 1])
                texts.append(
                    (
                        (X2 + col * half + 18, Y0 + 92),
                        f"Knie {kn[0]:.0f}°/{kn[1]:.0f}°  Tiefe {jit:.1f}",
                        17,
                        False,
                        grey,
                    )
                )
        texts.append(
            ((X2 + 18, Y0 + 14), "Bestwert offline (ganzes Video)", 26, True, white)
        )
        texts.append(
            (
                (X2 + 18, Y0 + CH - 36),
                f"Blick dreht um die Figur: {ang:3.0f}° (0° = wie die Kamera)",
                19,
                False,
                grey,
            )
        )
        im = Image.fromarray(img[..., ::-1].copy())
        d = ImageDraw.Draw(im)
        d.text((30, 18), title, font=font(38, True), fill=white)
        d.text(
            (30 + d.textlength(title, font=font(38, True)) + 24, 30),
            sub,
            font=font(26),
            fill=grey,
        )
        for (x_, y_), t, size, bold, colr in texts:
            d.text((x_, y_), t, font=font(size, bold), fill=colr)
        d.text(
            (30, Y0 + CH + 2),
            "Tiefe: zittert in mm/Bild². Zu offline GV / EM: Abstand zu GVHMR / EasyMocap offline "
            "(Schultern bis Knöchel, relativ zur Hüfte). Zahlen pro Bild.",
            font=font(18),
            fill=grey,
        )
        frames_done["n"] += 1
        return np.array(im)

    print("Teil 1", flush=True)
    for i in range(s1.start, min(s1.stop, N)):
        write(render(i, "Teil 1: gleiche Bildzeit", "Wie gut sind die Posen?", False))

    card(
        [
            ("Teil 2: wie live", 58, True, white),
            ("Jede Live-Variante so spät, wie sie live ankommt:", 34, False, grey),
            ("MediaPipe sofort,", 40, True, MP_COL),
            (f"EasyMocap live {el_lag_ms / 1000:.2f} s später,", 40, True, EL_COL),
            (f"GVHMR live {gv_lag_ms / 1000:.2f} s später.", 40, True, GV_COL),
            (
                "Der Bestwert rechts bleibt auf dem aktuellen Bild (offline, zum Vergleich).",
                34,
                False,
                grey,
            ),
        ],
        4,
        top=220,
    )
    print("Teil 2", flush=True)
    for i in range(s2.start, min(s2.stop, N)):
        write(render(i, "Teil 2: wie live", "Wer läuft hinterher?", True))

    mpm, gvm, elm = by["MediaPipe"], by["GVHMR live"], by["EasyMocap live"]
    L, T = 26, 34
    card(
        [
            ("Teil 3: Vor- und Nachteile", 46, True, white),
            ("MediaPipe", T, True, MP_COL),
            (
                f"+ sofort, etwa {mp_ms:.0f} ms pro Bild, auf dem Mac; Hände und Gesicht aus demselben Modell",
                L,
                False,
                white,
            ),
            (
                (
                    f"– Tiefe aus einem Bild geraten: zittert {mpm['mean_jit']:.1f} mm/Bild², {mpm['mean_to_gv']:.0f} / "
                    f"{mpm['mean_to_em']:.0f} mm von GVHMR / EasyMocap offline (andere Punkte, zählt mit)"
                ),
                L,
                False,
                white,
            ),
            ("GVHMR live", T, True, GV_COL),
            (
                f"+ ruhig ({gvm['mean_jit']:.1f} mm/Bild²), live kostet wenig: {gvm['mean_to_gv']:.0f} mm neben GVHMR offline",
                L,
                False,
                white,
            ),
            (
                f"– {gv_lag_ms / 1000:.2f} s später, braucht den Pod mit GPU (RTX 4090, etwa 0.89 $/h) und das Netz",
                L,
                False,
                white,
            ),
            ("EasyMocap live (neu)", T, True, EL_COL),
            (
                (
                    f"+ auf dem Mac ohne Pod, {el_lag_ms / 1000:.2f} s später; {elm['mean_jit']:.1f} mm/Bild², "
                    f"{elm['mean_to_em']:.0f} mm neben EasyMocap offline"
                ),
                L,
                False,
                white,
            ),
            (
                (
                    f"– pro Bild SPIN ({SPIN_MS:.0f} ms) und Anpassung ({el_ms - SPIN_MS:.0f} ms) neben MediaPipe: "
                    "knapp für 30 fps; noch nicht in der App"
                ),
                L,
                False,
                white,
            ),
            ("Bestwert offline", T, True, white),
            (
                (
                    f"GVHMR offline {by['GVHMR offline']['mean_jit']:.1f} und EasyMocap offline "
                    f"{by['EasyMocap offline']['mean_jit']:.1f} mm/Bild², aber untereinander {off_gap:.0f} mm auseinander: "
                    "wer recht hat, zeigt eine Kamera nicht"
                ),
                L,
                False,
                white,
            ),
            ("", 12, False, white),
            (
                "Knie im Mittel gebeugt: "
                + ", ".join(
                    f"{m['name']} {m['mean_knee']:.0f}°" for m in live + offline
                ),
                22,
                False,
                grey,
            ),
            (
                "Eine Kamera, keine Wahrheit: auch der Bestwert offline ist nur geschätzt.",
                22,
                False,
                grey,
            ),
        ],
        18,
        top=50,
    )
    enc.stdin.close()
    enc.wait()
    print(a.out)


if __name__ == "__main__":
    main()
