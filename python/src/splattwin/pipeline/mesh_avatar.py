"""Legt einen Mesh-Avatar (GLB mit Skelett wie bei Mixamo, z. B. von Avaturn) als Lauf ab.

Kopiert das GLB als avatar.glb in den Lauf: Buehne und Viewer zeigen dann dieses Netz statt eines
Splats. Dazu entsteht rig.json aus dem Skelett, damit die Koerperregeln der Mac-App die Proportionen
des Avatars kennen. Schultern, Ellbogen, Handgelenke, Hueften, Knie und Knoechel sind die Gelenke des
Skeletts. Nase und Ohren haben keinen Knochen: sie kommen vom Netz (vorderster Punkt des Kopfes und
die beiden aeussersten).

Aufruf:  splattwin avatar <datei.glb> <lauf>
"""

import re
import shutil
import sys
from pathlib import Path

import numpy as np

from splattwin import contracts
from splattwin.io.glb import Glb, read_glb

MESH_FILE = "avatar.glb"
# Gelenk in rig.json (contracts/run-rig) -> Knochen, der an diesem Gelenk beginnt
BONES = {
    "lSh": "LeftArm", "rSh": "RightArm", "lEl": "LeftForeArm", "rEl": "RightForeArm",
    "lWr": "LeftHand", "rWr": "RightHand", "lHip": "LeftUpLeg", "rHip": "RightUpLeg",
    "lKn": "LeftLeg", "rKn": "RightLeg", "lAn": "LeftFoot", "rAn": "RightFoot",
}  # fmt: skip


def bone_name(name: str) -> str:
    """Name ohne das Praefix von Mixamo, wie im Retargeter der Buehne."""
    return re.sub(r"^mixamorig:?", "", name)


def rig_joints(glb: Glb) -> dict[str, list[float]]:
    """Gelenke fuer rig.json in der Ruhehaltung des GLB."""
    skeleton = {bone_name(name): p for name, p in glb.joints.items()}
    missing = [bone for bone in [*BONES.values(), "Head"] if bone not in skeleton]
    if missing:
        sys.exit("Knochen fehlen im GLB (Namen wie bei Mixamo erwartet): " + ", ".join(missing))
    joints = {key: skeleton[bone] for key, bone in BONES.items()}

    # Kopf: Punkte des Koerpers (das hoechste Netz, also ohne Haare und Kleider), die am Kopf haengen.
    body = max(glb.meshes, key=lambda m: np.ptp(m.positions[:, 1]), default=None)
    head = body.positions[[bone_name(j) == "Head" for j in body.joints]] if body and body.joints else np.empty((0, 3))
    if len(head) >= 3:
        joints["nose"] = head[head[:, 2].argmax()]
        joints["lEar"] = head[head[:, 0].argmax()]
        joints["rEar"] = head[head[:, 0].argmin()]
    return {key: [round(float(x), 4) for x in p] for key, p in joints.items()}


def describe(glb: Glb) -> list[str]:
    """Was im GLB steckt, fuer die Ausgabe."""
    points = np.vstack([m.positions for m in glb.meshes]) if glb.meshes else np.zeros((1, 3))
    morphs = sorted({name for m in glb.meshes for name in m.morphs})
    jaw = "mit jawOpen" if "jawOpen" in morphs else "ohne jawOpen: der Mund bleibt zu"
    megabytes = sum(size for _, size in glb.textures) / 1e6
    return [
        f"Erzeugt von: {glb.generator or 'unbekannt'}",
        f"Skelett:     {len(glb.joints)} Knochen",
        f"Netze:       {len(glb.meshes)} mit {len(points)} Punkten, Hoehe {np.ptp(points[:, 1]):.2f} m",
        f"Blendshapes: {len(morphs)} ({jaw})" if morphs else "Blendshapes: keine (der Mund bleibt zu)",
        f"Texturen:    {len(glb.textures)}, zusammen {megabytes:.1f} MB",
        f"Animationen: {', '.join(glb.animations) or 'keine'}",
    ]


def run(source: Path, run_dir: Path) -> None:
    if not source.is_file():
        sys.exit(f"Datei nicht gefunden: {source}")
    glb = read_glb(source)
    joints = rig_joints(glb)
    run_dir.mkdir(parents=True, exist_ok=True)
    if source.resolve() != (run_dir / MESH_FILE).resolve():
        shutil.copy(source, run_dir / MESH_FILE)
    # source bleibt leer: die Gelenke sind weder trianguliert noch aus einem Bild.
    contracts.write(run_dir / "rig.json", "run-rig", {"joints": joints, "source": {}})
    print("\n".join(describe(glb)))
    for key, p in joints.items():
        print(f"{key:5s} x={p[0]:+.2f} y={p[1]:+.2f} z={p[2]:+.2f}")
    print(f"\nFertig: {run_dir / MESH_FILE}")
    print(f"Ansehen: viewer.html?run={run_dir.name}")
