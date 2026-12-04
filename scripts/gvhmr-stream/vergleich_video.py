"""Vergleichsvideo MediaPipe (gruen) gegen GVHMR (pink) auf dem Kamerabild (Entscheidung 0017).

Spielt ein Video in Echtzeit ueber den GVHMR-Server (wie scripts/gvhmr-stream/client.py) und zeichnet
danach zwei Ansichten nebeneinander:
  links:  beide fuer dasselbe Bild (Unterschied in der Qualitaet)
  rechts: wie live, GVHMR kommt <delay> Bilder spaeter als MediaPipe (Unterschied im Gefuehl)

  uv run python scripts/gvhmr-stream/vergleich_video.py data/exavatar/beni/video.mp4 \\
      data/gvhmr/vergleich/beni.mp4 --seconds 30

Vorher Server und Tunnel (scripts/pod-do/README.md, Abschnitt GVHMR live).
"""

from __future__ import annotations

import argparse
import asyncio
import json
import shutil
import struct
import subprocess
import time
from pathlib import Path

import cv2
import mediapipe as mp
import numpy as np
import websockets
from client import crop, gvhmr_box
from splattwin.paths import ensure_pose_model

BODY = [0, 7, 8, 11, 12, 13, 14, 15, 16, 23, 24, 25, 26, 27, 28, 31, 32]
BONES = [
    (3, 4), (3, 5), (5, 7), (4, 6), (6, 8), (3, 9), (4, 10), (9, 10),
    (9, 11), (11, 13), (10, 12), (12, 14), (13, 15), (14, 16), (0, 1), (0, 2),
]  # fmt: skip
GREEN, PINK = (90, 220, 60), (180, 60, 255)  # BGR


def parse_args() -> argparse.Namespace:
    p = argparse.ArgumentParser()
    p.add_argument("video")
    p.add_argument("out", type=Path)
    p.add_argument("--url", default="ws://127.0.0.1:8765")
    p.add_argument("--delay", type=int, default=10)
    p.add_argument("--seconds", type=float, default=30)
    return p.parse_args()


async def stream(args) -> tuple[dict, dict, float, int, int]:
    """MediaPipe-Bildpunkte und GVHMR-Bildpunkte pro Bild (Index), live ueber den Server."""
    cap = cv2.VideoCapture(args.video)
    fps = cap.get(cv2.CAP_PROP_FPS) or 30
    w, h = (
        int(cap.get(cv2.CAP_PROP_FRAME_WIDTH)),
        int(cap.get(cv2.CAP_PROP_FRAME_HEIGHT)),
    )
    n_max = int(args.seconds * fps)
    opts = mp.tasks.vision.PoseLandmarkerOptions(
        base_options=mp.tasks.BaseOptions(model_asset_path=str(ensure_pose_model())),
        running_mode=mp.tasks.vision.RunningMode.VIDEO,
    )
    mp_pts: dict[int, np.ndarray] = {}
    gv_pts: dict[int, np.ndarray] = {}
    async with websockets.connect(
        f"{args.url}/?delay={args.delay}", max_size=2**22
    ) as ws:
        print("Server:", await ws.recv(), flush=True)

        async def rx() -> None:
            async for m in ws:
                r = json.loads(m)
                if r.get("type") == "pose" and "img" in r:
                    gv_pts[int(r["t"])] = np.array(r["img"]) * [w, h]

        task = asyncio.create_task(rx())
        start = time.perf_counter()
        with mp.tasks.vision.PoseLandmarker.create_from_options(opts) as lm:
            for i in range(n_max):
                ok, img = cap.read()
                if not ok:
                    break
                res = lm.detect_for_video(
                    mp.Image(
                        image_format=mp.ImageFormat.SRGB,
                        data=cv2.cvtColor(img, cv2.COLOR_BGR2RGB),
                    ),
                    int(i * 1000 / fps),
                )
                if res.pose_landmarks:
                    lms = res.pose_landmarks[0]
                    mp_pts[i] = np.array(
                        [[lms[j].x * w, lms[j].y * h, lms[j].visibility] for j in BODY]
                    )
                    vis = np.array(
                        [[q.x * w, q.y * h] for q in lms if q.visibility > 0.3]
                    )
                    if len(vis) >= 4:
                        box = gvhmr_box(vis, w, h)
                        jpeg = cv2.imencode(
                            ".jpg", crop(img, box), [cv2.IMWRITE_JPEG_QUALITY, 90]
                        )[1].tobytes()
                        hdr = json.dumps(
                            {"t": i, "box": box, "f": None, "size": [w, h]}
                        ).encode()
                        await ws.send(struct.pack("<I", len(hdr)) + hdr + jpeg)
                if i % 150 == 0:
                    print(f"Bild {i}/{n_max}, Antworten {len(gv_pts)}", flush=True)
                wait = start + (i + 1) / fps - time.perf_counter()
                await asyncio.sleep(max(wait, 0))
        await asyncio.sleep(2)
        task.cancel()
    return mp_pts, gv_pts, fps, w, h


def draw(img: np.ndarray, pts: np.ndarray | None, color, width: int) -> None:
    if pts is None:
        return
    vis = pts[:, 2] > 0.4 if pts.shape[1] > 2 else np.ones(len(pts), bool)
    for a, b in BONES:
        if vis[a] and vis[b]:
            cv2.line(
                img,
                tuple(pts[a, :2].astype(int)),
                tuple(pts[b, :2].astype(int)),
                color,
                width,
                cv2.LINE_AA,
            )
    for k, q in enumerate(pts):
        if vis[k]:
            cv2.circle(img, tuple(q[:2].astype(int)), width + 3, color, -1, cv2.LINE_AA)


def label(img: np.ndarray, text: str, y: int, color=(255, 255, 255)) -> None:
    cv2.putText(
        img, text, (30, y), cv2.FONT_HERSHEY_SIMPLEX, 1.6, (0, 0, 0), 9, cv2.LINE_AA
    )
    cv2.putText(
        img, text, (30, y), cv2.FONT_HERSHEY_SIMPLEX, 1.6, color, 3, cv2.LINE_AA
    )


def render(args, mp_pts, gv_pts, fps, w, h) -> None:
    args.out.parent.mkdir(parents=True, exist_ok=True)
    raw = args.out.with_suffix(".raw.mp4")
    scale = 0.5
    size = (int(w * scale) * 2, int(h * scale))
    writer = cv2.VideoWriter(str(raw), cv2.VideoWriter_fourcc(*"mp4v"), fps, size)
    cap = cv2.VideoCapture(args.video)
    d = args.delay
    for i in range(max(mp_pts.keys() | gv_pts.keys(), default=0) + 1):
        ok, img = cap.read()
        if not ok:
            break
        left, right = img.copy(), img.copy()
        draw(left, mp_pts.get(i), GREEN, 7)
        draw(left, gv_pts.get(i), PINK, 7)
        draw(right, mp_pts.get(i), GREEN, 7)
        draw(
            right, gv_pts.get(i - d), PINK, 7
        )  # live: Koerper von Bild i-d kommt jetzt an
        label(left, "gleiches Bild", 70)
        label(right, f"wie live: GVHMR {d} Bilder spaeter", 70)
        for im in (left, right):
            label(im, "MediaPipe", h - 110, GREEN)
            label(im, "GVHMR", h - 50, PINK)
        writer.write(
            np.hstack(
                [
                    cv2.resize(left, None, fx=scale, fy=scale),
                    cv2.resize(right, None, fx=scale, fy=scale),
                ]
            )
        )
    writer.release()
    if shutil.which("ffmpeg"):  # H.264, damit QuickTime es abspielt
        subprocess.run(
            ["ffmpeg", "-y", "-loglevel", "error", "-i", str(raw), "-c:v", "libx264", "-pix_fmt", "yuv420p",
             "-crf", "23", str(args.out)],
            check=True,
        )  # fmt: skip
        raw.unlink()
    else:
        raw.rename(args.out)
    print(
        f"{args.out}: {len(mp_pts)} Bilder mit MediaPipe, {len(gv_pts)} mit GVHMR",
        flush=True,
    )


def main() -> None:
    args = parse_args()
    mp_pts, gv_pts, fps, w, h = asyncio.run(stream(args))
    render(args, mp_pts, gv_pts, fps, w, h)


if __name__ == "__main__":
    main()
