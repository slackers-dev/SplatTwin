"""EasyMocap live mit zwei Kameras: Server fuer die Mac-App (Entscheidung 0019, Vertrag contracts/easymocap-stream).

Pro Bild schickt das Tracking die 33 Koerperpunkte von MediaPipe beider Kameras (normiert, B auf die Zeit
von A umgerechnet) und die Projektionsmatrizen aus der Stereo-Kalibrierung der App. Der Server trianguliert,
passt SMPL im gleitenden Fenster an (livefit.py) und schickt den Koerper des Bildes von vor `delay` Bildern
zurueck, als 17 Punkte wie MediaPipe und als SMPL-Parameter. Rechnet auf der CPU, etwa 10 ms pro Bild:
laeuft auf dem Mac neben der App, ohne Pod.

Start (Umgebung einrichten mit scripts/easymocap-live/setup.sh):
  make easymocap
  data/tools/easymocap/.venv/bin/python scripts/easymocap-live/server.py [--port 8766] [--host 127.0.0.1]
"""

from __future__ import annotations

import os

# OpenBLAS (numpy) und torch teilen sich sonst die Kerne: Jede kleine Matrixrechnung wartete dann
# Millisekunden auf andere Straenge (gemessen: 258 ms statt 25 ms pro Bild). Vor dem Import von numpy.
for _var in ("OPENBLAS_NUM_THREADS", "OMP_NUM_THREADS", "MKL_NUM_THREADS"):
    os.environ.setdefault(_var, "1")

import argparse
import asyncio
import json
import sys
import time
import warnings
from collections import deque
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from urllib.parse import parse_qs, urlparse

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
from livefit import LiveFit, Model, mp_to_body25

ROOT = Path(__file__).resolve().parents[2]
# EasyMocap teilt bei leeren Punkten durch 0 und nimmt alte Aufrufe von torch: harmlos, aber laut
warnings.filterwarnings("ignore", module=r"easymocap\.")
DEFAULT_EASYMOCAP = ROOT / "data" / "tools" / "easymocap" / "EasyMocap"


def parse_args() -> argparse.Namespace:
    p = argparse.ArgumentParser()
    p.add_argument(
        "--easymocap",
        default=str(DEFAULT_EASYMOCAP),
        help="Ordner von EasyMocap (setup.sh)",
    )
    p.add_argument(
        "--host",
        default="127.0.0.1",
        help="0.0.0.0, wenn die App auf einem anderen Rechner laeuft",
    )
    p.add_argument("--port", type=int, default=8766)
    p.add_argument(
        "--window", type=int, default=10, help="Bilder im gleitenden Fenster"
    )
    return p.parse_args()


def parse_request(text: str) -> tuple[float, np.ndarray, np.ndarray]:
    """Anfrage (request in easymocap-stream) -> t, kp2d (V, 25, 3), P (V, 3, 4)."""
    msg = json.loads(text)
    for key in ("t", "views", "P"):
        if key not in msg:
            raise ValueError(f"Anfrage ohne {key}")
    views = np.asarray(msg["views"], np.float64)
    P = np.asarray(msg["P"], np.float64)
    if views.ndim != 3 or views.shape[1:] != (33, 3) or not 2 <= len(views) <= 4:
        raise ValueError(f"views: erwartet (2..4, 33, 3), bekommen {views.shape}")
    if P.shape != (len(views), 12):
        raise ValueError(f"P: erwartet ({len(views)}, 12), bekommen {P.shape}")
    if not (np.isfinite(views).all() and np.isfinite(P).all()):
        raise ValueError("Anfrage mit NaN oder unendlich")
    return (
        float(msg["t"]),
        np.stack([mp_to_body25(v) for v in views]),
        P.reshape(-1, 3, 4),
    )


def reply(res: dict, delay: int) -> dict:
    """Ergebnis von LiveFit.push -> Antwort (pose oder status)."""
    if res["state"] != "pose":
        return {
            "type": "status",
            "state": res["state"],
            "t": res["t"],
            "delay": delay,
            "nTri": res["nTri"],
        }
    r = lambda a, n=4: np.round(np.asarray(a, float), n).tolist()
    return {
        "type": "pose",
        "t": res["t"],
        "pts": r(res["pts"]),
        "abs": r(res["abs"]),
        "smpl": {k: r(v, 5) for k, v in res["smpl"].items()},
        "nTri": res["nTri"],
        "err": round(res["err"], 4),
        "ms": round(res["ms"], 2),
        "parts": {k: round(v, 2) for k, v in res["parts"].items()},
    }


async def main() -> None:
    args = parse_args()
    import websockets

    if not Path(args.easymocap, "easymocap").is_dir():
        sys.exit(
            f"EasyMocap fehlt in {args.easymocap}: zuerst scripts/easymocap-live/setup.sh"
        )
    print("Modell laden ...", flush=True)
    t0 = time.perf_counter()
    model = Model(args.easymocap)
    # einmal durchrechnen (erste Aufrufe von torch sind langsam)
    probe = LiveFit(model, window=args.window, delay=0)
    probe.X = np.zeros((1, 75))
    probe.X[0, 5] = 3
    model.solver.solve(probe.X, np.zeros((1, 25, 4)), probe.shapes, None)
    cpu = ThreadPoolExecutor(
        max_workers=1
    )  # ein Strang fuer die Rechnung, alle Verbindungen nacheinander
    loop = asyncio.get_running_loop()
    print(
        f"bereit nach {time.perf_counter() - t0:.1f} s auf ws://{args.host}:{args.port}",
        flush=True,
    )

    async def handle(ws) -> None:
        path = getattr(getattr(ws, "request", None), "path", None) or getattr(
            ws, "path", "/"
        )
        q = parse_qs(urlparse(path).query)
        delay = max(0, min(args.window - 1, int(q.get("delay", ["3"])[0])))
        fit = LiveFit(model, window=args.window, delay=delay)
        peer = ws.remote_address
        print(f"verbunden: {peer}, Verzoegerung {delay} Bilder", flush=True)
        await ws.send(json.dumps({"type": "status", "state": "ready", "delay": delay}))
        pending: deque = deque()
        busy = False
        stats = {"n": 0, "ms": 0.0, "lost": 0}

        async def work() -> None:
            nonlocal busy
            busy = True
            try:
                while pending:
                    # Rueckstau: aelteste Bilder verwerfen (die App wartet nicht ewig auf sie)
                    while len(pending) > 2:
                        pending.popleft()
                    t, kp2d, P = pending.popleft()
                    try:
                        res = await loop.run_in_executor(cpu, fit.push, t, kp2d, P)
                        out = reply(res, delay)
                        stats["n"] += 1
                        stats["ms"] += res["ms"]
                        stats["lost"] += res["state"] == "lost"
                    except Exception as e:  # noqa: BLE001
                        out = {
                            "type": "status",
                            "state": "error",
                            "message": f"{type(e).__name__}: {e}",
                        }
                    await ws.send(json.dumps(out))
            finally:
                busy = False

        try:
            async for msg in ws:
                if not isinstance(msg, str):
                    continue
                try:
                    pending.append(parse_request(msg))
                except Exception as e:  # noqa: BLE001
                    await ws.send(
                        json.dumps(
                            {"type": "status", "state": "error", "message": str(e)}
                        )
                    )
                    continue
                if not busy:
                    asyncio.ensure_future(work())
        finally:
            n = max(stats["n"], 1)
            print(
                f"getrennt: {peer}, {stats['n']} Bilder, im Mittel {stats['ms'] / n:.1f} ms, "
                f"{stats['lost']} ohne Koerper",
                flush=True,
            )

    async with websockets.serve(handle, args.host, args.port, max_size=2**20):
        await asyncio.Future()


if __name__ == "__main__":
    try:
        asyncio.run(main())
    except KeyboardInterrupt:
        pass
