"""Drei Videos einer Aufnahme fuer den Vergleich vorbereiten (Schritt 1 von 2, Umgebung von uv).

Zeitabgleich ueber den Klatscher im Ton, Kalibrierung mit dem ChArUco-Brett (Linse jeder Kamera, Lage von B
und C zu A, in Metern), MediaPipe heavy auf jedem Bild. B und C werden auf die Bildzeiten von A umgerechnet
(linear zwischen zwei Bildern), danach der Zeitversatz mit der Epipolargeometrie auf wenige ms verfeinert.

  uv run python scripts/vergleich-3kam/vorbereiten.py data/vergleich/<name> --feld 0.04
  uv run python scripts/vergleich-3kam/vorbereiten.py --brett-bild brett.png   # Brett zum Anzeigen

Im Ordner liegen a.*, b.* und c.* (mov oder mp4). Ausgabe dort: punkte.npz und vorbereitung.json.

Koordinaten: Kamera A (x rechts, y unten, z Blickrichtung, Meter). x_V = R_V x_A + T_V. Bildpunkte normiert
und entzerrt (n = K^-1 Pixel), wie sie die Mac-App an den EasyMocap-Server schickt.
"""

from __future__ import annotations

import argparse
import json
import subprocess
import time
from pathlib import Path

import cv2
import numpy as np

CAMS = ("a", "b", "c")
MAX_SIDE = 1280  # Bilder vor allem anderen auf diese Seitenlaenge verkleinern
VIS_MIN = 0.5  # MediaPipe-Punkte mit weniger Sichtbarkeit zaehlen nicht
BOARD_DICT = cv2.aruco.DICT_5X5_100


def board(squares: tuple[int, int], field: float) -> cv2.aruco.CharucoBoard:
    d = cv2.aruco.getPredefinedDictionary(BOARD_DICT)
    return cv2.aruco.CharucoBoard(squares, field, field * 0.75, d)


# MARK: Video und Ton


def find_video(folder: Path, cam: str) -> Path:
    found = [
        p
        for p in sorted(folder.iterdir())
        if p.stem.lower() == cam and p.suffix.lower() in (".mov", ".mp4", ".m4v")
    ]
    if not found:
        raise SystemExit(f"{folder}: Video {cam}.mov oder {cam}.mp4 fehlt")
    return found[0]


def audio(path: Path, seconds: float, rate: int = 8000) -> np.ndarray | None:
    cmd = ["ffmpeg", "-v", "error", "-i", str(path), "-t", str(seconds)]
    cmd += ["-vn", "-ac", "1", "-ar", str(rate), "-f", "f32le", "-"]
    out = subprocess.run(cmd, check=False, capture_output=True)
    if out.returncode != 0 or not out.stdout:
        return None
    return np.frombuffer(out.stdout, np.float32)


def onsets(x: np.ndarray, rate: int, hop: float = 0.002) -> np.ndarray:
    """Einsatzstaerke pro 2 ms: Zunahme der Lautstaerke, der Klatscher ist ein steiler Sprung."""
    n = int(rate * hop)
    e = np.sqrt(np.mean(x[: len(x) // n * n].reshape(-1, n) ** 2, axis=1))
    e = np.log1p(100 * e)
    d = np.maximum(np.diff(e, prepend=e[0]), 0)
    return d - d.mean()


def audio_offset(
    ref: np.ndarray, other: np.ndarray, rate: int, max_s: float
) -> tuple[float, float]:
    """Versatz o (s), so dass ein Ereignis bei t in A bei t + o in der anderen Aufnahme liegt; dazu wie
    deutlich der Gipfel ist (Gipfel durch zweitbesten ausserhalb von 50 ms)."""
    hop = 0.002
    a, b = onsets(ref, rate, hop), onsets(other, rate, hop)
    n = 1 << int(np.ceil(np.log2(len(a) + len(b))))
    c = np.fft.irfft(np.fft.rfft(b, n) * np.conj(np.fft.rfft(a, n)), n)
    lags = np.r_[np.arange(0, len(b)), np.arange(-len(a) + 1, 0)]
    vals = np.r_[c[: len(b)], c[n - len(a) + 1 :]]
    keep = np.abs(lags) * hop <= max_s
    lags, vals = lags[keep], vals[keep]
    best = int(np.argmax(vals))
    far = np.abs(lags - lags[best]) * hop > 0.05
    second = vals[far].max() if far.any() else 0.0
    return float(lags[best] * hop), float(vals[best] / max(second, 1e-9))


# MARK: Ein Durchgang pro Video


def scan(
    path: Path,
    charuco: cv2.aruco.CharucoBoard,
    pose_model: Path,
    board_stride: int,
    world: bool,
) -> dict:
    """Liest das Video einmal: Bildzeiten, Brett (alle board_stride Bilder) und MediaPipe auf jedem Bild."""
    import mediapipe as mp

    cap = cv2.VideoCapture(str(path))
    if not cap.isOpened():
        raise SystemExit(f"{path}: laesst sich nicht oeffnen")
    fps = cap.get(cv2.CAP_PROP_FPS) or 30.0
    detector = cv2.aruco.CharucoDetector(charuco)
    opts = mp.tasks.vision.PoseLandmarkerOptions(
        base_options=mp.tasks.BaseOptions(model_asset_path=str(pose_model)),
        running_mode=mp.tasks.vision.RunningMode.VIDEO,
    )
    times, px, wl, boards, ms = [], [], [], [], []
    scale, size = 1.0, (0, 0)
    last_ms = -1
    with mp.tasks.vision.PoseLandmarker.create_from_options(opts) as lm:
        i = 0
        while True:
            ok, img = cap.read()
            if not ok:
                break
            t = cap.get(cv2.CAP_PROP_POS_MSEC) / 1000
            if i > 0 and t <= times[-1]:  # manche Container liefern keine Zeiten
                t = i / fps
            if i == 0:
                h, w = img.shape[:2]
                scale = min(1.0, MAX_SIDE / max(h, w))
                size = (round(w * scale), round(h * scale))
            if scale < 1:
                img = cv2.resize(img, size, interpolation=cv2.INTER_AREA)
            times.append(t)
            if i % board_stride == 0:
                gray = cv2.cvtColor(img, cv2.COLOR_BGR2GRAY)
                corners, ids, _, _ = detector.detectBoard(gray)
                if ids is not None and len(ids) >= 6:
                    boards.append((i, ids.reshape(-1), corners.reshape(-1, 2)))
            stamp = max(int(t * 1000), last_ms + 1)
            last_ms = stamp
            rgb = cv2.cvtColor(img, cv2.COLOR_BGR2RGB)
            t0 = time.perf_counter()
            res = lm.detect_for_video(
                mp.Image(image_format=mp.ImageFormat.SRGB, data=rgb), stamp
            )
            ms.append(1000 * (time.perf_counter() - t0))
            if res.pose_landmarks:
                px.append(
                    [
                        [q.x * size[0], q.y * size[1], q.visibility]
                        for q in res.pose_landmarks[0]
                    ]
                )
                wl.append(
                    [[q.x, q.y, q.z] for q in res.pose_world_landmarks[0]]
                    if world
                    else []
                )
            else:
                px.append(np.zeros((33, 3)))
                wl.append(np.full((33, 3), np.nan) if world else [])
            i += 1
            if i % 300 == 0:
                print(f"  {path.name}: {i} Bilder, {len(boards)} mit Brett", flush=True)
    print(
        f"  {path.name}: {i} Bilder ({fps:.2f} fps, {size[0]}×{size[1]}), {len(boards)} mit Brett"
    )
    return {
        "t": np.array(times),
        "px": np.array(px, np.float64),
        "world": np.array(wl, np.float64) if world else None,
        "boards": boards,
        "size": size,
        "scale": scale,
        "fps": fps,
        "mp_ms": float(np.median(ms[10:] or ms)),
    }


# MARK: Kalibrierung


def intrinsics(
    scan_: dict, charuco: cv2.aruco.CharucoBoard, max_views: int = 120
) -> dict:
    obj_all = charuco.getChessboardCorners()
    views = [b for b in scan_["boards"] if len(b[1]) >= 8]
    if len(views) < 8:
        raise SystemExit(
            f"nur {len(views)} Bilder mit Brett (mindestens 8): Brett laenger und naeher zeigen"
        )
    pick = (
        np.linspace(0, len(views) - 1, min(max_views, len(views))).round().astype(int)
    )
    obj = [obj_all[views[k][1]].astype(np.float32) for k in pick]
    img = [views[k][2].astype(np.float32) for k in pick]
    # k3 fest: mit wenig Neigung des Bretts zieht k3 sonst die Brennweite weg
    rms, K, dist, _, _ = cv2.calibrateCamera(
        obj, img, scan_["size"], None, None, flags=cv2.CALIB_FIX_K3
    )
    return {"K": K, "dist": dist.reshape(-1)[:5], "rms": float(rms), "views": len(pick)}


def extrinsics(
    sa: dict,
    sv: dict,
    offset: float,
    ia: dict,
    iv: dict,
    charuco: cv2.aruco.CharucoBoard,
) -> dict:
    """Linse und Lage der Kamera V zu A aus Bildern, in denen beide das Brett gleichzeitig sehen.

    Die Lage des Bretts kommt pro Bild aus A (solvePnP). Alle Ecken zusammen ergeben eine Punktwolke im System
    von A, die den ganzen Raum fuellt; an ihr werden Linse (Start bei der Schaetzung aus V allein) und Lage von
    V gemeinsam angepasst. Das bestimmt die Brennweite von V viel besser als die flachen Bretter allein."""
    obj_all = charuco.getChessboardCorners()
    tv = sv["t"]
    bv = {i: (ids, c) for i, ids, c in sv["boards"]}
    tol = 0.6 / max(sv["fps"], 1)
    pts3, pts2, pairs = [], [], 0
    for i, ids_a, c_a in sa["boards"]:
        target = sa["t"][i] + offset
        j = int(np.argmin(np.abs(tv - target)))
        if abs(tv[j] - target) > tol or j not in bv:
            continue
        ids_v, c_v = bv[j]
        common, _ka, kv = np.intersect1d(ids_a, ids_v, return_indices=True)
        if len(common) < 6 or len(ids_a) < 8:
            continue
        ok, rv, tvec = cv2.solvePnP(obj_all[ids_a], c_a, ia["K"], ia["dist"])
        if not ok:
            continue
        Ra = cv2.Rodrigues(rv)[0]
        pts3.append(obj_all[common] @ Ra.T + tvec.reshape(3))
        pts2.append(c_v[kv])
        pairs += 1
    if pairs < 5:
        raise SystemExit(
            f"nur {pairs} Bilder, in denen A und die andere Kamera das Brett gleichzeitig sehen (mindestens 5)"
        )
    P3 = np.concatenate(pts3).astype(np.float32)
    P2 = np.concatenate(pts2).astype(np.float32)
    flags = cv2.CALIB_USE_INTRINSIC_GUESS | cv2.CALIB_FIX_K3
    rms, K, dist, rvs, tvs = cv2.calibrateCamera(
        [P3], [P2], sv["size"], iv["K"].copy(), iv["dist"].copy(), flags=flags
    )
    iv.update(K=K, dist=dist.reshape(-1)[:5])
    return {
        "R": cv2.Rodrigues(rvs[0])[0],
        "T": tvs[0].reshape(3),
        "rms": float(rms),
        "pairs": pairs,
    }


# MARK: Bildpunkte


def normalize(px: np.ndarray, K: np.ndarray, dist: np.ndarray) -> np.ndarray:
    """(N, 33, 3) Pixel mit Sichtbarkeit -> normiert und entzerrt, Sichtbarkeit 0 wo nichts ist."""
    out = np.zeros_like(px)
    pts = px[..., :2].reshape(-1, 1, 2).astype(np.float64)
    out[..., :2] = cv2.undistortPoints(pts, K, dist).reshape(px.shape[:-1] + (2,))
    out[..., 2] = np.where(px[..., 2] >= VIS_MIN, px[..., 2], 0)
    return out


def resample(
    t_src: np.ndarray, kp: np.ndarray, t_dst: np.ndarray, max_gap: float = 0.05
) -> np.ndarray:
    """Punkte (N, 33, 3) linear auf andere Zeiten; ohne Nachbarn innerhalb von max_gap Sichtbarkeit 0."""
    j = np.clip(np.searchsorted(t_src, t_dst), 1, len(t_src) - 1)
    t0, t1 = t_src[j - 1], t_src[j]
    w = np.clip((t_dst - t0) / np.maximum(t1 - t0, 1e-9), 0, 1)[:, None, None]
    out = (1 - w) * kp[j - 1] + w * kp[j]
    vis = np.minimum(kp[j - 1, :, 2], kp[j, :, 2])
    ok = (t1 - t0 <= max_gap * 2) & (t_dst >= t_src[0]) & (t_dst <= t_src[-1])
    out[..., 2] = np.where(ok[:, None], vis, 0)
    return out


def sampson(na: np.ndarray, nv: np.ndarray, R: np.ndarray, T: np.ndarray) -> float:
    """Mittlerer Sampson-Abstand (normiert) aller Punkte, die beide sehen."""
    tx = np.array([[0, -T[2], T[1]], [T[2], 0, -T[0]], [-T[1], T[0], 0]])
    E = tx @ R
    ok = (na[..., 2] > 0) & (nv[..., 2] > 0)
    if ok.sum() < 50:
        return np.inf
    a = np.concatenate([na[ok][:, :2], np.ones((ok.sum(), 1))], 1)
    b = np.concatenate([nv[ok][:, :2], np.ones((ok.sum(), 1))], 1)
    Ea, Etb = a @ E.T, b @ E
    num = np.einsum("ij,ij->i", b, Ea) ** 2
    den = Ea[:, 0] ** 2 + Ea[:, 1] ** 2 + Etb[:, 0] ** 2 + Etb[:, 1] ** 2
    return float(np.median(np.sqrt(num / np.maximum(den, 1e-12))))


def refine_offset(
    t_a: np.ndarray,
    na: np.ndarray,
    t_v: np.ndarray,
    nv: np.ndarray,
    R,
    T,
    start: float,
    span: float = 0.15,
) -> tuple[float, float]:
    """Versatz um start herum, bei dem die Punkte am besten zur Epipolargeometrie passen."""
    best = (start, sampson(na, resample(t_v, nv, t_a + start), R, T))
    for o in np.arange(start - span, start + span + 1e-9, 0.002):
        s = sampson(na, resample(t_v, nv, t_a + o), R, T)
        if s < best[1]:
            best = (float(o), s)
    return best


# MARK: Ablauf


def main() -> None:
    from splattwin.paths import ensure_pose_model

    ap = argparse.ArgumentParser()
    ap.add_argument("ordner", type=Path, nargs="?")
    ap.add_argument(
        "--feld",
        type=float,
        help="Seitenlaenge eines Feldes des Bretts in Metern (nachmessen)",
    )
    ap.add_argument("--brett", default="7x5", help="Felder des Bretts, Breite x Hoehe")
    ap.add_argument(
        "--brett-bild", type=Path, help="nur ein Bild des Bretts zum Anzeigen schreiben"
    )
    ap.add_argument(
        "--versatz", help="Versatz B,C in s statt Klatscher, z. B. 0.40,-1.25"
    )
    ap.add_argument(
        "--ton-sekunden",
        type=float,
        default=60,
        help="so weit vom Anfang den Klatscher suchen",
    )
    ap.add_argument(
        "--brett-schritt",
        type=int,
        default=1,
        help="Brett nur in jedem n-ten Bild suchen",
    )
    a = ap.parse_args()
    squares = tuple(int(x) for x in a.brett.lower().split("x"))
    if a.brett_bild:
        sx, sy = squares
        img = board(squares, 1.0).generateImage((sx * 200, sy * 200), marginSize=60)
        cv2.imwrite(str(a.brett_bild), img)
        print(
            f"{a.brett_bild}: Brett {a.brett}, im Vollbild zeigen, dann ein Feld nachmessen (--feld)"
        )
        return
    if not a.ordner or not a.feld:
        ap.error("ordner und --feld sind noetig")
    charuco = board(squares, a.feld)
    videos = {c: find_video(a.ordner, c) for c in CAMS}

    # Zeitabgleich grob ueber den Ton
    offsets = {"a": 0.0}
    sync = {}
    if a.versatz:
        ob, oc = (float(x) for x in a.versatz.split(","))
        offsets.update(b=ob, c=oc)
        sync = {"art": "von Hand"}
    else:
        rate = 8000
        ref = audio(videos["a"], a.ton_sekunden, rate)
        if ref is None:
            raise SystemExit("A hat keinen Ton: Versatz mit --versatz angeben")
        for c in ("b", "c"):
            x = audio(videos[c], a.ton_sekunden, rate)
            if x is None:
                raise SystemExit(
                    f"{c.upper()} hat keinen Ton: Versatz mit --versatz angeben"
                )
            o, peak = audio_offset(ref, x, rate, max_s=a.ton_sekunden * 0.8)
            offsets[c] = o
            sync[c] = {"ton_s": o, "deutlichkeit": peak}
            hint = "" if peak > 1.5 else "  (unsicher: lauter und einmal klatschen)"
            print(f"Ton: {c.upper()} liegt {o:+.3f} s gegenueber A{hint}")

    pose_model = ensure_pose_model()
    scans = {}
    for c in CAMS:
        print(f"Video {c.upper()}: {videos[c].name}", flush=True)
        scans[c] = scan(videos[c], charuco, pose_model, a.brett_schritt, world=c == "a")

    intr = {c: intrinsics(scans[c], charuco) for c in CAMS}
    for c in CAMS:
        print(
            f"Linse {c.upper()}: f = {intr[c]['K'][0, 0]:.0f} px, Rest {intr[c]['rms']:.2f} px ({intr[c]['views']} Bilder)"
        )
    ext = {"a": {"R": np.eye(3), "T": np.zeros(3), "rms": 0.0, "pairs": 0}}
    for c in ("b", "c"):
        ext[c] = extrinsics(
            scans["a"], scans[c], offsets[c], intr["a"], intr[c], charuco
        )
        e = ext[c]
        ang = np.degrees(np.arccos(np.clip((np.trace(e["R"]) - 1) / 2, -1, 1)))
        print(
            f"Lage {c.upper()}: {np.linalg.norm(e['T']):.2f} m von A, {ang:.0f}° gedreht, "
            f"f = {intr[c]['K'][0, 0]:.0f} px, Rest {e['rms']:.2f} px ({e['pairs']} Bildpaare)"
        )

    t_a = scans["a"]["t"]
    norm = {c: normalize(scans[c]["px"], intr[c]["K"], intr[c]["dist"]) for c in CAMS}
    # Zeitabgleich fein ueber die Punkte der Person
    for c in ("b", "c"):
        o, s = refine_offset(
            t_a, norm["a"], scans[c]["t"], norm[c], ext[c]["R"], ext[c]["T"], offsets[c]
        )
        if np.isfinite(s):
            print(
                f"Fein: {c.upper()} {o:+.3f} s (Ton {offsets[c]:+.3f} s), Epipolarabstand {s * 1000:.1f} ‰"
            )
            sync.setdefault(c, {})["fein_s"] = o
            sync[c]["epipolar"] = s
            offsets[c] = o
        else:
            print(
                f"Fein: {c.upper()} zu wenige gemeinsame Punkte, bleibt bei {offsets[c]:+.3f} s"
            )

    kp = np.stack(
        [norm["a"]]
        + [resample(scans[c]["t"], norm[c], t_a + offsets[c]) for c in ("b", "c")]
    )
    pxs = np.stack(
        [scans["a"]["px"]]
        + [
            resample(scans[c]["t"], scans[c]["px"], t_a + offsets[c])
            for c in ("b", "c")
        ]
    )
    board_t = np.array([t_a[i] for i, _, _ in scans["a"]["boards"]])
    out = a.ordner / "punkte.npz"
    np.savez_compressed(
        out,
        t=t_a,
        kp=kp,
        px=pxs,
        world=scans["a"]["world"],
        K=np.stack([intr[c]["K"] for c in CAMS]),
        dist=np.stack([intr[c]["dist"] for c in CAMS]),
        R=np.stack([ext[c]["R"] for c in CAMS]),
        T=np.stack([ext[c]["T"] for c in CAMS]),
        size=np.array([scans[c]["size"] for c in CAMS]),
        scale=np.array([scans[c]["scale"] for c in CAMS]),
        offset=np.array([offsets[c] for c in CAMS]),
        mp_ms=np.array([scans[c]["mp_ms"] for c in CAMS]),
        board_t=board_t,
        fps=scans["a"]["fps"],
    )
    meta = {
        "videos": {c: videos[c].name for c in CAMS},
        "brett": {"felder": a.brett, "feld_m": a.feld},
        "zeitabgleich": sync,
        "versatz_s": offsets,
        "linsen_rest_px": {c: intr[c]["rms"] for c in CAMS},
        "lage_rest_px": {c: ext[c]["rms"] for c in ("b", "c")},
        "mediapipe_ms": {c: scans[c]["mp_ms"] for c in CAMS},
        "bilder": len(t_a),
        "fps_a": scans["a"]["fps"],
    }
    (a.ordner / "vorbereitung.json").write_text(
        json.dumps(meta, indent=2, ensure_ascii=False)
    )
    found = (kp[..., 2] > 0).sum(-1) >= 8
    print(
        f"{out}: {len(t_a)} Bilder, Person in A/B/C: {found.mean(1).round(2).tolist()}"
    )


if __name__ == "__main__":
    main()
