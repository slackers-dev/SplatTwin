"""Einen Track als Livebilder an die Buehne schicken, im Takt seiner Bildrate, als kaeme er aus der Mac-App.

Aus den SMPL-Gelenken werden die Punkte von MediaPipe Pose, die der Avatar braucht (io/live_frame: BODY),
in den Achsen des Avatars und relativ zur Mitte der Huefte (docs/konventionen.md). Was dabei verloren
geht: Die Punkte tragen keine Drehung um die eigene Achse (Unterarm), und SMPL hat keine Finger.
"""

import asyncio
import json
import time

import numpy as np

from splattwin.geometry.quaternion import quaternion_from_rotation
from splattwin.io.live_frame import LiveFrame, encode_frame

from .track import JOINTS, Track, forward

# Punkt von MediaPipe Pose -> Gelenk von SMPL (Fussspitze = Gelenk «foot» am Fussballen)
POINTS = {
    11: "left_shoulder", 12: "right_shoulder", 13: "left_elbow", 14: "right_elbow", 15: "left_wrist",
    16: "right_wrist", 23: "left_hip", 24: "right_hip", 25: "left_knee", 26: "right_knee",
    27: "left_ankle", 28: "right_ankle", 31: "left_foot", 32: "right_foot",
}  # fmt: skip
# Nase und Ohren hat SMPL nicht: feste Abstaende vom Kopfgelenk in den Achsen des Kopfes (Meter)
HEAD = {0: (0.0, 0.08, 0.10), 7: (0.075, 0.07, 0.0), 8: (-0.075, 0.07, 0.0)}
# Kamera -> Avatar: [x, -y, -z]
TO_AVATAR = np.diag([1.0, -1.0, -1.0])
STANDING = 90  # so viel Prozent der Zeit ist die Huefte tiefer als beim aufrechten Stehen


def upright(spine: np.ndarray) -> np.ndarray:
    """Drehung, die die mittlere Richtung Becken -> Hals senkrecht stellt. Gleicht eine geneigte Kamera
    aus: Mit einer Kamera kennt EasyMocap den Boden nicht."""
    up = np.median(spine, axis=0)
    up /= np.linalg.norm(up)
    axis = np.cross(up, [0.0, 1.0, 0.0])
    s, c = np.linalg.norm(axis), up[1]
    if s < 1e-9:
        return np.eye(3)
    x, y, z = axis / s
    K = np.array([[0, -z, y], [z, 0, -x], [-y, x, 0]])
    return np.eye(3) + s * K + (1 - c) * (K @ K)


def live_frames(track: Track, move: bool = True, level: bool = True) -> list[LiveFrame]:
    """Ein Livebild pro Bild des Tracks. move: Bewegung im Raum, level: geneigte Kamera ausgleichen."""
    joints, world = forward(track)
    index = {name: i for i, name in enumerate(JOINTS)}
    turn = TO_AVATAR
    if level:
        spine = (joints[:, index["neck"]] - joints[:, index["pelvis"]]) @ TO_AVATAR.T
        turn = upright(spine) @ TO_AVATAR
    joints = joints @ turn.T
    head = turn @ world[:, index["head"]]  # Drehung des Kopfes in den Achsen des Avatars
    hip = (joints[:, index["left_hip"]] + joints[:, index["right_hip"]]) / 2
    height = hip[:, 1] - np.percentile(hip[:, 1], STANDING)
    floor = hip[:, [0, 2]] - np.median(hip[:, [0, 2]], axis=0)

    frames = []
    for n in range(len(track)):
        pts: list[tuple[float, ...] | None] = [None] * 33
        for point, name in POINTS.items():
            pts[point] = tuple(joints[n, index[name]] - hip[n])
        for point, offset in HEAD.items():
            pts[point] = tuple(joints[n, index["head"]] + head[n] @ offset - hip[n])
        w, x, y, z = quaternion_from_rotation(head[n])
        frames.append(
            LiveFrame(
                t=n * 1000 / track.fps,
                pts=pts,
                pos=(float(floor[n, 0]), float(floor[n, 1])) if move else (0.0, 0.0),
                height=float(height[n]),
                face_q=(x, y, z, w),
            )
        )
    return frames


async def send(frames: list[LiveFrame], url: str, meta: dict, loop: bool = False) -> None:
    """Schickt die Bilder im Takt ihrer Zeitmarken an /ws/send. meta: Name und Lauf (contracts/stage-meta)."""
    import websockets

    async with websockets.connect(url) as ws:

        async def drain() -> None:
            # Der Server meldet jede Sekunde die Zahl der Zuschauer. Ungelesen staut sich das, bis die
            # Verbindung nach rund 90 s abbricht.
            async for _ in ws:
                pass

        reader = asyncio.create_task(drain())
        await ws.send(json.dumps(meta))
        length = frames[-1].t + (frames[1].t - frames[0].t if len(frames) > 1 else 0)
        start, lap = time.monotonic(), 0
        try:
            while True:
                for f in frames:
                    due = start + (lap * length + f.t) / 1000
                    await asyncio.sleep(max(0.0, due - time.monotonic()))
                    # fortlaufende Zeit auch ueber Wiederholungen: die Buehne blendet nach t ueber
                    await ws.send(encode_frame(LiveFrame(**{**f.__dict__, "t": lap * length + f.t})))
                lap += 1
                if not loop:
                    break
        finally:
            reader.cancel()
