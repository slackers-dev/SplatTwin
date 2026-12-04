"""Vergleichsvideo mit Robotern: links Roboter mit MediaPipe, Mitte Kamerabild, rechts Roboter mit GVHMR.

Grundlage ist eine Aufnahme aus der App-Logik (GvhmrVergleichAufnahme in app/Kit/Tests): dieselbe
Erkennung fuer Haende, Gesicht und Position, einmal mit dem Koerper von MediaPipe, einmal mit dem von
GVHMR. Die Roboter zeigt web/vergleich.html (Vite-Dev-Server) mit demselben Retargeting wie die Buehne.
GVHMR synchron zum Kamerabild (Verzoegerung herausgerechnet), mit --live so, wie es live ankam.

  cd web && npx vite --port 5199 &
  uv run --with playwright python scripts/gvhmr-stream/roboter_video.py \\
      data/exavatar/beni/video.mp4 data/gvhmr/vergleich/aufnahme.json data/gvhmr/vergleich/roboter.mp4

Braucht Google Chrome (Playwright mit channel=chrome).
"""

from __future__ import annotations

import argparse
import base64
import json
import subprocess
from pathlib import Path

import cv2
import numpy as np
from playwright.sync_api import sync_playwright
from vergleich_video import GREEN, PINK, draw

HEIGHT = 960  # Hoehe des Videos in Pixeln


def main() -> None:
    p = argparse.ArgumentParser()
    p.add_argument("video")
    p.add_argument("aufnahme", type=Path)
    p.add_argument("out", type=Path)
    p.add_argument("--url", default="http://127.0.0.1:5199/vergleich.html")
    p.add_argument(
        "--live",
        action="store_true",
        help="GVHMR mit Verzoegerung wie live statt synchron",
    )
    p.add_argument(
        "--nah", action="store_true", help="Kamera nah am Oberkoerper (fuer die Haende)"
    )
    p.add_argument(
        "--labels",
        nargs=2,
        default=["MediaPipe", "GVHMR"],
        help="Namen links und rechts",
    )
    args = p.parse_args()

    rec = json.loads(args.aufnahme.read_text())
    times = rec["frame_times"]
    if len(rec["mediapipe"]) == len(times):
        # aeltere Aufnahmen hatten nur den Solltakt: Livebild i von MediaPipe ging direkt nach Bild i raus
        times = [f["time"] for f in rec["mediapipe"]]
    cap = cv2.VideoCapture(args.video)
    vw, vh = (
        int(cap.get(cv2.CAP_PROP_FRAME_WIDTH)),
        int(cap.get(cv2.CAP_PROP_FRAME_HEIGHT)),
    )
    w = round(vw * HEIGHT / vh / 2) * 2
    gv_img = sorted(rec["gvhmr_image"], key=lambda g: g["time"])
    gv_by_frame = {g["frame"]: g for g in gv_img}
    tag_frames(rec, gv_img)

    args.out.parent.mkdir(parents=True, exist_ok=True)
    ff = subprocess.Popen(
        ["ffmpeg", "-y", "-loglevel", "error", "-f", "rawvideo", "-pix_fmt", "bgr24", "-s", f"{w * 3}x{HEIGHT}",
         "-r", str(rec["fps"]), "-i", "-", "-c:v", "libx264", "-pix_fmt", "yuv420p", "-crf", "20", str(args.out)],
        stdin=subprocess.PIPE,
    )  # fmt: skip
    with sync_playwright() as pw:
        browser = pw.chromium.launch(
            channel="chrome", args=["--use-angle=metal", "--enable-gpu"]
        )
        page = browser.new_page(viewport={"width": w * 2, "height": HEIGHT})
        page.goto(args.url)
        page.wait_for_function("window.vergleich?.ready", timeout=60000)
        page.evaluate(
            "([a, b, w, h, s, n]) => window.vergleich.load(a, b, w, h, s, n)",
            [rec["mediapipe"], rec["gvhmr"], w, HEIGHT, not args.live, args.nah],
        )
        gi, gv = 0, None
        if args.labels != ["MediaPipe", "GVHMR"]:
            mid_title = "Kamera"
        else:
            mid_title = "Kamera, live" if args.live else "Kamera, GVHMR synchron"
        for i, t in enumerate(times):
            ok, img = cap.read()
            if not ok:
                break
            page.evaluate(f"window.vergleich.render({t}, {i})")
            data = page.evaluate(
                "document.getElementById('scene').toDataURL('image/jpeg', 0.92)"
            )
            robots = cv2.imdecode(
                np.frombuffer(base64.b64decode(data.split(",", 1)[1]), np.uint8),
                cv2.IMREAD_COLOR,
            )
            robots = cv2.resize(robots, (w * 2, HEIGHT))
            # Kamerabild: MediaPipe zu diesem Bild; GVHMR synchron zu diesem Bild oder wie live
            # (letzte bis jetzt angekommene Pose)
            if args.live:
                while gi < len(gv_img) and gv_img[gi]["time"] <= t:
                    gv = gv_img[gi]
                    gi += 1
            else:
                gv = gv_by_frame.get(i, gv)
            mp = rec["mediapipe_image"][i]
            draw(img, np.array(mp) * [vw, vh, 1] if mp else None, GREEN, 7)
            draw(img, np.array(gv["img"]) * [vw, vh] if gv else None, PINK, 7)
            mid = cv2.resize(img, (w, HEIGHT))
            left, right = robots[:, :w].copy(), robots[:, w:].copy()
            for im, text, color in (
                (left, args.labels[0], GREEN),
                (right, args.labels[1], PINK),
            ):
                cv2.putText(
                    im,
                    text,
                    (20, 50),
                    cv2.FONT_HERSHEY_SIMPLEX,
                    1.3,
                    color,
                    3,
                    cv2.LINE_AA,
                )
            label_small(mid, mid_title)
            ff.stdin.write(np.hstack([left, mid, right]).tobytes())
            if i % 150 == 0:
                print(f"Bild {i}/{len(times)}", flush=True)
        browser.close()
    ff.stdin.close()
    ff.wait()
    print(f"{args.out}: {len(times)} Bilder", flush=True)


def tag_frames(rec: dict, gv_img: list[dict]) -> None:
    """Jedem Livebild von GVHMR das Kamerabild zuordnen, aus dem es gerechnet wurde ("frame").

    Die Zeit im Livebild ist die beim Senden. Die Sitzung verarbeitet jede Pose der Reihe nach und schickt
    ihr Livebild gut 20 ms nach dem Eintreffen: also der Reihe nach die aelteste noch freie Pose, die
    hoechstens 100 ms davor ankam. Livebilder ohne solche Pose sind der Rueckfall auf MediaPipe.
    """
    k = 0
    for f in sorted(rec["gvhmr"], key=lambda f: f["time"]):
        while k < len(gv_img) and f["time"] - gv_img[k]["time"] > 0.1:
            k += 1  # Pose ohne Livebild (kein wartendes Bild mehr dazu)
        if k < len(gv_img) and gv_img[k]["time"] <= f["time"]:
            f["frame"] = gv_img[k]["frame"]
            k += 1


def label_small(img: np.ndarray, text: str) -> None:
    cv2.putText(
        img, text, (20, 50), cv2.FONT_HERSHEY_SIMPLEX, 1.1, (0, 0, 0), 7, cv2.LINE_AA
    )
    cv2.putText(
        img,
        text,
        (20, 50),
        cv2.FONT_HERSHEY_SIMPLEX,
        1.1,
        (255, 255, 255),
        2,
        cv2.LINE_AA,
    )


if __name__ == "__main__":
    main()
