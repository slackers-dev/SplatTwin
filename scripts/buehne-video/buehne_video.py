"""Buehnenvideo: Handyvideo einer Person -> Livebilder wie in der App -> echte Buehne als Video.

Drei Schritte, jeder einzeln aufrufbar (Beschreibung in scripts/buehne-video/README.md):

  vorbereiten <person> <video> --name Beni --lauf exavatar-beni
      Video aufrecht, SDR, 30 fps, H.264 nach data/buehne-video/<person>/video.mp4, dazu person.json
  aufnehmen <person> [--gvhmr]
      Video als Kamera A durch die App-Logik (app/Kit, Test BuehneAufnahme), mit den Einstellungen der
      Mac-App. Ergebnis: aufnahme-mediapipe.json, mit --gvhmr (Pod und Tunnel laufen) auch aufnahme-gvhmr.json
  rendern --a <person> [--b <person>] [--quelle mediapipe|gvhmr]
      Livebilder unveraendert auf die Buehne (web/buehne-video.html, derselbe Code wie live.html), Bild
      fuer Bild im Takt der Aufnahme, mit eigenem Server und Vite. Ergebnis: data/buehne-video/buehne-<a>[-<b>].mp4
      und daneben ...-mit-kamera.mp4 (Handyvideo(s) neben der Buehne)

Rendern braucht Google Chrome und Playwright: uv run --with playwright python scripts/buehne-video/buehne_video.py ...
"""

from __future__ import annotations

import argparse
import base64
import json
import os
import plistlib
import re
import shutil
import signal
import struct
import subprocess
import sys
import time
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
DATA = ROOT / "data"
OUT = DATA / "buehne-video"
FPS = 30
SERVER_PORT = 8941  # eigener Server, 8931 ist die Buehne
VITE_PORT = 5198
STAGE_SIZE = (1920, 1080)


def person_dir(person: str) -> Path:
    return OUT / person


# ---------------------------------------------------------------- vorbereiten


def prepare(args: argparse.Namespace) -> None:
    src = Path(args.video).expanduser().resolve()
    d = person_dir(args.person)
    d.mkdir(parents=True, exist_ok=True)
    probe = json.loads(
        subprocess.check_output(
            ["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries", "stream=color_transfer",
             "-of", "json", str(src)]
        )
    )  # fmt: skip
    transfer = (probe.get("streams") or [{}])[0].get("color_transfer", "")
    source = src
    tmp = d / "_sdr.mov"
    if transfer in ("arib-std-b67", "smpte2084"):
        # iPhone-HDR (HLG/Dolby Vision): avconvert macht SDR und dreht aufrecht (wie bei ExAvatar)
        print(f"HDR ({transfer}): avconvert nach SDR", flush=True)
        subprocess.run(["avconvert", "--source", str(src), "--preset", "Preset1920x1080", "--output", str(tmp),
                        "--replace"], check=True)  # fmt: skip
        source = tmp
    # ffmpeg dreht nach der Rotation im Container aufrecht; laengere Seite hoechstens 1920
    vf = f"fps={FPS},scale='if(gt(iw,ih),min(1920,iw),-2)':'if(gt(iw,ih),-2,min(1920,ih))'"
    subprocess.run(
        ["ffmpeg", "-v", "error", "-y", "-i", str(source), "-map", "0:v:0", "-an", "-vf", vf, "-c:v", "libx264",
         "-crf", "18", "-pix_fmt", "yuv420p", "-movflags", "+faststart", str(d / "video.mp4")],
        check=True,
    )  # fmt: skip
    tmp.unlink(missing_ok=True)
    meta = {"name": args.name or args.person.capitalize(), "run": args.lauf or ""}
    (d / "person.json").write_text(
        json.dumps(meta, indent=2, ensure_ascii=False) + "\n"
    )
    info = subprocess.check_output(
        ["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries", "stream=width,height,nb_frames",
         "-of", "csv=p=0", str(d / "video.mp4")], text=True
    ).strip()  # fmt: skip
    print(f"{d / 'video.mp4'}: {info} (Breite, Hoehe, Bilder), {meta}")


# ---------------------------------------------------------------- aufnehmen


def app_defaults() -> dict:
    """Gespeicherte Einstellungen der Mac-App (UserDefaults), damit die Aufnahme rechnet wie live."""
    xc = ROOT / "app" / "Local.xcconfig"
    m = (
        re.search(r"SPLATTWIN_BUNDLE_PREFIX\s*=\s*(\S+)", xc.read_text())
        if xc.exists()
        else None
    )
    if not m:
        return {}
    try:
        raw = subprocess.check_output(
            ["defaults", "export", f"{m.group(1)}.mac", "-"], stderr=subprocess.DEVNULL
        )
    except subprocess.CalledProcessError:
        return {}
    return plistlib.loads(raw)


def record(args: argparse.Namespace) -> None:
    d = person_dir(args.person)
    video = d / "video.mp4"
    if not video.exists():
        sys.exit(f"{video} fehlt, zuerst: vorbereiten {args.person} <video>")
    meta = (
        json.loads((d / "person.json").read_text())
        if (d / "person.json").exists()
        else {}
    )
    prefs = app_defaults()
    env = dict(
        os.environ, SPLATTWIN_BUEHNE_VIDEO=str(video), SPLATTWIN_BUEHNE_OUT=str(d)
    )
    if args.lauf or meta.get("run"):
        env["SPLATTWIN_BUEHNE_RUN"] = args.lauf or meta["run"]
    if "tracking.settings" in prefs:
        env["SPLATTWIN_BUEHNE_SETTINGS"] = prefs["tracking.settings"].decode()
    else:
        # ohne Mac-App auf diesem Rechner: Finger an, sonst Standard
        env["SPLATTWIN_BUEHNE_SETTINGS"] = json.dumps(
            {"output": {"face": True, "upper": False, "move": True, "mirror": True, "useFilter": True, "height": True},
             "track": {"smoothing": 0.5, "sigmaA": 8, "sigmaZ": 0.02, "fingers": True, "face": True}}
        )  # fmt: skip
    env["SPLATTWIN_BUEHNE_PRIOR"] = str(prefs.get("tracking.priorStrength", 0.5))
    if args.gvhmr:
        env["SPLATTWIN_BUEHNE_GVHMR"] = "1"
        env["SPLATTWIN_BUEHNE_DELAY"] = str(args.delay)
    if args.sekunden:
        env["SPLATTWIN_BUEHNE_SEKUNDEN"] = str(args.sekunden)
    if args.zuruecksetzen:
        env["SPLATTWIN_BUEHNE_ZURUECKSETZEN"] = ",".join(
            str(s) for s in args.zuruecksetzen
        )
    print(
        f"Einstellungen: {env['SPLATTWIN_BUEHNE_SETTINGS']}, Prior {env['SPLATTWIN_BUEHNE_PRIOR']}",
        flush=True,
    )
    r = subprocess.run(["swift", "test", "--filter", "BuehneAufnahme"], cwd=ROOT / "app" / "Kit", env=env,
                       capture_output=True, text=True, check=False)  # fmt: skip
    for line in (r.stdout + r.stderr).splitlines():
        if (
            "Buehne-Aufnahme" in line
            or "error" in line.lower()
            or "skipped" in line.lower()
        ):
            print(line)
    if r.returncode != 0:
        sys.exit("Aufnahme fehlgeschlagen")


# ---------------------------------------------------------------- rendern


class Slot:
    """Ein Platz: Person, Aufnahme, Zeitachse und Handyvideo."""

    def __init__(
        self,
        slot: str,
        person: str,
        quelle: str,
        run: str | None,
        name: str | None,
        start: float,
        end: float | None = None,
        reset: float | None = None,
        finger: str = "mano",
    ):
        d = person_dir(person)
        meta = (
            json.loads((d / "person.json").read_text())
            if (d / "person.json").exists()
            else {}
        )
        path = d / f"aufnahme-{quelle}.json"
        if not path.exists():
            sys.exit(
                f"{path} fehlt, zuerst: aufnehmen {person}"
                + (" --gvhmr" if quelle == "gvhmr" else "")
            )
        rec = json.loads(path.read_text())
        self.slot, self.person = slot, person
        self.run = run if run is not None else meta.get("run", "")
        self.name = name or meta.get("name") or person.capitalize()
        self.times = rec["frame_times"]  # Aufnahmezeit von Kamerabild i (s)
        self.frames = rec["frames"]
        self.height_offset = 0.0
        if reset is not None:
            self.frames, self.height_offset = reset_height(self.frames, reset)
        if finger == "punkte":
            self.frames = strip_hand_rot(self.frames)
        self.stats = rec.get("stats", {})
        self.first = min(round(start * FPS), len(self.times) - 1)
        # bis hierhin (exklusiv); danach bleibt der Platz in seiner letzten Haltung
        self.end = (
            len(self.times)
            if end is None
            else max(self.first + 1, min(round(end * FPS), len(self.times)))
        )
        self.video = d / "video.mp4"
        self.lag = 0  # Kamerabilder, um die das Handyvideo spaeter gezeigt wird (synchron zur Buehne)
        self.lag_info = ""
        if self.run and not (DATA / "runs" / self.run).is_dir():
            sys.exit(f"Lauf {self.run} fehlt in data/runs")

    def __len__(self) -> int:
        return self.end - self.first

    def index(self, i: int) -> int:
        """Kamerabild zu Videobild i; nach dem Ende bleibt es beim letzten (halten)."""
        return min(self.first + i, self.end - 1)

    def camera_index(self, i: int) -> int:
        """Kamerabild fuer das Handyvideo daneben: um die Verzoegerung der Buehne spaeter."""
        return max(0, self.index(i) - self.lag)


# Byte der Hoehe der Huefte im Livebild (web/src/live/protocol.ts), i16 in mm
HEIGHT_AT = 10
NO_HEIGHT = -32768


def reset_height(frames: list[dict], second: float) -> tuple[list[dict], float]:
    """Wie «Position zuruecksetzen» in der App, nachtraeglich: Die Hoehe der Huefte um diese Sekunde
    (Median einer Sekunde, aufrecht stehen) gilt als Stehen. Anders als live fuer die ganze Aufnahme, damit
    auch Buecken davor stimmt (der Bezug der App aendert sich nach dem Einmessen nicht mehr)."""
    import statistics

    def height(f: dict) -> int:
        return struct.unpack_from("<h", base64.b64decode(f["b64"]), HEIGHT_AT)[0]

    around = [height(f) for f in frames if second <= f["time"] < second + 1]
    around = [h for h in around if h != NO_HEIGHT]
    if not around:
        sys.exit(f"keine Hoehe um Sekunde {second} in der Aufnahme")
    offset = -statistics.median(around)
    out = []
    for f in frames:
        b = bytearray(base64.b64decode(f["b64"]))
        h = struct.unpack_from("<h", b, HEIGHT_AT)[0]
        if h != NO_HEIGHT:
            struct.pack_into(
                "<h", b, HEIGHT_AT, max(-32767, min(32767, round(h + offset)))
            )
        out.append({**f, "b64": base64.b64encode(bytes(b)).decode()})
    return out, offset / 1000


HAND_ROT_BYTES = 16 * 8  # Fingerwinkel je Hand am Ende des Livebilds


def strip_hand_rot(frames: list[dict]) -> list[dict]:
    """Fingerwinkel von WiLoR (MANO) weglassen: Die Buehne nimmt dann die Handpunkte von Apple Vision,
    wie live ohne Server. Die Winkel stehen am Ende des Livebilds, Flags 64 und 128."""
    out = []
    for f in frames:
        b = bytearray(base64.b64decode(f["b64"]))
        n = bool(b[1] & 64) + bool(b[1] & 128)
        if n:
            b[1] &= ~(64 | 128) & 0xFF
            b = b[: len(b) - n * HAND_ROT_BYTES]
        out.append({**f, "b64": base64.b64encode(bytes(b)).decode()})
    return out


def start_servers(folien: Path | None) -> list[subprocess.Popen]:
    """Eigener Server (eigener Datenordner: Laeufe verlinkt, eigene Folien) und Vite, der dorthin weiterleitet."""
    sdata = OUT / "_server"
    (sdata / "stage").mkdir(parents=True, exist_ok=True)
    runs = sdata / "runs"
    if not runs.exists():
        runs.symlink_to(DATA / "runs")
    pdf = sdata / "stage" / "slides.pdf"
    pdf.unlink(missing_ok=True)
    if folien:
        shutil.copyfile(folien, pdf)
    logs = OUT / "_logs"
    logs.mkdir(exist_ok=True)
    with open(logs / "server.log", "w") as log:
        server = subprocess.Popen(
            ["uv", "run", "splattwin", "serve", str(SERVER_PORT)], cwd=ROOT,
            env=dict(os.environ, SPLATTWIN_DATA=str(sdata)), stdout=log, stderr=subprocess.STDOUT,
            start_new_session=True,
        )  # fmt: skip
    with open(logs / "vite.log", "w") as log:
        vite = subprocess.Popen(
            ["npx", "vite", "--port", str(VITE_PORT), "--strictPort"], cwd=ROOT / "web",
            env=dict(os.environ, SPLATTWIN_API=f"http://127.0.0.1:{SERVER_PORT}"), stdout=log,
            stderr=subprocess.STDOUT, start_new_session=True,
        )  # fmt: skip
    procs = [server, vite]
    for url in (
        f"http://127.0.0.1:{SERVER_PORT}/api/info",
        f"http://127.0.0.1:{VITE_PORT}/buehne-video.html",
    ):
        for _ in range(120):
            try:
                urllib.request.urlopen(url, timeout=2)
                break
            except OSError:
                time.sleep(0.5)
        else:
            stop_servers(procs)
            sys.exit(f"{url} antwortet nicht (Logs in {logs})")
    return procs


def stop_servers(procs: list[subprocess.Popen]) -> None:
    for p in procs:
        try:
            os.killpg(p.pid, signal.SIGTERM)
        except ProcessLookupError:
            pass
    for p in procs:
        p.wait(timeout=10)


def label(img, text: str) -> None:
    import cv2

    for color, thick in (((0, 0, 0), 7), ((255, 255, 255), 2)):
        cv2.putText(
            img,
            text,
            (24, 54),
            cv2.FONT_HERSHEY_SIMPLEX,
            1.2,
            color,
            thick,
            cv2.LINE_AA,
        )


def open_page(pw, w: int, h: int, ruhig: bool = True, fuesse: bool = True):
    browser = pw.chromium.launch(
        channel="chrome", args=["--use-angle=metal", "--enable-gpu"]
    )
    page = browser.new_page(viewport={"width": w, "height": h}, device_scale_factor=1)
    page.on(
        "console",
        lambda m: (
            m.type in ("error", "warning") and print("Seite:", m.text, flush=True)
        ),
    )
    query = [q for q, on in (("ruhig=0", not ruhig), ("fuesse=0", not fuesse)) if on]
    page.goto(
        f"http://127.0.0.1:{VITE_PORT}/buehne-video.html"
        + ("?" + "&".join(query) if query else "")
    )
    page.wait_for_function("window.buehne?.ready", timeout=120000)
    return browser, page


def lag_corr(cams, st, win, lag: int, swap: bool) -> float:
    """Mittlere Korrelation der Armmerkmale Kamera (Bild i) gegen Buehne (Bild i + lag)."""
    import numpy as np

    n = len(st)
    rs = []
    for j in range(2):
        k = (
            1 - j if swap else j
        )  # Spiegeln: linker Arm der Person ist der rechte des Avatars
        for f in range(2):
            x, y = cams[j][f][: n - lag], st[lag:n, 2 * k + f]
            ok = np.isfinite(x) & np.isfinite(y) & win[: n - lag]
            if ok.sum() > 5 * FPS:
                rs.append(np.corrcoef(x[ok], y[ok])[0, 1])
    return float(np.mean(rs)) if rs else -1.0


def lag_file(person: str, quelle: str) -> Path:
    return person_dir(person) / f"versatz-{quelle}.json"


def measure(args: argparse.Namespace) -> None:
    """Verzoegerung Kamera -> Buehne je Person: Armhoehe im Handyvideo (MediaPipe, ohne Glaettung) gegen
    die Armhoehe des Avatars auf der Buehne, bester Versatz der Kreuzkorrelation."""
    import numpy as np
    from playwright.sync_api import sync_playwright

    procs = start_servers(None)
    try:
        with sync_playwright() as pw:
            for person in args.personen:
                s = Slot("A", person, args.quelle, None, None, 0)
                pts = person_dir(person) / "kamera-punkte.npz"
                if not pts.exists():
                    subprocess.run(["uv", "run", "python", "scripts/gvhmr-stream/mediapipe_punkte.py", str(s.video),
                                    str(pts)], cwd=ROOT, check=True)  # fmt: skip
                cam = np.load(pts)
                img, found = cam["image"], cam["found"]
                # Kamera je Arm: Hoehe der Hand ueber der Schulter und Abstand seitlich, in Rumpflaengen
                sh = img[:, [11, 12], :2].mean(1)
                hip = img[:, [23, 24], :2].mean(1)
                torso = np.maximum(np.linalg.norm(hip - sh, axis=1), 1)
                cams = []
                for shi, wri in ((11, 15), (12, 16)):
                    up = (img[:, shi, 1] - img[:, wri, 1]) / torso
                    side = np.abs(img[:, wri, 0] - img[:, shi, 0]) / torso
                    vis = found & (img[:, wri, 2] > 0.5)
                    cams.append(
                        [np.where(vis, up, np.nan), np.where(vis, side, np.nan)]
                    )
                browser, page = open_page(pw, 640, 360)
                page.evaluate("(s) => window.buehne.setup(s)",
                              {"slots": {"A": {"meta": {"name": s.name, "run": s.run}, "frames": s.frames}}})  # fmt: skip
                stage = []
                n = len(s.times)
                for k in range(0, n, 300):
                    steps = [
                        {"t": i * 1000 / FPS, "times": {"A": s.times[i] * 1000}}
                        for i in range(k, min(n, k + 300))
                    ]
                    for pr in page.evaluate("(st) => window.buehne.measure(st)", steps):
                        a = pr.get("A")
                        row = [float("nan")] * 4
                        if a:
                            for j in range(2):
                                (hx, hy), (sx, sy) = a["hand"][j], a["shoulder"][j]
                                row[2 * j : 2 * j + 2] = [hy - sy, abs(hx - sx)]
                        stage.append(row)
                browser.close()
                n = min(len(stage), len(img))
                st = np.array(stage[:n], float)
                win = np.zeros(n, bool)
                win[s.first : min(n, round(args.bis * FPS) if args.bis else n)] = True
                if args.ab:
                    win[: round(args.ab * FPS)] = False

                best = max(((lag, sw, lag_corr(cams, st, win, lag, sw)) for lag in range(int(3 * FPS)) for sw in (False, True)),
                           key=lambda q: q[2])  # fmt: skip
                best = (best[0], best[2])
                info = {
                    "lag_frames": best[0],
                    "lag_s": best[0] / FPS,
                    "corr": round(best[1], 3),
                }
                lag_file(person, args.quelle).write_text(json.dumps(info) + "\n")
                print(
                    f"{person} ({args.quelle}): Buehne {info['lag_s']:.2f} s hinter der Kamera, r = {info['corr']}"
                )
    finally:
        stop_servers(procs)


def render(args: argparse.Namespace) -> None:
    import cv2
    import numpy as np
    from playwright.sync_api import sync_playwright

    if not args.a and not args.b:
        sys.exit("mindestens --a oder --b")
    slots = []
    if args.a:
        slots.append(
            Slot(
                "A",
                args.a,
                args.quelle,
                args.lauf_a,
                args.name_a,
                args.ab_a,
                args.bis_a,
                args.zuruecksetzen_a,
                args.finger_a,
            )
        )
    if args.b:
        slots.append(
            Slot(
                "B",
                args.b,
                args.quelle,
                args.lauf_b,
                args.name_b,
                args.ab_b,
                args.bis_b,
                args.zuruecksetzen_b,
                args.finger_b,
            )
        )
    for s in slots:
        if args.versatz == "auto":
            f = lag_file(s.person, args.quelle)
            if f.exists():
                s.lag = json.loads(f.read_text())["lag_frames"]
                s.lag_info = "gemessen"
            else:
                print(f"{f} fehlt (messen {s.person}), Handyvideo ohne Versatz")
        else:
            s.lag = round(float(args.versatz) * FPS)
            s.lag_info = "von Hand"
    n = (
        min(len(s) for s in slots)
        if args.kuerzer == "schneiden"
        else max(len(s) for s in slots)
    )
    if args.sekunden:
        n = min(n, int(args.sekunden * FPS))
    stem = "buehne-" + "-".join(s.person for s in slots) + f"-{args.quelle}"
    out = Path(args.out) if args.out else OUT / f"{stem}.mp4"
    out_cam = out.with_name(out.stem + "-mit-kamera.mp4")
    out.parent.mkdir(parents=True, exist_ok=True)

    w, h = STAGE_SIZE
    if args.ansicht == "nah" and len(slots) == 2:
        w = (
            args.breite or 2560
        )  # zwei Plaetze 7 m auseinander: breiteres Bild, damit die Avatare gross sind
    elif args.breite:
        w = args.breite
    caps = {s.slot: cv2.VideoCapture(str(s.video)) for s in slots}
    cam_w = {}
    for s in slots:
        vw, vh = (
            caps[s.slot].get(cv2.CAP_PROP_FRAME_WIDTH),
            caps[s.slot].get(cv2.CAP_PROP_FRAME_HEIGHT),
        )
        cam_w[s.slot] = round(vw * h / vh / 2) * 2
        caps[s.slot].set(cv2.CAP_PROP_POS_FRAMES, s.camera_index(0))
    total_w = w + sum(cam_w.values())

    def ffmpeg(path: Path, width: int) -> subprocess.Popen:
        return subprocess.Popen(
            ["ffmpeg", "-y", "-loglevel", "error", "-f", "rawvideo", "-pix_fmt", "bgr24", "-s", f"{width}x{h}",
             "-r", str(FPS), "-i", "-", "-c:v", "libx264", "-pix_fmt", "yuv420p", "-crf", "20",
             "-movflags", "+faststart", str(path)],
            stdin=subprocess.PIPE,
        )  # fmt: skip

    folien = Path(args.folien).expanduser().resolve() if args.folien else None
    procs = start_servers(folien)
    ff = ffmpeg(out, w)
    ff_cam = ffmpeg(out_cam, total_w)
    try:
        with sync_playwright() as pw:
            browser, page = open_page(
                pw, w, h, ruhig=not args.ohne_ruhig, fuesse=not args.ohne_fuesse
            )
            # Livebilder auf der Zeitachse ihrer Aufnahme; Bilder vor dem Start kommen beim ersten Rendern an
            setup = {
                "slots": {
                    s.slot: {
                        "meta": {"name": s.name, "run": s.run},
                        "frames": s.frames,
                        "window": [s.times[s.first], s.times[s.end - 1]],
                    }
                    for s in slots
                },
                "view": "publikum"
                if args.ansicht in ("nah", "haende")
                else args.ansicht,
                "zoom": args.ansicht == "nah",
                "hands": "A" if args.ansicht == "haende" else None,
                "slides": {"doc": str(int(time.time())), "page": args.folie}
                if folien
                else None,
            }
            counts = page.evaluate("(s) => window.buehne.setup(s)", setup)
            print(f"Livebilder auf der Buehne: {counts}", flush=True)
            last, pos = {}, {sl.slot: sl.camera_index(0) - 1 for sl in slots}
            for i in range(n):
                times = {s.slot: s.times[s.index(i)] * 1000 for s in slots}
                page.evaluate(
                    "([t, times]) => window.buehne.render(t, times)",
                    [i * 1000 / FPS, times],
                )
                shot = page.screenshot(type="jpeg", quality=92)
                stage = cv2.imdecode(np.frombuffer(shot, np.uint8), cv2.IMREAD_COLOR)
                if stage.shape[:2] != (h, w):
                    stage = cv2.resize(stage, (w, h))
                ff.stdin.write(stage.tobytes())
                cams = {}
                for s in slots:
                    # Handyvideo der Reihe nach lesen bis zum Bild, das jetzt dran ist (um lag spaeter)
                    while pos[s.slot] < s.camera_index(i):
                        ok, img = caps[s.slot].read()
                        pos[s.slot] += 1
                        if ok:
                            last[s.slot] = img
                    cam_img = last.get(s.slot)
                    cam = (
                        cv2.resize(cam_img, (cam_w[s.slot], h))
                        if cam_img is not None
                        else np.zeros((h, cam_w[s.slot], 3), np.uint8)
                    )
                    label(cam, f"Kamera {s.name}")
                    cams[s.slot] = cam
                row = (
                    ([cams["A"]] if "A" in cams else [])
                    + [stage]
                    + ([cams["B"]] if "B" in cams else [])
                )
                ff_cam.stdin.write(np.hstack(row).tobytes())
                if i % 150 == 0:
                    print(f"Bild {i}/{n}", flush=True)
            browser.close()
    finally:
        for f in (ff, ff_cam):
            f.stdin.close()
            f.wait()
        stop_servers(procs)
    print(f"{out}\n{out_cam}\n{n} Bilder, {n / FPS:.1f} s")
    for s in slots:
        print(
            f"Platz {s.slot}: {s.name}, Lauf {s.run or 'Roboter'}, {args.quelle}: {s.stats}"
        )
        print(
            f"  Handyvideo {s.lag / FPS:.2f} s spaeter ({s.lag_info or 'ohne Versatz'})"
        )
        if s.height_offset:
            print(
                f"  Hoehe der Huefte um {s.height_offset * 100:+.1f} cm (zuruecksetzen)"
            )


def main() -> None:
    p = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    sub = p.add_subparsers(dest="cmd", required=True)

    a = sub.add_parser("vorbereiten", help="Handyvideo aufrecht, SDR, 30 fps")
    a.add_argument("person")
    a.add_argument("video")
    a.add_argument(
        "--name", help="Name auf der Buehne (Standard: Person gross geschrieben)"
    )
    a.add_argument("--lauf", help="Avatar-Lauf in data/runs")
    a.set_defaults(func=prepare)

    a = sub.add_parser("aufnehmen", help="Livebilder wie in der App")
    a.add_argument("person")
    a.add_argument(
        "--gvhmr",
        action="store_true",
        help="auch mit GVHMR und WiLoR (Pod und Tunnel laufen)",
    )
    a.add_argument(
        "--delay", type=int, default=10, help="Verzoegerung von GVHMR in Bildern"
    )
    a.add_argument(
        "--lauf", help="Avatar-Lauf fuer die Knochenlaengen (Standard aus person.json)"
    )
    a.add_argument(
        "--zuruecksetzen",
        type=float,
        nargs="*",
        help="Sekunden, zu denen wie in der App «Position zuruecksetzen» gedrueckt wird (aufrecht stehen)",
    )
    a.add_argument("--sekunden", type=float, help="nur so viele Sekunden")
    a.set_defaults(func=record)

    a = sub.add_parser("rendern", help="Buehne als Video")
    a.add_argument("--a", help="Person auf Platz A")
    a.add_argument("--b", help="Person auf Platz B")
    a.add_argument("--quelle", choices=["mediapipe", "gvhmr"], default="mediapipe")
    a.add_argument(
        "--lauf-a", help="Avatar-Lauf fuer Platz A (Standard aus person.json)"
    )
    a.add_argument("--lauf-b", help="Avatar-Lauf fuer Platz B")
    a.add_argument("--name-a")
    a.add_argument("--name-b")
    a.add_argument(
        "--ab-a", type=float, default=0, help="Video von A erst ab dieser Sekunde"
    )
    a.add_argument(
        "--ab-b", type=float, default=0, help="Video von B erst ab dieser Sekunde"
    )
    a.add_argument("--bis-a", type=float, help="Video von A nur bis zu dieser Sekunde")
    a.add_argument("--bis-b", type=float, help="Video von B nur bis zu dieser Sekunde")
    for sl in ("a", "b"):
        a.add_argument(f"--finger-{sl}", choices=["mano", "punkte"], default="mano",
                       help="mano: Fingerwinkel von WiLoR (wie aufgenommen), punkte: ohne sie, Handpunkte von "
                            "Apple Vision wie live ohne Server")  # fmt: skip
        a.add_argument(f"--zuruecksetzen-{sl}", type=float, metavar="SEK",
                       help=f"Hoehe von {sl.upper()} wie «Position zuruecksetzen» zu dieser Sekunde (aufrecht "
                            "stehen), fuer die ganze Aufnahme, ohne neu aufzunehmen")  # fmt: skip
    a.add_argument("--kuerzer", choices=["halten", "schneiden"], default="halten",
                   help="kuerzere Aufnahme: letzte Haltung halten oder Video dort beenden")  # fmt: skip
    a.add_argument("--folien", help="Folien als PDF (Standard: Platzhalter der Buehne)")
    a.add_argument("--folie", type=int, default=1, help="Seite der Folien")
    a.add_argument(
        "--ansicht",
        default="nah",
        choices=["nah", "haende", "publikum", "buehne", "folie", "A", "B"],
        help="nah: feste Kamera eng um die Presenter (Standard), haende: ganz nah an Oberkoerper und Haende von A, sonst wie die Tasten der Buehne",
    )
    a.add_argument("--breite", type=int,
                   help="Breite der Buehne in px bei 1080 Hoehe (Standard 1920, mit nah und zwei Plaetzen 2560)")  # fmt: skip
    a.add_argument("--versatz", default="auto",
                   help="Handyvideo so viele s spaeter zeigen, synchron zur Buehne; auto: aus messen")  # fmt: skip
    a.add_argument("--ohne-ruhig", action="store_true",
                   help="Standort ohne core/root-hold (zum Vergleich)")  # fmt: skip
    a.add_argument("--ohne-fuesse", action="store_true",
                   help="Fuesse nicht festhalten (core/foot-plant), zum Vergleich")  # fmt: skip
    a.add_argument(
        "--sekunden", type=float, help="nur so viele Sekunden (zum Ausprobieren)"
    )
    a.add_argument(
        "--out", help="Ausgabe (Standard data/buehne-video/buehne-<personen>.mp4)"
    )
    a.set_defaults(func=render)

    a = sub.add_parser("messen", help="Verzoegerung Kamera -> Buehne je Person messen")
    a.add_argument("personen", nargs="+")
    a.add_argument(
        "--ab",
        type=float,
        help="nur ab dieser Sekunde vergleichen (Person steht im Bild)",
    )
    a.add_argument("--bis", type=float, help="nur bis zu dieser Sekunde vergleichen")
    a.add_argument("--quelle", choices=["mediapipe", "gvhmr"], default="gvhmr")
    a.set_defaults(func=measure)

    args = p.parse_args()
    args.func(args)


if __name__ == "__main__":
    main()
