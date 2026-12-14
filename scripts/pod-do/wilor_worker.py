"""WiLoR live: Helfer des GVHMR-Servers fuer die Finger (Entscheidung 0021).

Laeuft AUF DEM POD in der Umgebung von WiLoR (eigene Pakete), gestartet von gvhmr_server.py. Der Server
schreibt pro Bild die Hand-Ausschnitte auf stdin, der Helfer antwortet auf stdout mit den MANO-Winkeln.
Die Ausschnitte schneidet die App aus dem Kamerabild (Box aus den Koerperpunkten von MediaPipe, doppelt so
gross wie die Hand, 256 x 256), ein Detektor laeuft nicht. Gleiche Rechnung wie wilor_video.py --punkte.

Nachrichten in beide Richtungen: u32 Laenge (Little Endian), JSON.
  Anfrage:  {"t": ms, "hands": [{"right": bool, "bytes": n}, ...]} und danach die JPEGs hintereinander
  Antwort:  {"t": ms, "ms": Rechenzeit, "mano": {"left": {...} | null, "right": {...} | null}}
            je Hand global_orient (9 Werte zeilenweise, Kameraachsen OpenCV) und hand_pose (15 x 9),
            linke Haende schon zurueckgespiegelt (M R M mit M = diag(-1, 1, 1)).
  Bereit:   {"ready": true} nach dem Laden und Aufwaermen.

  python wilor_worker.py --wilor $POD_DO_ENV/WiLoR
"""

from __future__ import annotations

import argparse
import json
import os
import struct
import sys
import time

import numpy as np

M = np.diag([-1.0, 1.0, 1.0])


def read_msg(stream) -> tuple[dict, bytes] | None:
    head = stream.read(4)
    if len(head) < 4:
        return None
    (n,) = struct.unpack("<I", head)
    hdr = json.loads(stream.read(n))
    size = sum(int(h["bytes"]) for h in hdr.get("hands", []))
    return hdr, stream.read(size)


def write_msg(stream, obj: dict) -> None:
    data = json.dumps(obj).encode()
    stream.write(struct.pack("<I", len(data)) + data)
    stream.flush()


def main() -> None:
    p = argparse.ArgumentParser()
    p.add_argument("--wilor", required=True)
    p.add_argument(
        "--fp32", action="store_true", help="ohne halbe Genauigkeit (langsamer)"
    )
    args = p.parse_args()

    # stdout gehoert den Antworten, Meldungen gehen auf stderr
    out = sys.stdout.buffer
    sys.stdout = sys.stderr
    os.environ.setdefault("PYOPENGL_PLATFORM", "egl")
    os.chdir(args.wilor)
    sys.path.insert(0, args.wilor)
    import cv2
    import torch
    from wilor.datasets.vitdet_dataset import ViTDetDataset
    from wilor.models import load_wilor
    from wilor.utils import recursive_to

    dev = torch.device("cuda")
    model, cfg = load_wilor(
        checkpoint_path="./pretrained_models/wilor_final.ckpt",
        cfg_path="./pretrained_models/model_config.yaml",
    )
    model = model.to(dev).eval()
    half = not args.fp32

    def run(crops: list[tuple[bool, np.ndarray]]) -> dict:
        res: dict = {"left": None, "right": None}
        if not crops:
            return res
        sets = []
        for right, img in crops:
            n = img.shape[0]
            box = np.array([[n / 4, n / 4, 3 * n / 4, 3 * n / 4]])
            sets.append(
                ViTDetDataset(
                    cfg, img, box, np.array([float(right)]), rescale_factor=2.0
                )
            )
        ds = torch.utils.data.ConcatDataset(sets)
        batch = next(
            iter(torch.utils.data.DataLoader(ds, batch_size=len(sets), shuffle=False))
        )
        batch = recursive_to(batch, dev)
        with torch.no_grad(), torch.autocast("cuda", dtype=torch.float16, enabled=half):
            mp = model(batch)["pred_mano_params"]
        for k, (right, _) in enumerate(crops):
            go = mp["global_orient"][k].reshape(3, 3).float().cpu().numpy()
            hp = mp["hand_pose"][k].reshape(15, 3, 3).float().cpu().numpy()
            if not right:
                go, hp = M @ go @ M, M @ hp @ M
            res["right" if right else "left"] = {
                "global_orient": go.reshape(-1).round(5).tolist(),
                "hand_pose": hp.reshape(-1).round(5).tolist(),
            }
        return res

    # Aufwaermen: erste Laeufe sind langsam (cuDNN sucht Verfahren)
    dummy = np.zeros((256, 256, 3), np.uint8)
    for _ in range(3):
        run([(False, dummy), (True, dummy)])
    torch.cuda.synchronize()
    write_msg(out, {"ready": True, "half": half, "gpu": torch.cuda.get_device_name(0)})
    print(f"WiLoR bereit (halbe Genauigkeit: {half})", flush=True)

    while True:
        msg = read_msg(sys.stdin.buffer)
        if msg is None:
            break
        hdr, blob = msg
        t0 = time.perf_counter()
        crops, o = [], 0
        for h in hdr.get("hands", []):
            n = int(h["bytes"])
            img = cv2.imdecode(
                np.frombuffer(blob[o : o + n], np.uint8), cv2.IMREAD_COLOR
            )
            o += n
            if img is not None:
                crops.append((bool(h["right"]), img))
        try:
            mano = run(crops)
            torch.cuda.synchronize()
            write_msg(
                out,
                {
                    "t": hdr["t"],
                    "ms": round(1000 * (time.perf_counter() - t0), 2),
                    "mano": mano,
                },
            )
        except Exception as e:  # noqa: BLE001
            write_msg(out, {"t": hdr["t"], "error": f"{type(e).__name__}: {e}"})


if __name__ == "__main__":
    main()
