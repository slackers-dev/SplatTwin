"""MediaPipe-Punkte eines Videos fuer den Vergleich mit GVHMR (scripts/pod-do/gvhmr_lift_sim.py).

Wie das Live-Tracking: Pose Landmarker heavy im VIDEO-Modus, Bild fuer Bild. Speichert pro Bild die 33
Bildpunkte (Pixel, dazu visibility) und die 33 Weltpunkte (Meter, Ursprung Mitte der Huefte).

  uv run python scripts/gvhmr-stream/mediapipe_punkte.py data/exavatar/beni/video.mp4 \\
      data/gvhmr/beni/mediapipe.npz
"""

from __future__ import annotations

import argparse
from pathlib import Path

import cv2
import mediapipe as mp
import numpy as np
from splattwin.paths import ensure_pose_model


def main() -> None:
    p = argparse.ArgumentParser()
    p.add_argument("video")
    p.add_argument("out", type=Path)
    args = p.parse_args()

    cap = cv2.VideoCapture(args.video)
    fps = cap.get(cv2.CAP_PROP_FPS) or 30
    w = int(cap.get(cv2.CAP_PROP_FRAME_WIDTH))
    h = int(cap.get(cv2.CAP_PROP_FRAME_HEIGHT))
    opts = mp.tasks.vision.PoseLandmarkerOptions(
        base_options=mp.tasks.BaseOptions(model_asset_path=str(ensure_pose_model())),
        running_mode=mp.tasks.vision.RunningMode.VIDEO,
    )
    image, world, found = [], [], []
    with mp.tasks.vision.PoseLandmarker.create_from_options(opts) as lm:
        i = 0
        while True:
            ok, img = cap.read()
            if not ok:
                break
            rgb = cv2.cvtColor(img, cv2.COLOR_BGR2RGB)
            res = lm.detect_for_video(
                mp.Image(image_format=mp.ImageFormat.SRGB, data=rgb),
                int(i * 1000 / fps),
            )
            if res.pose_landmarks:
                image.append(
                    [[q.x * w, q.y * h, q.visibility] for q in res.pose_landmarks[0]]
                )
                world.append([[q.x, q.y, q.z] for q in res.pose_world_landmarks[0]])
                found.append(True)
            else:
                image.append(np.zeros((33, 3)))
                world.append(np.zeros((33, 3)))
                found.append(False)
            i += 1
    args.out.parent.mkdir(parents=True, exist_ok=True)
    np.savez_compressed(
        args.out,
        image=np.array(image, np.float32),
        world=np.array(world, np.float32),
        found=np.array(found),
        size=np.array([w, h]),
        fps=fps,
    )
    print(f"{args.out}: {i} Bilder, Person in {int(np.sum(found))}")


if __name__ == "__main__":
    main()
