"""GLB lesen (glTF 2.0 in einer Datei): Skelett, Netze in der Ruhehaltung, Blendshapes, Texturen.

Nur was das Projekt braucht, um einen Mesh-Avatar zu untersuchen, ohne Bibliothek. Orte in der Welt
des GLB (bei glTF: Meter, y oben, Blick nach +z).
"""

import json
import struct
from dataclasses import dataclass
from pathlib import Path

import numpy as np

_JSON, _BIN = 0x4E4F534A, 0x004E4942
_DTYPES = {5120: np.int8, 5121: np.uint8, 5122: np.int16, 5123: np.uint16, 5125: np.uint32, 5126: np.float32}
_WIDTHS = {"SCALAR": 1, "VEC2": 2, "VEC3": 3, "VEC4": 4, "MAT4": 16}


@dataclass
class Mesh:
    """Ein Netz in der Ruhehaltung: Punkte in der Welt und je Punkt das Gelenk mit dem groessten Gewicht."""

    name: str
    positions: np.ndarray  # (n, 3)
    joints: list[str]  # Name des staerksten Gelenks je Punkt, leer ohne Skelett
    morphs: list[str]  # Namen der Blendshapes


@dataclass
class Glb:
    generator: str
    joints: dict[str, np.ndarray]  # Gelenke des Skeletts: Name -> Ort in der Welt
    meshes: list[Mesh]
    textures: list[tuple[str, int]]  # Art (image/jpeg, ...) und Groesse in Bytes
    animations: list[str]


def _chunks(data: bytes) -> tuple[dict, bytes]:
    magic, _version, length = struct.unpack_from("<4sII", data)
    if magic != b"glTF":
        raise ValueError("keine GLB-Datei")
    doc, blob, at = None, b"", 12
    while at < length:
        size, kind = struct.unpack_from("<II", data, at)
        chunk = data[at + 8 : at + 8 + size]
        if kind == _JSON:
            doc = json.loads(chunk)
        elif kind == _BIN:
            blob = chunk
        at += 8 + size
    if doc is None:
        raise ValueError("GLB ohne JSON-Teil")
    return doc, blob


def _accessor(doc: dict, blob: bytes, index: int) -> np.ndarray:
    acc = doc["accessors"][index]
    view = doc["bufferViews"][acc["bufferView"]]
    dtype, width = np.dtype(_DTYPES[acc["componentType"]]), _WIDTHS[acc["type"]]
    start = view.get("byteOffset", 0) + acc.get("byteOffset", 0)
    row = dtype.itemsize * width
    stride = view.get("byteStride") or row
    raw = np.frombuffer(blob, np.uint8, stride * (acc["count"] - 1) + row, start)
    rows = np.lib.stride_tricks.as_strided(raw, (acc["count"], row), (stride, 1))
    out = np.ascontiguousarray(rows).view(dtype).reshape(acc["count"], width).astype(np.float64)
    return out / np.iinfo(dtype).max if acc.get("normalized") else out


def _local(node: dict) -> np.ndarray:
    if "matrix" in node:
        return np.array(node["matrix"], np.float64).reshape(4, 4).T  # glTF speichert spaltenweise
    x, y, z, w = node.get("rotation", [0, 0, 0, 1])
    R = np.array(
        [
            [1 - 2 * (y * y + z * z), 2 * (x * y - z * w), 2 * (x * z + y * w)],
            [2 * (x * y + z * w), 1 - 2 * (x * x + z * z), 2 * (y * z - x * w)],
            [2 * (x * z - y * w), 2 * (y * z + x * w), 1 - 2 * (x * x + y * y)],
        ]
    )
    M = np.eye(4)
    M[:3, :3] = R * np.array(node.get("scale", [1, 1, 1]))
    M[:3, 3] = node.get("translation", [0, 0, 0])
    return M


def _world(doc: dict) -> list[np.ndarray]:
    nodes = doc.get("nodes", [])
    parent = {child: i for i, node in enumerate(nodes) for child in node.get("children", [])}
    done: dict[int, np.ndarray] = {}

    def world(i: int) -> np.ndarray:
        if i not in done:
            done[i] = world(parent[i]) @ _local(nodes[i]) if i in parent else _local(nodes[i])
        return done[i]

    return [world(i) for i in range(len(nodes))]


def read_glb(path: Path) -> Glb:
    doc, blob = _chunks(Path(path).read_bytes())
    nodes, world = doc.get("nodes", []), _world(doc)
    name = lambda i: nodes[i].get("name", f"node{i}")  # noqa: E731

    joints: dict[str, np.ndarray] = {}
    for skin in doc.get("skins", []):
        for j in skin["joints"]:
            joints.setdefault(name(j), world[j][:3, 3])

    meshes = []
    for i, node in enumerate(nodes):
        if "mesh" not in node:
            continue
        mesh = doc["meshes"][node["mesh"]]
        skin = doc["skins"][node["skin"]] if "skin" in node else None
        # Ruhehaltung: jeder Punkt mit seinen Gelenken verschoben (Gelenk in der Welt mal Bindematrix).
        bind = None
        if skin:
            inverse = _accessor(doc, blob, skin["inverseBindMatrices"]).reshape(-1, 4, 4).transpose(0, 2, 1)
            bind = np.array([world[j] for j in skin["joints"]]) @ inverse
        positions, strongest = [], []
        for prim in mesh["primitives"]:
            attrs = prim["attributes"]
            p = np.c_[_accessor(doc, blob, attrs["POSITION"]), np.ones(doc["accessors"][attrs["POSITION"]]["count"])]
            if bind is not None and "JOINTS_0" in attrs:
                J = _accessor(doc, blob, attrs["JOINTS_0"]).astype(int)
                W = _accessor(doc, blob, attrs["WEIGHTS_0"])
                W = W / np.maximum(W.sum(1, keepdims=True), 1e-9)
                p = np.einsum("nk,nkij,nj->ni", W, bind[J], p)
                strongest += [name(skin["joints"][j]) for j in J[np.arange(len(J)), W.argmax(1)]]
            else:
                p = p @ world[i].T
            positions.append(p[:, :3])
        if positions:
            morphs = (mesh.get("extras") or {}).get("targetNames") or []
            meshes.append(Mesh(mesh.get("name", name(i)), np.vstack(positions), strongest, list(morphs)))

    textures = []
    for image in doc.get("images", []):
        view = doc["bufferViews"][image["bufferView"]] if "bufferView" in image else None
        textures.append((image.get("mimeType", "extern"), view["byteLength"] if view else 0))
    animations = [a.get("name", "") for a in doc.get("animations", [])]
    return Glb(doc.get("asset", {}).get("generator", ""), joints, meshes, textures, animations)
