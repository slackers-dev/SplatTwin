"""GVHMR live: Streaming-Server auf dem Pod (Entscheidung 0017, Vertrag contracts/gvhmr-stream).

Pro Bild schickt das Tracking den Ausschnitt der Person (JPEG 256 x 256) mit Box, Brennweite und Zeit.
Der Server rechnet ViTPose und HMR2-Merkmale (torch.compile, fp16), legt sie in einen Puffer und rechnet
das GVHMR-Netz auf den letzten bis zu 120 Bildern. Zurueck geht der Koerper des Bildes von vor `delay`
Bildern, als 17 Punkte wie MediaPipe und als SMPL-X-Parameter. Kamera fest, ohne Nachbearbeitung.

Fenster wie in der Simulation (gvhmr_stream_sim.py): die echten Bilder vorne, hinten aufgefuellt und
ueber `length` ausgeblendet. So bleibt die Form fest (CUDA Graphs) und das Ergebnis gleich.

Finger (Entscheidung 0021): Schickt die App Hand-Ausschnitte mit, rechnet sie ein Helfer in der Umgebung
von WiLoR (wilor_worker.py, eigener Prozess). Sie gehen gleich beim Eintreffen an den Helfer und kommen
mit dem Koerper desselben Bildes zurueck (Feld mano), also mit derselben Verzoegerung.

Start auf dem Pod (poddo-Aufgabe gvhmr-server):
  python gvhmr_server.py --gvhmr $POD_DO_ENV/GVHMR --port 8765 [--wilor .../WiLoR --worker wilor_worker.py]
"""

from __future__ import annotations

import argparse
import asyncio
import json
import os
import struct
import subprocess
import sys
import threading
import time
from collections import deque
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from urllib.parse import parse_qs, urlparse

import numpy as np

WINDOW = 120
# MediaPipe-Index -> SMPL-X: ("j", Gelenk) oder ("v", Vertex). Reihenfolge wie BODY in protocol.ts.
BODY_FROM_SMPLX = [
    ("v", 9120),  # 0 Nase
    ("v", 6),  # 7 linkes Ohr
    ("v", 616),  # 8 rechtes Ohr
    ("j", 16),  # 11 linke Schulter
    ("j", 17),  # 12 rechte Schulter
    ("j", 18),  # 13 linker Ellbogen
    ("j", 19),  # 14 rechter Ellbogen
    ("j", 20),  # 15 linkes Handgelenk
    ("j", 21),  # 16 rechtes Handgelenk
    ("j", 1),  # 23 linke Huefte
    ("j", 2),  # 24 rechte Huefte
    ("j", 4),  # 25 linkes Knie
    ("j", 5),  # 26 rechtes Knie
    ("j", 7),  # 27 linker Knoechel
    ("j", 8),  # 28 rechter Knoechel
    ("v", 5770),  # 31 linke Fussspitze (grosser Zeh)
    ("v", 8463),  # 32 rechte Fussspitze
]


def parse_args() -> argparse.Namespace:
    p = argparse.ArgumentParser()
    p.add_argument("--gvhmr", required=True)
    p.add_argument(
        "--host", default="127.0.0.1", help="nur lokal: Zugang ueber den SSH-Tunnel"
    )
    p.add_argument("--port", type=int, default=8765)
    p.add_argument(
        "--no-compile",
        action="store_true",
        help="ohne torch.compile (schneller Start, langsam)",
    )
    p.add_argument("--wilor", help="WiLoR mit eigener .venv: Finger rechnen")
    p.add_argument(
        "--worker", default="wilor_worker.py", help="Pfad zu wilor_worker.py"
    )
    p.add_argument(
        "--no-flip",
        action="store_true",
        help="ViTPose ohne Flip-Test (wie offline: mit)",
    )
    return p.parse_args()


class Engine:
    """Modelle und Rechnung. Nur aus einem Strang benutzen (GPU)."""

    def __init__(self, gvhmr: str, compile_: bool, flip: bool):
        sys.path.insert(0, str(Path(gvhmr).resolve()))
        os.chdir(gvhmr)
        import torch
        from hmr4d.configs import register_store_gvhmr

        # meldet model/gvhmr/gvhmr_pl_demo bei Hydra an (MainStore.store beim Import)
        from hmr4d.model.gvhmr.gvhmr_pl_demo import DemoPL  # noqa: F401
        from hmr4d.network.hmr2.utils.preproc import IMAGE_MEAN, IMAGE_STD
        from hmr4d.utils.preproc import Extractor, VitPoseExtractor
        from hmr4d.utils.smplx_utils import make_smplx
        from hydra import compose, initialize_config_module
        from hydra.utils import instantiate

        self.torch = torch
        torch.backends.cudnn.benchmark = True
        with initialize_config_module(
            version_base="1.3", config_module="hmr4d.configs"
        ):
            register_store_gvhmr()
            cfg = compose(
                config_name="demo", overrides=["video_name=live", "static_cam=True"]
            )
        model = instantiate(cfg.model, _recursive_=False)
        model.load_pretrained_model(cfg.ckpt_path)
        self.pipe = model.eval().cuda().pipeline
        self.vitpose = VitPoseExtractor(tqdm_leave=False).pose.half().eval()
        self.hmr2 = Extractor(tqdm_leave=False).extractor.eval()
        self.smplx = make_smplx("supermotion").cuda().eval()
        self.kin = Kinematics(self.smplx.bm)
        enc = self.pipe.endecoder
        self.dec_mean = enc.mean.detach().float().cpu().numpy().reshape(-1)
        self.dec_std = enc.std.detach().float().cpu().numpy().reshape(-1)
        self.mean = torch.tensor(IMAGE_MEAN, device="cuda").reshape(1, 3, 1, 1)
        self.std = torch.tensor(IMAGE_STD, device="cuda").reshape(1, 3, 1, 1)
        self.flip = flip
        self.net = self.pipe.denoiser3d
        if compile_:
            self.vitpose = torch.compile(self.vitpose, mode="reduce-overhead")
            self.hmr2 = torch.compile(self.hmr2, mode="reduce-overhead")
            self.net = torch.compile(self.net, mode="reduce-overhead")
        # feste Kamera: Drehung zwischen den Bildern = Identitaet (6D), normiert wie in Pipeline.forward
        angvel = torch.tensor([1.0, 0, 0, 0, 1, 0], device="cuda")
        if self.pipe.args.normalize_cam_angvel:
            angvel = (angvel - self.pipe.cam_angvel_mean) / self.pipe.cam_angvel_std
        self.angvel = angvel.reshape(1, 1, 6).expand(1, WINDOW, 6).contiguous()

    def _body_pts(self, global_orient, body_pose, betas):
        """17 Punkte wie MediaPipe, Ursprung Mitte der Huefte."""
        o = self.smplx(global_orient=global_orient, body_pose=body_pose, betas=betas)
        j, v = o.joints[0], o.vertices[0]
        pts = self.torch.stack(
            [j[i] if kind == "j" else v[i] for kind, i in BODY_FROM_SMPLX]
        )
        return pts - (j[1] + j[2]) / 2

    def check_kinematics(self) -> None:
        """Punkte der CPU-Kinematik gegen das ganze SMPL-X-Modell, mit einer zufaelligen Pose."""
        import cv2

        torch = self.torch
        rng = np.random.default_rng(0)
        go = rng.normal(0, 0.5, 3).astype(np.float32)
        bp = rng.normal(0, 0.3, 63).astype(np.float32)
        betas = rng.normal(0, 1, 10).astype(np.float32)
        rot = lambda a: cv2.Rodrigues(a.astype(np.float64))[0].astype(np.float32)
        cpu, _ = self.kin.points(
            rot(go), np.stack([rot(a) for a in bp.reshape(21, 3)]), betas
        )
        with torch.no_grad():
            gpu = (
                self._body_pts(
                    *(torch.from_numpy(v)[None].cuda() for v in (go, bp, betas))
                )
                .cpu()
                .numpy()
            )
        err = np.abs(cpu - gpu).max(1) * 1000
        print(
            "CPU-Kinematik gegen SMPL-X, Abweichung in mm je Punkt:",
            err.round(1).tolist(),
            flush=True,
        )

    hands: HandWorker | None = None

    def stream(self, delay: int) -> Stream:
        return Stream(delay, self.torch)

    def warmup(self) -> None:
        """Einmal alles durchrechnen: kompiliert und nimmt die CUDA Graphs auf (dauert beim ersten Mal)."""
        import cv2

        img = np.zeros((256, 256, 3), np.uint8)
        jpeg = cv2.imencode(".jpg", img)[1].tobytes()
        hdr = {"t": 0, "box": [540.0, 960.0, 900.0], "f": None, "size": [1080, 1920]}
        self.check_kinematics()
        st = self.stream(delay=0)
        for i in range(3):
            hdr["t"] = i
            self.step(st, hdr, jpeg)

    def features(self, jpeg: bytes, box: list[float], parts: dict):
        """ViTPose (17 Punkte im ganzen Bild + Sicherheit) und HMR2-Merkmal (1024) eines Ausschnitts, auf der GPU."""
        import cv2
        from hmr4d.utils.geo.flip_utils import flip_heatmap_coco17
        from hmr4d.utils.kpts.kp2d_utils import keypoints_from_heatmaps

        torch = self.torch
        tick = Ticker(torch, parts)
        img = cv2.imdecode(np.frombuffer(jpeg, np.uint8), cv2.IMREAD_COLOR)
        if img is None:
            raise ValueError("JPEG nicht lesbar")
        if img.shape[:2] != (256, 256):
            img = cv2.resize(img, (256, 256), interpolation=cv2.INTER_AREA)
        x = (
            torch.from_numpy(img[:, :, ::-1].copy())
            .cuda()
            .permute(2, 0, 1)[None]
            .float()
            / 255.0
        )
        x = ((x - self.mean) / self.std).contiguous()
        tick("jpeg")
        with torch.no_grad():
            crop = x[:, :, :, 32:224].half().contiguous()
            if self.flip:
                hm, hm_f = (
                    self.vitpose(torch.cat([crop, crop.flip(3)])).float().chunk(2)
                )
                hm = (hm + flip_heatmap_coco17(hm_f)) * 0.5
            else:
                hm = self.vitpose(crop).float()
            hm = hm.float().cpu().numpy()
            tick("vitpose")
            with torch.autocast("cuda", dtype=torch.float16):
                feat = self.hmr2({"img": x}).float()[0].clone()
            tick("hmr2")
        # wie VitPoseExtractor: Rueckrechnung ins ganze Bild nach mmpose (UDP)
        cx, cy, s = box
        center = np.array([[cx, cy]], np.float32)
        scale = np.array([[s * 24 / 32, s]], np.float32) / 200
        preds, maxvals = keypoints_from_heatmaps(
            heatmaps=hm, center=center, scale=scale, use_udp=True
        )
        kp = torch.from_numpy(
            np.concatenate([preds[0], maxvals[0]], -1).astype(np.float32)
        ).cuda()
        tick("punkte")
        return kp, feat

    def step(self, st: Stream, hdr: dict, jpeg: bytes) -> dict | None:
        """Ein Bild aufnehmen; gibt den Koerper von Bild n-1-delay zurueck, solange der Puffer reicht."""
        import cv2

        torch = self.torch
        from hmr4d.utils.geo.hmr_cam import (
            compute_bbox_info_bedlam,
            normalize_kp2d,
        )

        t0 = time.perf_counter()
        parts: dict[str, float] = {}
        # CUDA Graphs: neuer Durchlauf; Ausgaben werden unten kopiert, bevor der naechste Graph laeuft
        torch.compiler.cudagraph_mark_step_begin()
        box = [float(v) for v in hdr["box"]]
        kp, feat = self.features(jpeg, box, parts)
        tick = Ticker(torch, parts)
        w, h = hdr["size"]
        f = hdr.get("f") or float(np.hypot(w, h))  # wie estimate_K von GVHMR
        st.push(hdr["t"], kp, feat, box, (f, w / 2, h / 2))
        n = st.n
        if n <= st.delay:
            return {"type": "status", "state": "warmup", "delay": st.delay}
        idx = n - 1 - st.delay
        with torch.no_grad():
            obs = normalize_kp2d(st.kp2d, st.bbx)
            cliff = compute_bbox_info_bedlam(st.bbx, st.K)
            with torch.autocast("cuda", dtype=torch.float16):
                out = self.net(
                    length=st.length,
                    obs=obs,
                    f_cliffcam=cliff,
                    f_cam_angvel=self.angvel,
                    f_imgseq=st.feat,
                )
            # nur das eine Bild, das zurueckgeht, auf die CPU
            x = out["pred_x"][0, idx].float().cpu().numpy()
            cam = out["pred_cam"][0, idx].float().cpu().numpy()
            box_i = st.bbx[0, idx].cpu().numpy()
            f_i, cx_i, cy_i = st.cams[idx]
            tick("netz")
        # Dekodieren wie EnDecoder.decode, fuer ein Bild in numpy
        x = x * self.dec_std + self.dec_mean
        rot_body = r6d_to_matrix(x[:126].reshape(21, 6))
        betas = x[126:136].astype(np.float32)
        rot_go = r6d_to_matrix(x[136:142])
        pts, hip = self.kin.points(rot_go, rot_body, betas)
        # Lage wie compute_transl_full_cam: Tiefe aus Massstab der Box
        s_, tx, ty = cam
        sb = s_ * box_i[2]
        tz = 2 * f_i / (sb + 1e-9)
        transl = np.array(
            [
                tx + (box_i[0] - cx_i) * 2 / (sb + 1e-9),
                ty + (box_i[1] - cy_i) * 2 / (sb + 1e-9),
                tz,
            ]
        )
        # Fuer die Vorschau der App: Punkte ins ganze Bild projiziert (0..1 wie die Bildpunkte von MediaPipe)
        cam_pts = pts + hip + transl
        z = np.maximum(cam_pts[:, 2], 1e-3)
        img = np.stack(
            [
                (f_i * cam_pts[:, 0] / z + cx_i) / (2 * cx_i),
                (f_i * cam_pts[:, 1] / z + cy_i) / (2 * cy_i),
            ],
            1,
        )
        aa = lambda m: cv2.Rodrigues(m.astype(np.float64))[0].reshape(3)
        out_np = {
            "pts": pts,
            "global_orient": aa(rot_go),
            "body_pose": np.concatenate([aa(m) for m in rot_body]),
            "betas": betas,
            "transl": transl,
        }
        tick("dekodieren")
        ms = 1000 * (time.perf_counter() - t0)
        mano = self.hands.take(st.t[idx]) if self.hands else None
        if mano is not None:
            parts["wilor"] = self.hands.ms
        return {
            "type": "pose",
            "t": st.t[idx],
            "pts": out_np["pts"].round(4).tolist(),
            "img": img.round(4).tolist(),
            "smplx": {
                k: out_np[k].round(5).tolist()
                for k in ("global_orient", "body_pose", "betas", "transl")
            },
            **({"mano": mano} if mano is not None else {}),
            "ms": round(ms, 2),
            "parts": {k: round(v, 2) for k, v in parts.items()},
        }


def r6d_to_matrix(d6: np.ndarray) -> np.ndarray:
    """6D-Drehung -> Matrix, wie rotation_6d_to_matrix von pytorch3d (Zeilen b1, b2, b3). d6: (..., 6)"""
    a1, a2 = d6[..., :3], d6[..., 3:]
    b1 = a1 / np.linalg.norm(a1, axis=-1, keepdims=True)
    b2 = a2 - (b1 * a2).sum(-1, keepdims=True) * b1
    b2 = b2 / np.linalg.norm(b2, axis=-1, keepdims=True)
    return np.stack([b1, b2, np.cross(b1, b2)], axis=-2)


class Kinematics:
    """SMPL-X auf der CPU, nur was die 17 Punkte brauchen: Vorwaertskinematik der Gelenke und Skinning von
    fuenf Vertices (Nase, Ohren, Zehen) ohne Pose-Korrekturen (wenige mm). Fuer ein Bild viel schneller als
    das ganze Modell auf der GPU (dort fast nur Aufrufe und Warten)."""

    def __init__(self, bm):
        def npy(t):
            return t.detach().float().cpu().numpy()

        jreg, vt, sd = (
            npy(bm.J_regressor),
            npy(bm.v_template),
            npy(bm.shapedirs)[:, :, :10],
        )
        self.parents = bm.parents.cpu().numpy().astype(int)
        self.j_t = jreg @ vt  # (55, 3)
        self.j_sd = np.einsum("jv,vcd->jcd", jreg, sd)  # (55, 3, 10)
        self.vsel = [i for kind, i in BODY_FROM_SMPLX if kind == "v"]
        self.v_t, self.v_sd = vt[self.vsel], sd[self.vsel]
        self.w = npy(bm.lbs_weights)[self.vsel]  # (5, 55)

    def points(
        self, rot_go: np.ndarray, rot_body: np.ndarray, betas: np.ndarray
    ) -> np.ndarray:
        """rot_go (3, 3), rot_body (21, 3, 3), betas (10,) -> (17 Punkte mit Ursprung Mitte der Huefte,
        Mitte der Huefte im Modell ohne transl)."""
        nj = len(self.parents)
        R = np.tile(np.eye(3, dtype=np.float32), (nj, 1, 1))
        R[0], R[1:22] = rot_go, rot_body
        J = self.j_t + self.j_sd @ betas
        G = np.zeros((nj, 4, 4), np.float32)
        G[:, 3, 3] = 1
        G[0, :3, :3], G[0, :3, 3] = R[0], J[0]
        for i in range(1, nj):
            p = self.parents[i]
            G[i, :3, :3] = G[p, :3, :3] @ R[i]
            G[i, :3, 3] = G[p, :3, :3] @ (J[i] - J[p]) + G[p, :3, 3]
        joints = G[:, :3, 3]
        # Skinning: A_k = G_k mit Ruhelage abgezogen
        rot, trans = G[:, :3, :3], joints - np.einsum("kij,kj->ki", G[:, :3, :3], J)
        v = self.v_t + self.v_sd @ betas  # (5, 3)
        verts = np.einsum("vk,kij,vj->vi", self.w, rot, v) + self.w @ trans
        vi = {i: n for n, i in enumerate(self.vsel)}
        pts = np.stack(
            [joints[i] if kind == "j" else verts[vi[i]] for kind, i in BODY_FROM_SMPLX]
        )
        hip = (joints[1] + joints[2]) / 2
        return pts - hip, hip


class Ticker:
    """Zeit seit dem letzten Aufruf in ms nach parts[label], mit synchronize (fuer die Aufteilung)."""

    def __init__(self, torch, parts: dict):
        self.torch, self.parts, self.t = torch, parts, time.perf_counter()

    def __call__(self, label: str) -> None:
        self.torch.cuda.synchronize()
        now = time.perf_counter()
        self.parts[label] = self.parts.get(label, 0.0) + 1000 * (now - self.t)
        self.t = now


class Stream:
    """Puffer einer Verbindung auf der GPU: die letzten WINDOW Bilder vorne, hinten aufgefuellt."""

    def __init__(self, delay: int, torch):
        self.delay = delay
        self.t: deque = deque(maxlen=WINDOW)
        self.cams: deque = deque(maxlen=WINDOW)
        self.n = 0
        z = {"device": "cuda", "dtype": torch.float32}
        self.kp2d = torch.zeros(1, WINDOW, 17, 3, **z)
        self.feat = torch.zeros(1, WINDOW, 1024, **z)
        self.bbx = torch.zeros(1, WINDOW, 3, **z)
        self.bbx[..., 2] = 1.0  # Seitenlaenge 0 waere eine Division durch null
        self.K = torch.eye(3, **z).repeat(1, WINDOW, 1, 1)
        self.K[..., 0, 0] = self.K[..., 1, 1] = 1000.0
        self.length = torch.zeros(1, dtype=torch.long, device="cuda")
        self.torch = torch

    def push(self, t, kp, feat, box, cam) -> None:
        torch = self.torch
        if self.n == WINDOW:  # voll: alles eins nach vorne schieben
            for buf in (self.kp2d, self.feat, self.bbx, self.K):
                buf[:, :-1] = buf[:, 1:].clone()
            i = WINDOW - 1
        else:
            i = self.n
            self.n += 1
        self.t.append(t)
        self.cams.append(cam)
        f, cx, cy = cam
        self.kp2d[0, i] = kp
        self.feat[0, i] = feat
        self.bbx[0, i] = torch.tensor(box, device="cuda")
        self.K[0, i] = torch.tensor([[f, 0, cx], [0, f, cy], [0, 0, 1]], device="cuda")
        # aufgefuellte Bilder hinten: Box und Kamera wie das letzte echte Bild (werden ueber length ausgeblendet)
        if self.n < WINDOW:
            self.bbx[0, self.n :] = self.bbx[0, i]
            self.K[0, self.n :] = self.K[0, i]
        self.length.fill_(self.n)


class HandWorker:
    """WiLoR im eigenen Prozess (wilor_worker.py). Ergebnisse je t, bis der Koerper dieses Bildes rausgeht."""

    MAX_IN_FLIGHT = 2

    def __init__(self, wilor: str, worker: str):
        py = str(Path(wilor) / ".venv" / "bin" / "python")
        self.proc = subprocess.Popen(
            [py, str(Path(worker).resolve()), "--wilor", wilor],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
        )
        self.lock = threading.Lock()
        self.results: dict[float, dict] = {}
        self.in_flight = 0
        self.ms = 0.0
        ready = self._read()
        if not ready or not ready.get("ready"):
            raise RuntimeError("WiLoR-Helfer nicht bereit")
        print(f"WiLoR bereit: {ready}", flush=True)
        threading.Thread(target=self._reader, daemon=True).start()

    def _read(self) -> dict | None:
        head = self.proc.stdout.read(4)
        if len(head) < 4:
            return None
        (n,) = struct.unpack("<I", head)
        return json.loads(self.proc.stdout.read(n))

    def _reader(self) -> None:
        while (msg := self._read()) is not None:
            with self.lock:
                self.in_flight = max(0, self.in_flight - 1)
                if "mano" in msg:
                    self.results[msg["t"]] = msg["mano"]
                    self.ms = msg.get("ms", 0.0)
                    # alte Ergebnisse, deren Koerper verworfen wurde, nicht ewig halten
                    while len(self.results) > 2 * WINDOW:
                        self.results.pop(next(iter(self.results)))
                else:
                    print(f"WiLoR: {msg.get('error')}", flush=True)
        print("WiLoR-Helfer beendet", flush=True)

    def submit(self, t: float, hands: list[tuple[bool, bytes]]) -> None:
        """Ausschnitte an den Helfer; bei Stau verworfen (die App haelt die Finger dann)."""
        if not hands:
            return
        with self.lock:
            if self.in_flight >= self.MAX_IN_FLIGHT:
                return
            self.in_flight += 1
        hdr = {"t": t, "hands": [{"right": r, "bytes": len(j)} for r, j in hands]}
        head = json.dumps(hdr).encode()
        self.proc.stdin.write(
            struct.pack("<I", len(head)) + head + b"".join(j for _, j in hands)
        )
        self.proc.stdin.flush()

    def take(self, t: float) -> dict | None:
        with self.lock:
            return self.results.pop(t, None)


def parse_request(msg: bytes) -> tuple[dict, bytes, list[tuple[bool, bytes]]]:
    """Kopf, JPEG der Person und Hand-Ausschnitte (hinter der Person, je hands[i].bytes lang)."""
    (n,) = struct.unpack_from("<I", msg, 0)
    hdr = json.loads(msg[4 : 4 + n].decode())
    for key in ("t", "box", "size"):
        if key not in hdr:
            raise ValueError(f"Kopf ohne {key}")
    body = msg[4 + n :]
    sizes = [int(h["bytes"]) for h in hdr.get("hands") or []]
    if sum(sizes) > len(body):
        raise ValueError("Hand-Ausschnitte laenger als die Nachricht")
    end = len(body) - sum(sizes)
    hands, o = [], end
    for h, size in zip(hdr.get("hands") or [], sizes):
        hands.append((h.get("side") == "right", body[o : o + size]))
        o += size
    return hdr, body[:end], hands


async def main() -> None:
    args = parse_args()
    import websockets

    print("Modelle laden ...", flush=True)
    engine = Engine(args.gvhmr, compile_=not args.no_compile, flip=not args.no_flip)
    gpu = ThreadPoolExecutor(
        max_workers=1
    )  # ein Strang fuer die GPU, alle Verbindungen nacheinander
    loop = asyncio.get_running_loop()
    t0 = time.perf_counter()
    print("Aufwaermen (kompilieren) ...", flush=True)
    await loop.run_in_executor(gpu, engine.warmup)
    print(
        f"bereit nach {time.perf_counter() - t0:.0f} s auf ws://{args.host}:{args.port}",
        flush=True,
    )

    async def handle(ws) -> None:
        path = getattr(getattr(ws, "request", None), "path", None) or getattr(
            ws, "path", "/"
        )
        q = parse_qs(urlparse(path).query)
        delay = max(0, min(60, int(q.get("delay", ["10"])[0])))
        st = engine.stream(delay)
        peer = ws.remote_address
        print(f"verbunden: {peer}, Verzoegerung {delay} Bilder", flush=True)
        await ws.send(json.dumps({"type": "status", "state": "ready", "delay": delay}))
        pending: deque = deque()
        busy = False

        async def work() -> None:
            nonlocal busy
            busy = True
            try:
                while pending:
                    # Rueckstau: aelteste Bilder verwerfen, nur das neueste rechnen (Puffer bleibt zeitlich echt)
                    while len(pending) > 2:
                        pending.popleft()
                    hdr, jpeg, _ = pending.popleft()
                    try:
                        res = await loop.run_in_executor(
                            gpu, engine.step, st, hdr, jpeg
                        )
                    except Exception as e:  # noqa: BLE001
                        res = {
                            "type": "status",
                            "state": "error",
                            "message": f"{type(e).__name__}: {e}",
                        }
                    if res:
                        await ws.send(json.dumps(res))
            finally:
                busy = False

        try:
            async for msg in ws:
                if isinstance(msg, str):
                    continue
                try:
                    req = parse_request(msg)
                    if engine.hands and req[2]:
                        engine.hands.submit(req[0]["t"], req[2])
                    pending.append(req)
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
            print(f"getrennt: {peer}, {st.n} Bilder im Puffer", flush=True)

    hands = None
    if args.wilor:
        print("WiLoR laden ...", flush=True)
        try:
            hands = await loop.run_in_executor(
                None, HandWorker, args.wilor, args.worker
            )
        except Exception as e:  # noqa: BLE001
            print(f"ohne Finger weiter: {e}", flush=True)
    engine.hands = hands

    async with websockets.serve(handle, args.host, args.port, max_size=2**22):
        await asyncio.Future()


if __name__ == "__main__":
    asyncio.run(main())
