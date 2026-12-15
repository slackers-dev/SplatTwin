"""Test-Client fuer den EasyMocap-Server: spielt die synthetische Stereo-Aufnahme (synth.py) im Takt der
Kameras ab, ueber den WebSocket wie die Mac-App. Misst Verzoegerung, Rechenzeit, verlorene Bilder und den
Fehler gegen die Wahrheit. Schreibt auf Wunsch ein Beispiel fuer contracts/examples.

  make easymocap                                                       (Server, eigenes Terminal)
  data/tools/easymocap/.venv/bin/python scripts/easymocap-live/client.py [--seconds 20] [--delay 3]
"""

from __future__ import annotations

import os

for _var in ("OPENBLAS_NUM_THREADS", "OMP_NUM_THREADS", "MKL_NUM_THREADS"):
    os.environ.setdefault(_var, "1")

import argparse
import asyncio
import json
import sys
import time
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
from livefit import Model
from synth import Noise, scene, stats

ROOT = Path(__file__).resolve().parents[2]


async def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--url", default="ws://127.0.0.1:8766")
    ap.add_argument(
        "--easymocap", default=str(ROOT / "data" / "tools" / "easymocap" / "EasyMocap")
    )
    ap.add_argument("--seconds", type=float, default=20)
    ap.add_argument("--fps", type=float, default=30)
    ap.add_argument("--delay", type=int, default=3)
    ap.add_argument(
        "--example",
        help="erste Pose als Beispiel hierhin schreiben (contracts/examples)",
    )
    a = ap.parse_args()
    import websockets

    model = Model(a.easymocap)  # nur fuer die Wahrheit der synthetischen Aufnahme
    s = scene(model, 300, int(a.seconds * a.fps))
    noise = Noise()
    sent: dict[float, float] = {}
    lat, srv, poses, other = [], [], {}, {}
    async with websockets.connect(f"{a.url}/?delay={a.delay}", max_size=2**20) as ws:
        hello = json.loads(await ws.recv())
        print("Server:", hello)

        async def receive() -> None:
            async for text in ws:
                msg = json.loads(text)
                now = time.perf_counter()
                if msg["type"] == "pose":
                    lat.append(1000 * (now - sent[msg["t"]]))
                    srv.append(msg["ms"])
                    poses[msg["t"]] = msg
                    if a.example and len(poses) == 1:
                        Path(a.example).write_text(json.dumps(msg, indent=1) + "\n")
                else:
                    other[msg["state"]] = other.get(msg["state"], 0) + 1
                    if msg["state"] == "error":
                        print("Fehler:", msg.get("message"))

        task = asyncio.create_task(receive())
        t0 = time.perf_counter()
        for k in range(len(s.gt)):
            # im Takt der Kamera senden, wie die App
            await asyncio.sleep(max(0.0, t0 + k / a.fps - time.perf_counter()))
            t = round(k * 1000 / a.fps, 3)
            req = {
                "t": t,
                "views": noise.views(s, k).round(5).tolist(),
                "P": s.P.reshape(2, 12).round(6).tolist(),
            }
            sent[t] = time.perf_counter()
            await ws.send(json.dumps(req))
        await asyncio.sleep(1.0)
        task.cancel()

    n = len(s.gt)
    print(f"{n} Bilder gesendet, {len(poses)} Posen zurück, sonst {other}")
    if not poses:
        return
    lat_, srv_ = np.array(lat), np.array(srv)
    print(
        f"Verzögerung Senden bis Antwort: Median {np.median(lat_):.0f} ms (p95 {np.percentile(lat_, 95):.0f}), "
        f"davon gewollt {a.delay} Bilder = {a.delay * 1000 / a.fps:.0f} ms; Rechenzeit Server {srv_.mean():.1f} ms"
    )
    idx = sorted(round(t * a.fps / 1000) for t in poses)
    est = np.stack([np.asarray(poses[round(i * 1000 / a.fps, 3)]["pts"]) for i in idx])
    print(stats("über Server", est, s.body17(s.gt)[idx]))


if __name__ == "__main__":
    asyncio.run(main())
