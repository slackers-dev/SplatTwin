"""Test-Client fuer den GVHMR-Server (Entscheidung 0017): spielt ein Video ab wie eine Kamera.

Pro Bild wie spaeter die Mac-App: MediaPipe findet die Person, daraus die Box wie bei GVHMR (Seiten
192:256, mal 1.2), Ausschnitt 256 x 256 als JPEG an den Server. Misst Bilder pro Sekunde, Verzoegerung
(Senden bis Antwort fuer dasselbe Bild) und Rechenzeit des Servers. Mit --ref vergleicht er die
SMPL-X-Posen mit der Simulation (data/gvhmr/<name>/posen_d<D>.npz), Bild fuer Bild.

  uv run python scripts/gvhmr-stream/client.py data/exavatar/beni/video.mp4 \\
      --ref data/gvhmr/beni/posen_d10.npz --out data/gvhmr/stream-beni

Vorher: Server auf dem Pod und Tunnel (scripts/pod-do/README.md, Abschnitt GVHMR live).
"""

from __future__ import annotations

import argparse
import asyncio
import json
import struct
import time
from pathlib import Path

import cv2
import mediapipe as mp
import numpy as np
import websockets
from splattwin.paths import ensure_pose_model


def parse_args() -> argparse.Namespace:
    p = argparse.ArgumentParser()
    p.add_argument("video")
    p.add_argument("--url", default="ws://127.0.0.1:8765")
    p.add_argument("--delay", type=int, default=10)
    p.add_argument("--fps", type=float, default=0, help="0 = wie das Video")
    p.add_argument(
        "--seconds", type=float, default=0, help="nur so viele Sekunden, 0 = alles"
    )
    p.add_argument(
        "--f",
        type=float,
        default=None,
        help="Brennweite in px, leer = wie GVHMR schaetzen",
    )
    p.add_argument(
        "--ref", type=Path, help="posen_d<D>.npz aus der Simulation zum Vergleich"
    )
    p.add_argument("--out", type=Path, required=True)
    return p.parse_args()


def gvhmr_box(pts: np.ndarray, w: int, h: int) -> list[float]:
    """Box wie get_bbx_xys von GVHMR aus Bildpunkten (px). Oben etwas Platz fuer den Scheitel."""
    x0, y0 = pts.min(0)
    x1, y1 = pts.max(0)
    y0 -= 0.08 * (y1 - y0)  # MediaPipe hat keinen Scheitel, YOLO-Boxen schon
    bw, bh = x1 - x0, y1 - y0
    ratio = 192 / 256
    if bw > ratio * bh:
        bh = bw / ratio
    else:
        bw = bh * ratio
    return [float((x0 + x1) / 2), float((y0 + y1) / 2), float(max(bw, bh) * 1.2)]


def crop(img: np.ndarray, box: list[float], size: int = 256) -> np.ndarray:
    """Quadrat um die Box auf size x size, ausserhalb des Bildes schwarz."""
    cx, cy, s = box
    a = size / s
    m = np.array([[a, 0, size / 2 - a * cx], [0, a, size / 2 - a * cy]], np.float32)
    return cv2.warpAffine(
        img, m, (size, size), flags=cv2.INTER_AREA, borderValue=(0, 0, 0)
    )


def rot_deg(a: np.ndarray, b: np.ndarray) -> np.ndarray:
    """Winkel zwischen Drehungen in Achse-Winkel (..., 3), in Grad."""

    def mat(v):
        v = v.reshape(-1, 3)
        out = []
        for x in v:
            out.append(cv2.Rodrigues(x.astype(np.float64))[0])
        return np.stack(out)

    ra, rb = mat(a), mat(b)
    tr = np.einsum("nij,nij->n", ra, rb)  # Spur von ra^T rb
    return np.degrees(np.arccos(np.clip((tr - 1) / 2, -1, 1))).reshape(a.shape[:-1])


async def run(args: argparse.Namespace) -> None:
    cap = cv2.VideoCapture(args.video)
    vfps = cap.get(cv2.CAP_PROP_FPS) or 30
    fps = args.fps or vfps
    w, h = (
        int(cap.get(cv2.CAP_PROP_FRAME_WIDTH)),
        int(cap.get(cv2.CAP_PROP_FRAME_HEIGHT)),
    )
    n_max = int(args.seconds * vfps) if args.seconds else 10**9
    opts = mp.tasks.vision.PoseLandmarkerOptions(
        base_options=mp.tasks.BaseOptions(model_asset_path=str(ensure_pose_model())),
        running_mode=mp.tasks.vision.RunningMode.VIDEO,
    )
    sent: dict[float, float] = {}  # t -> Sendezeit
    poses: dict[float, dict] = {}
    latency, server_ms, mp_ms = [], [], []
    frame_of: dict[float, int] = {}
    parts: dict[str, list[float]] = {}

    async with websockets.connect(
        f"{args.url}/?delay={args.delay}", max_size=2**22
    ) as ws:
        hello = json.loads(await ws.recv())
        print("Server:", hello, flush=True)

        async def receive() -> None:
            async for msg in ws:
                r = json.loads(msg)
                if r.get("type") == "pose":
                    latency.append(1000 * (time.perf_counter() - sent[r["t"]]))
                    server_ms.append(r["ms"])
                    for k, v in r.get("parts", {}).items():
                        parts.setdefault(k, []).append(v)
                    poses[r["t"]] = r
                elif r.get("state") == "error":
                    print("Fehler vom Server:", r.get("message"), flush=True)

        rx = asyncio.create_task(receive())
        start = time.perf_counter()
        with mp.tasks.vision.PoseLandmarker.create_from_options(opts) as lm:
            i = 0
            while i < n_max:
                ok, img = cap.read()
                if not ok:
                    break
                t = round(i * 1000 / vfps, 3)
                t0 = time.perf_counter()
                rgb = cv2.cvtColor(img, cv2.COLOR_BGR2RGB)
                res = lm.detect_for_video(
                    mp.Image(image_format=mp.ImageFormat.SRGB, data=rgb), int(t)
                )
                mp_ms.append(1000 * (time.perf_counter() - t0))
                if res.pose_landmarks:
                    pts = np.array(
                        [
                            [p.x * w, p.y * h]
                            for p in res.pose_landmarks[0]
                            if p.visibility > 0.3
                        ]
                    )
                    if len(pts) >= 4:
                        box = gvhmr_box(pts, w, h)
                        jpeg = cv2.imencode(
                            ".jpg", crop(img, box), [cv2.IMWRITE_JPEG_QUALITY, 90]
                        )[1].tobytes()
                        hdr = json.dumps(
                            {"t": t, "box": box, "f": args.f, "size": [w, h]}
                        ).encode()
                        sent[t] = time.perf_counter()
                        frame_of[t] = i
                        await ws.send(struct.pack("<I", len(hdr)) + hdr + jpeg)
                i += 1
                if i % 150 == 0:
                    print(f"Bild {i}, Antworten {len(poses)}", flush=True)
                # im Takt der Kamera, nicht schneller
                wait = start + i / fps - time.perf_counter()
                if wait > 0:
                    await asyncio.sleep(wait)
                else:
                    await asyncio.sleep(0)
        await asyncio.sleep(2)  # letzte Antworten abwarten
        rx.cancel()
        elapsed = time.perf_counter() - start

    args.out.mkdir(parents=True, exist_ok=True)
    ts = sorted(poses)
    frames = np.array([frame_of[t] for t in ts])
    body = np.array([poses[t]["smplx"]["body_pose"] for t in ts])
    orient = np.array([poses[t]["smplx"]["global_orient"] for t in ts])
    pts = np.array([poses[t]["pts"] for t in ts])
    np.savez_compressed(
        args.out / "posen_stream.npz",
        frame=frames,
        body_pose=body,
        global_orient=orient,
        pts=pts,
    )
    rep = {
        "video": str(args.video),
        "verzoegerung_bilder": args.delay,
        "gesendet": len(sent),
        "antworten": len(poses),
        "bilder_pro_s_gesendet": len(sent) / elapsed,
        "mediapipe_ms_median": float(np.median(mp_ms)),
        "server_ms_median": float(np.median(server_ms)) if server_ms else None,
        "server_ms_p95": float(np.percentile(server_ms, 95)) if server_ms else None,
        "server_teile_ms_median": {
            k: round(float(np.median(v)), 2) for k, v in parts.items()
        },
        "verzoegerung_ms_median": float(np.median(latency)) if latency else None,
        "verzoegerung_ms_p95": float(np.percentile(latency, 95)) if latency else None,
        "rueckweg_ms_median": float(np.median(latency) - args.delay * 1000 / fps)
        if latency
        else None,
    }
    if args.ref and len(ts):
        ref = np.load(args.ref)
        ok = frames < len(ref["incam_body_pose"])
        fr = frames[ok]
        pose_err = rot_deg(
            body[ok].reshape(-1, 21, 3), ref["incam_body_pose"][fr].reshape(-1, 21, 3)
        )
        orient_err = rot_deg(orient[ok], ref["incam_global_orient"][fr])
        steady = fr >= 90  # Einlaufzeit (3 s) nicht mitzaehlen
        rep["vergleich_mit"] = str(args.ref)
        rep["gelenkwinkel_grad_mittel"] = float(pose_err[steady].mean())
        rep["ausrichtung_grad_mittel"] = float(orient_err[steady].mean())
        rep["ausrichtung_grad_p95"] = float(np.percentile(orient_err[steady], 95))
    (args.out / "stream.json").write_text(json.dumps(rep, indent=2))
    print(json.dumps(rep, indent=2), flush=True)


if __name__ == "__main__":
    asyncio.run(run(parse_args()))
