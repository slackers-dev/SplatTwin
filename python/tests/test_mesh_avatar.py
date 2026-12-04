import json
import struct

import numpy as np
import pytest

from splattwin import contracts
from splattwin.io.glb import read_glb
from splattwin.pipeline import mesh_avatar

# Kleines Skelett wie von Avaturn: [Knochen, Elternknochen, Ort in der Welt in Metern]
SKELETON = [
    ("Hips", None, (0, 0.95, 0)), ("Spine", "Hips", (0, 1.1, 0)), ("Head", "Spine", (0, 1.6, 0)),
    ("LeftArm", "Spine", (0.2, 1.5, 0)), ("LeftForeArm", "LeftArm", (0.45, 1.5, 0)),
    ("LeftHand", "LeftForeArm", (0.7, 1.5, 0)), ("RightArm", "Spine", (-0.2, 1.5, 0)),
    ("RightForeArm", "RightArm", (-0.45, 1.5, 0)), ("RightHand", "RightForeArm", (-0.7, 1.5, 0)),
    ("LeftUpLeg", "Hips", (0.09, 0.9, 0)), ("LeftLeg", "LeftUpLeg", (0.09, 0.5, 0)),
    ("LeftFoot", "LeftLeg", (0.09, 0.1, 0)), ("RightUpLeg", "Hips", (-0.09, 0.9, 0)),
    ("RightLeg", "RightUpLeg", (-0.09, 0.5, 0)), ("RightFoot", "RightLeg", (-0.09, 0.1, 0)),
]  # fmt: skip
# Punkte des Koerpers: [Ort, Knochen]. Am Kopf: Nase vorne, Ohren aussen, dazu Scheitel und Hinterkopf.
BODY = [
    ((0, 1.7, 0.11), "Head"), ((0.09, 1.72, -0.04), "Head"), ((-0.09, 1.72, -0.04), "Head"),
    ((0, 1.84, 0), "Head"), ((0, 1.7, -0.12), "Head"),
    ((0.3, 1.5, 0.2), "LeftArm"), ((0.09, 0, 0.05), "LeftFoot"), ((-0.09, 0, 0.05), "RightFoot"),
]  # fmt: skip
# Haare ragen seitlich ueber die Ohren hinaus und duerfen nicht als Ohr gelten.
HAIR = [((0.14, 1.8, 0), "Head"), ((-0.14, 1.8, 0), "Head"), ((0, 1.9, 0), "Head")]


def make_glb(path, *, scale=1.0, prefix="", morphs=()):
    """Schreibt ein GLB mit Skelett und zwei Netzen. scale: Massstab der Armatur (Mixamo: 0.01)."""
    names = [n for n, _, _ in SKELETON]
    world = {n: np.array(p, float) for n, _, p in SKELETON}
    blob, views, accessors = bytearray(), [], []

    def accessor(array, component, kind):
        data = np.ascontiguousarray(array).tobytes()
        views.append({"buffer": 0, "byteOffset": len(blob), "byteLength": len(data)})
        accessors.append({"bufferView": len(views) - 1, "componentType": component, "count": len(array), "type": kind})
        blob.extend(data + b"\0" * (-len(data) % 4))
        return len(accessors) - 1

    # Punkte und Knochen stehen in den Einheiten der Armatur, erst deren Massstab macht Meter daraus.
    nodes = []
    for name, parent, _ in SKELETON:
        offset = (world[name] - (world[parent] if parent else 0)) / scale
        children = [names.index(n) for n, p, _ in SKELETON if p == name]
        node = {"name": prefix + name, "translation": offset.tolist()}
        nodes.append({**node, "children": children} if children else node)
    inverse = np.tile(np.eye(4, dtype=np.float32), (len(names), 1, 1))
    for i, name in enumerate(names):
        inverse[i, 3, :3] = -world[name] / scale  # spaltenweise: die Verschiebung steht in der letzten Zeile
    skin = {"joints": list(range(len(names))), "inverseBindMatrices": accessor(inverse.reshape(-1, 16), 5126, "MAT4")}

    meshes = []
    for mesh_name, points in (("body", BODY), ("hair", HAIR)):
        joints = np.zeros((len(points), 4), np.uint8)
        joints[:, 0] = [names.index(bone) for _, bone in points]
        weights = np.zeros((len(points), 4), np.float32)
        weights[:, 0] = 1
        attributes = {
            "POSITION": accessor(np.array([p for p, _ in points], np.float32) / scale, 5126, "VEC3"),
            "JOINTS_0": accessor(joints, 5121, "VEC4"),
            "WEIGHTS_0": accessor(weights, 5126, "VEC4"),
        }
        mesh = {"name": mesh_name, "primitives": [{"attributes": attributes}]}
        if morphs and mesh_name == "body":
            mesh["extras"] = {"targetNames": list(morphs)}
        meshes.append(mesh)
        nodes.append({"name": mesh_name, "mesh": len(meshes) - 1, "skin": 0})
    nodes.append({"name": "Armature", "scale": [scale] * 3, "children": [0, len(nodes) - 2, len(nodes) - 1]})

    doc = {
        "asset": {"version": "2.0", "generator": "Test"},
        "scenes": [{"nodes": [len(nodes) - 1]}],
        "nodes": nodes,
        "skins": [skin],
        "meshes": meshes,
        "accessors": accessors,
        "bufferViews": views,
        "buffers": [{"byteLength": len(blob)}],
    }
    text = json.dumps(doc).encode()
    text += b" " * (-len(text) % 4)
    chunks = struct.pack("<II", len(text), 0x4E4F534A) + text + struct.pack("<II", len(blob), 0x004E4942) + bytes(blob)
    path.write_bytes(struct.pack("<4sII", b"glTF", 2, 12 + len(chunks)) + chunks)
    return path


@pytest.mark.parametrize("scale,prefix", [(1.0, ""), (0.01, "mixamorig:")])
def test_glb_gives_skeleton_and_meshes_in_metres(tmp_path, scale, prefix):
    glb = read_glb(make_glb(tmp_path / "a.glb", scale=scale, prefix=prefix, morphs=["jawOpen", "mouthSmileLeft"]))
    assert glb.generator == "Test"
    assert np.allclose(glb.joints[prefix + "LeftHand"], [0.7, 1.5, 0], atol=1e-6)
    body, hair = glb.meshes
    assert np.allclose(body.positions, [p for p, _ in BODY], atol=1e-6)  # Ruhehaltung, in Metern
    assert body.joints[0] == prefix + "Head" and body.joints[-1] == prefix + "RightFoot"
    assert body.morphs == ["jawOpen", "mouthSmileLeft"] and hair.morphs == []


def test_avatar_becomes_a_run_with_rig(tmp_path, capsys):
    source = make_glb(tmp_path / "kevin.glb", scale=0.01, prefix="mixamorig:")
    run_dir = tmp_path / "runs" / "avaturn-test"
    mesh_avatar.run(source, run_dir)

    assert (run_dir / "avatar.glb").read_bytes() == source.read_bytes()
    rig = contracts.read(run_dir / "rig.json", "run-rig")
    joints = rig["joints"]
    # Gelenke des Skeletts
    assert joints["lSh"] == [0.2, 1.5, 0.0] and joints["rWr"] == [-0.7, 1.5, 0.0]
    assert joints["lHip"] == [0.09, 0.9, 0.0] and joints["rAn"] == [-0.09, 0.1, 0.0]
    # Nase und Ohren vom Koerper, nicht von den Haaren
    assert joints["nose"] == [0.0, 1.7, 0.11]
    assert joints["lEar"] == [0.09, 1.72, -0.04] and joints["rEar"] == [-0.09, 1.72, -0.04]
    # Alles, was die Koerperregeln der Mac-App brauchen (BodyProportions.ratios)
    needed = "lEar rEar lSh rSh lEl rEl lWr rWr lHip rHip lKn rKn lAn rAn"
    assert set(needed.split()) <= set(joints)
    out = capsys.readouterr().out
    assert "Blendshapes: keine" in out and "viewer.html?run=avaturn-test" in out


def test_blendshapes_are_reported(tmp_path, capsys):
    mesh_avatar.run(make_glb(tmp_path / "a.glb", morphs=["jawOpen", "mouthSmileLeft"]), tmp_path / "run")
    assert "Blendshapes: 2 (mit jawOpen)" in capsys.readouterr().out


def test_missing_bones_are_named(tmp_path, monkeypatch):
    without = [s for s in SKELETON if "LeftForeArm" not in s[:2]]
    monkeypatch.setattr("test_mesh_avatar.SKELETON", without)
    with pytest.raises(SystemExit, match="LeftForeArm, LeftHand"):
        mesh_avatar.run(make_glb(tmp_path / "a.glb"), tmp_path / "run")
    assert not (tmp_path / "run").exists()
