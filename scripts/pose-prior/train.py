"""Posen-Prior fuer das Tracking der Mac-App aus der CMU Motion Capture Database (Entscheidung 0015).

Liest alle ASF/AMC-Aufnahmen, rechnet die Gelenke per Vorwaertskinematik, nimmt pro Bild die
Richtungen von Hals, Oberarmen, Unterarmen, Oberschenkeln und Unterschenkeln im Rumpfsystem (wie
torsoBasis in der App: x links der Person, y oben, z vorne) und lernt darauf ein Gauss-Mischmodell.
Jedes Bild auch gespiegelt (links <-> rechts), damit der Prior symmetrisch ist.

    python train.py <ordner mit asf/amc> <ziel.json> [--components 32] [--step 8]

Ausgabe (JSON, liest PosePrior.swift): bones (Reihenfolge), weights, means, precisions (inverse
Kovarianzen, zeilenweise) und logdets (log det der Kovarianzen).
"""

import argparse
import json
import math
from pathlib import Path

import numpy as np
from sklearn.mixture import GaussianMixture

# Knochen in derselben Reihenfolge wie Bone.allCases in BodyConstraints.swift
BONES = [
    "neck",
    "lUpperArm",
    "rUpperArm",
    "lForearm",
    "rForearm",
    "lThigh",
    "rThigh",
    "lShin",
    "rShin",
]
MIRROR = [0, 2, 1, 4, 3, 6, 5, 8, 7]


# MARK: ASF/AMC


def _rot(axis: str, deg: float) -> np.ndarray:
    a = math.radians(deg)
    c, s = math.cos(a), math.sin(a)
    if axis == "x":
        return np.array([[1, 0, 0], [0, c, -s], [0, s, c]])
    if axis == "y":
        return np.array([[c, 0, s], [0, 1, 0], [-s, 0, c]])
    return np.array([[c, -s, 0], [s, c, 0], [0, 0, 1]])


def _euler(angles: list[float], order: str) -> np.ndarray:
    """Drehung aus Winkeln in der Reihenfolge der ASF (z.B. "xyz": erst um x, dann y, dann z)."""
    R = np.eye(3)
    for axis, deg in zip(order, angles):
        R = _rot(axis, deg) @ R
    return R


def parse_asf(path: Path) -> dict:
    lines = path.read_text(errors="ignore").splitlines()
    bones: dict[str, dict] = {}
    hierarchy: dict[str, list[str]] = {}
    root_order = ["TX", "TY", "TZ", "RX", "RY", "RZ"]
    root_axis = "xyz"
    i = 0
    section = None
    while i < len(lines):
        line = lines[i].strip()
        if line.startswith(":"):
            section = line.split()[0]
            i += 1
            continue
        if section == ":root":
            parts = line.split()
            if parts and parts[0] == "order":
                root_order = [p.upper() for p in parts[1:]]
            if parts and parts[0] == "axis":
                root_axis = parts[1].lower()
        if section == ":bonedata" and line == "begin":
            bone: dict = {
                "dof": [],
                "axis": np.eye(3),
                "dir": np.zeros(3),
                "length": 0.0,
            }
            i += 1
            while lines[i].strip() != "end":
                parts = lines[i].split()
                key = parts[0]
                if key == "name":
                    bone["name"] = parts[1]
                elif key == "direction":
                    bone["dir"] = np.array([float(v) for v in parts[1:4]])
                elif key == "length":
                    bone["length"] = float(parts[1])
                elif key == "axis":
                    angles = [float(v) for v in parts[1:4]]
                    bone["axis"] = _euler(angles, parts[4].lower())
                elif key == "dof":
                    bone["dof"] = [p.lower() for p in parts[1:]]
                i += 1
            bones[bone["name"]] = bone
        if section == ":hierarchy" and line not in ("begin", "end") and line:
            parts = line.split()
            hierarchy[parts[0]] = parts[1:]
        i += 1
    return {
        "bones": bones,
        "hierarchy": hierarchy,
        "root_order": root_order,
        "root_axis": root_axis,
    }


def parse_amc(path: Path) -> list[dict[str, list[float]]]:
    frames: list[dict[str, list[float]]] = []
    current: dict[str, list[float]] | None = None
    for line in path.read_text(errors="ignore").splitlines():
        line = line.strip()
        if not line or line.startswith(("#", ":")):
            continue
        parts = line.split()
        if len(parts) == 1 and parts[0].isdigit():
            current = {}
            frames.append(current)
        elif current is not None:
            current[parts[0]] = [float(v) for v in parts[1:]]
    return frames


def joints(skel: dict, frame: dict[str, list[float]]) -> dict[str, np.ndarray]:
    """Endpunkte aller Knochen (Weltkoordinaten der ASF), dazu 'root'."""
    out: dict[str, np.ndarray] = {}
    rootv = frame.get("root", [0] * 6)
    vals = dict(zip(skel["root_order"], rootv))
    R_root = _euler(
        [vals.get("RX", 0), vals.get("RY", 0), vals.get("RZ", 0)], skel["root_axis"]
    )
    out["root"] = np.array([vals.get("TX", 0), vals.get("TY", 0), vals.get("TZ", 0)])
    rot = {"root": R_root}
    stack = ["root"]
    while stack:
        parent = stack.pop()
        for child in skel["hierarchy"].get(parent, []):
            b = skel["bones"][child]
            angles = {"rx": 0.0, "ry": 0.0, "rz": 0.0}
            for dof, v in zip(b["dof"], frame.get(child, [])):
                angles[dof] = v
            # Lokale Drehung im Achsensystem des Knochens: C * M * C^-1
            M = (
                _rot("z", angles["rz"])
                @ _rot("y", angles["ry"])
                @ _rot("x", angles["rx"])
            )
            C = b["axis"]
            R = rot[parent] @ C @ M @ C.T
            rot[child] = R
            out[child] = out[parent] + R @ (b["dir"] * b["length"])
            stack.append(child)
    return out


# MARK: Merkmale


def features(j: dict[str, np.ndarray]) -> np.ndarray | None:
    """Neun Knochenrichtungen im Rumpfsystem (x links der Person, y oben, z vorne), 27 Werte."""
    try:
        lsh, rsh = (
            j["lclavicle"],
            j["rclavicle"],
        )  # Ende des Schluesselbeins = Schultergelenk
        lhip, rhip = j["lhipjoint"], j["rhipjoint"]  # Ende = Hueftgelenk
        lel, rel = j["lhumerus"], j["rhumerus"]
        lwr, rwr = j["lradius"], j["rradius"]
        lkn, rkn = j["lfemur"], j["rfemur"]
        lan, ran = j["ltibia"], j["rtibia"]
        neck, head = j["upperneck"], j["head"]
    except KeyError:
        return None
    left = lsh - rsh
    top, bottom = (lsh + rsh) / 2, (lhip + rhip) / 2
    x = left / (np.linalg.norm(left) + 1e-9)
    f = np.cross(x, top - bottom)
    if np.linalg.norm(f) < 1e-6:
        return None
    z = f / np.linalg.norm(f)
    y = np.cross(z, x)
    basis = np.stack([x, y, z])  # Zeilen: Welt -> Rumpf
    head_center = (neck + head) / 2  # etwa auf Hoehe der Ohren
    pairs = [
        (top, head_center),
        (lsh, lel),
        (rsh, rel),
        (lel, lwr),
        (rel, rwr),
        (lhip, lkn),
        (rhip, rkn),
        (lkn, lan),
        (rkn, ran),
    ]
    out = []
    for a, b in pairs:
        d = basis @ (b - a)
        n = np.linalg.norm(d)
        if n < 1e-6:
            return None
        out.append(d / n)
    return np.concatenate(out)


def mirror(v: np.ndarray) -> np.ndarray:
    """Links und rechts tauschen: Knochen umordnen, x (links) umdrehen."""
    d = v.reshape(-1, 3)[MIRROR].copy()
    d[:, 0] *= -1
    return d.reshape(-1)


# MARK: Training


def main() -> None:
    p = argparse.ArgumentParser()
    p.add_argument("data", type=Path)
    p.add_argument("target", type=Path)
    p.add_argument("--components", type=int, default=32)
    p.add_argument(
        "--step", type=int, default=8, help="jedes n-te Bild (CMU: 120 Bilder/s)"
    )
    p.add_argument(
        "--max",
        type=int,
        default=400_000,
        help="hoechstens so viele Bilder fuers Training",
    )
    args = p.parse_args()

    samples = []
    files = 0
    for amc in sorted(args.data.rglob("*.amc")):
        subject = amc.name.split("_")[0]
        asf = amc.parent / f"{subject}.asf"
        if not asf.exists():
            continue
        skel = parse_asf(asf)
        for frame in parse_amc(amc)[:: args.step]:
            v = features(joints(skel, frame))
            if v is not None and np.all(np.isfinite(v)):
                samples.append(v)
                samples.append(mirror(v))
        files += 1
    X = np.array(samples)
    print(f"{files} Aufnahmen, {len(X)} Posen (mit Spiegelung)")
    rng = np.random.default_rng(0)
    if len(X) > args.max:
        X = X[rng.choice(len(X), args.max, replace=False)]
    test = X[: len(X) // 20]
    train = X[len(X) // 20 :]

    gmm = GaussianMixture(
        args.components,
        covariance_type="full",
        reg_covar=1e-4,
        max_iter=200,
        random_state=0,
    )
    gmm.fit(train)
    print(
        f"Log-Likelihood pro Pose: Training {gmm.score(train):.1f}, Test {gmm.score(test):.1f}"
    )

    precisions = [np.linalg.inv(c) for c in gmm.covariances_]
    logdets = [float(np.linalg.slogdet(c)[1]) for c in gmm.covariances_]

    def r(a: np.ndarray) -> list:
        return [float(f"{v:.6g}") for v in np.asarray(a).reshape(-1)]

    out = {
        "source": "CMU Graphics Lab Motion Capture Database (mocap.cs.cmu.edu), scripts/pose-prior/train.py",
        "bones": BONES,
        "dimension": int(X.shape[1]),
        "weights": r(gmm.weights_),
        "means": [r(m) for m in gmm.means_],
        "precisions": [r(m) for m in precisions],
        "logdets": [float(f"{v:.6g}") for v in logdets],
        "samples": len(train),
        "testLogLikelihood": float(f"{gmm.score(test):.4g}"),
    }
    args.target.parent.mkdir(parents=True, exist_ok=True)
    args.target.write_text(json.dumps(out, separators=(",", ":")))
    print(f"Gespeichert: {args.target} ({args.target.stat().st_size // 1024} KB)")


if __name__ == "__main__":
    main()
