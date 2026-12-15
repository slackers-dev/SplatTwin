// Gelenkwinkel von SMPL-X (GVHMR, Entscheidung 0020): Knochen drehen direkt, auch um ihre Laengsachse.
import * as THREE from "three";
import { describe, expect, it } from "vitest";
import example from "../../../contracts/examples/run-smplx.json";
import type { RunSmplx } from "../contracts";
import { LM } from "../core/landmarks";
import type { Points } from "./points";
import { Retargeter } from "./retarget";
import { buildSmplxSkeleton } from "./smplx-avatar";

// Avatar in A-Pose (Arme 30 Grad tiefer als bei SMPL-X), Blick +z, links = +x.
const POSE: Record<number, [number, number, number]> = {
  0: [0, 1.0, 0], 1: [0.06, 0.9, 0], 2: [-0.06, 0.9, 0],
  3: [0, 1.1, 0], 6: [0, 1.25, 0], 9: [0, 1.35, 0], 12: [0, 1.55, 0], 15: [0, 1.65, 0],
  4: [0.1, 0.5, 0], 5: [-0.1, 0.5, 0], 7: [0.12, 0.1, 0], 8: [-0.12, 0.1, 0],
  10: [0.12, 0.02, 0.1], 11: [-0.12, 0.02, 0.1],
  13: [0.07, 1.45, 0], 14: [-0.07, 1.45, 0], 16: [0.18, 1.45, 0], 17: [-0.18, 1.45, 0],
  18: [0.4, 1.32, 0], 19: [-0.4, 1.32, 0], 20: [0.62, 1.2, 0], 21: [-0.62, 1.2, 0],
}; // prettier-ignore

// Finger der linken Hand (25..39: Zeige-, Mittel-, Klein-, Ringfinger, Daumen, je 3 Glieder) in Verlaengerung
// des Unterarms, nebeneinander in z.
const FOREARM = new THREE.Vector3(0.22, -0.12, 0).normalize();
["Index", "Middle", "Pinky", "Ring", "Thumb"].forEach((_, f) => {
  for (let k = 0; k < 3; k++) {
    const p = new THREE.Vector3(
      0.62,
      1.2,
      [1, 0, -2, -1, 2][f]! * 0.02,
    ).addScaledVector(FOREARM, 0.08 + 0.025 * k);
    POSE[25 + f * 3 + k] = [p.x, p.y, p.z];
  }
});

function avatar() {
  const joints = (example as RunSmplx).joints.map(
    (_, i) => POSE[i] ?? [0, 1, 0],
  );
  const { root, bones } = buildSmplxSkeleton({
    ...(example as RunSmplx),
    joints: joints as RunSmplx["joints"],
  });
  root.updateMatrixWorld(true);
  return { root, bones, r: new Retargeter(root) };
}

const identity = () => Array.from({ length: 22 }, () => [0, 0, 0, 1]);
const dir = (bones: THREE.Bone[], a: number, b: number) =>
  bones[b]!.getWorldPosition(new THREE.Vector3())
    .sub(bones[a]!.getWorldPosition(new THREE.Vector3()))
    .normalize();
// Ruhehaltung von SMPL-X: linke Schulter (16) -> Ellbogen (18)
const SMPLX_UPPER_ARM = new THREE.Vector3(
  0.4151 - 0.161,
  0.3645 - 0.4367,
  -0.0703 + 0.0278,
).normalize();
// Ellbogen (18) -> Handgelenk (20)
const SMPLX_FOREARM = new THREE.Vector3(
  0.6671 - 0.4151,
  0.3877 - 0.3645,
  -0.0727 + 0.0703,
).normalize();

describe("Gelenkwinkel von SMPL-X", () => {
  it("stellt einen Avatar in A-Pose in die Ruhehaltung von SMPL-X", () => {
    const { root, bones, r } = avatar();
    r.apply([], {}, { rot: identity() });
    root.updateMatrixWorld(true);
    expect(dir(bones, 16, 18).angleTo(SMPLX_UPPER_ARM)).toBeLessThan(0.01);
    expect(dir(bones, 18, 20).angleTo(SMPLX_FOREARM)).toBeLessThan(0.01);
  });

  it("dreht den Unterarm um seine Laengsachse, was aus Punkten nicht geht", () => {
    const { root, bones, r } = avatar();
    r.apply([], {}, { rot: identity() });
    root.updateMatrixWorld(true);
    const before = bones[20]!.getWorldQuaternion(new THREE.Quaternion());
    const axis = dir(bones, 18, 20);
    // Unterarm (18) und Hand (20) 90 Grad um die Achse des Unterarms in SMPL-X
    const twist = new THREE.Quaternion().setFromAxisAngle(
      SMPLX_FOREARM,
      Math.PI / 2,
    );
    const rot = identity();
    rot[18] = rot[20] = [twist.x, twist.y, twist.z, twist.w];
    r.apply([], {}, { rot });
    root.updateMatrixWorld(true);
    expect(dir(bones, 18, 20).angleTo(axis)).toBeLessThan(0.01); // Richtung bleibt
    const turned = bones[20]!
      .getWorldQuaternion(new THREE.Quaternion())
      .multiply(before.invert());
    expect(turned.angleTo(new THREE.Quaternion())).toBeCloseTo(Math.PI / 2, 2);
    expect(
      Math.abs(
        new THREE.Vector3(turned.x, turned.y, turned.z).normalize().dot(axis),
      ),
    ).toBeGreaterThan(0.999);
  });

  it("haelt im Modus nur Oberkoerper Huefte und Beine fest, der Kopf folgt dem Gesicht", () => {
    const { root, bones, r } = avatar();
    r.upperBodyOnly = true;
    r.holdLowerBody();
    const thigh = dir(bones, 1, 4);
    const rot = identity();
    const bend = new THREE.Quaternion().setFromAxisAngle(
      new THREE.Vector3(1, 0, 0),
      -1,
    );
    rot[1] = [bend.x, bend.y, bend.z, bend.w]; // linkes Bein nach vorne
    const nod = new THREE.Quaternion().setFromAxisAngle(
      new THREE.Vector3(1, 0, 0),
      0.4,
    );
    r.apply([], {}, { rot, face: { q: [nod.x, nod.y, nod.z, nod.w], jaw: 0 } });
    root.updateMatrixWorld(true);
    expect(dir(bones, 1, 4).angleTo(thigh)).toBeLessThan(1e-6);
    const head = bones[15]!.getWorldQuaternion(new THREE.Quaternion());
    expect(head.angleTo(nod)).toBeLessThan(0.01);
  });

  it("nimmt ohne Winkel wie bisher die Punkte", () => {
    const { root, bones, r } = avatar();
    const P: Points = new Array(33).fill(null);
    P[LM.lSh] = new THREE.Vector3(0.18, 1.4, 0);
    P[LM.rSh] = new THREE.Vector3(-0.18, 1.4, 0);
    P[LM.lEl] = new THREE.Vector3(0.18, 1.7, 0);
    r.apply(P, {}, { rot: null });
    root.updateMatrixWorld(true);
    expect(dir(bones, 16, 18).y).toBeGreaterThan(0.99);
  });

  it("bewegt die Finger weiter aus den Handpunkten, auch mit Winkeln", () => {
    const { root, bones, r } = avatar();
    // Linke Hand von SMPL-X: Handgelenk 20, Zeigefinger 25..27 (Grund-, Mittel-, Endglied)
    const finger = () => dir(bones, 25, 26);
    r.apply([], {}, { rot: identity() });
    root.updateMatrixWorld(true);
    const neutral = finger();
    // Handpunkte: Hand gerade nach aussen, Zeigefinger im Grundgelenk 90 Grad nach unten geknickt
    const W = bones[20]!.getWorldPosition(new THREE.Vector3());
    const out = new THREE.Vector3(1, 0, 0);
    const H = Array.from({ length: 21 }, (_, i) => {
      const k = i === 0 ? 0 : ((i - 1) % 4) + 1;
      const side = new THREE.Vector3(
        0,
        0,
        (Math.floor((i - 1) / 4) - 2) * 0.02,
      );
      return i === 0
        ? W.clone()
        : W.clone()
            .add(side)
            .addScaledVector(
              out,
              0.03 * Math.min(k, 1) + 0.025 * Math.max(0, k - 1),
            );
    });
    H[6] = H[5]!.clone().add(new THREE.Vector3(0, -0.025, 0));
    H[7] = H[6]!.clone().add(new THREE.Vector3(0, -0.025, 0));
    H[8] = H[7]!.clone().add(new THREE.Vector3(0, -0.02, 0));
    r.apply([], { Left: H }, { rot: identity() });
    root.updateMatrixWorld(true);
    expect(finger().angleTo(neutral)).toBeGreaterThan(0.5);
    expect(finger().y).toBeLessThan(-0.7); // zeigt nach unten wie gemessen
  });

  it("dreht die Finger aus den Fingerwinkeln von MANO, vor den Handpunkten", () => {
    const { root, bones, r } = avatar();
    const flat = Array.from({ length: 16 }, () => [0, 0, 0, 1]);
    r.apply([], {}, { rot: identity(), handRot: { Left: flat, Right: null } });
    root.updateMatrixWorld(true);
    // Flache Hand: Zeigefinger (25 -> 26) wie in SMPL-X
    const smplxIndex = new THREE.Vector3(
      0.1339 - 0.1019,
      -0.0065 + 0.0087,
      0.0224 - 0.0194,
    ).normalize();
    expect(dir(bones, 25, 26).angleTo(smplxIndex)).toBeLessThan(0.01);
    // Zeigefinger im Grundgelenk 90 Grad zur Handflaeche (um z): Glieder dahinter drehen mit
    const curl = new THREE.Quaternion().setFromAxisAngle(
      new THREE.Vector3(0, 0, 1),
      -Math.PI / 2,
    );
    const bent = flat.map((q, i) =>
      i >= 1 && i <= 3 ? [curl.x, curl.y, curl.z, curl.w] : q,
    );
    r.apply([], {}, { rot: identity(), handRot: { Left: bent, Right: null } });
    root.updateMatrixWorld(true);
    expect(
      dir(bones, 25, 26).angleTo(smplxIndex.clone().applyQuaternion(curl)),
    ).toBeLessThan(0.01);
    expect(dir(bones, 25, 26).y).toBeLessThan(-0.9);
  });
});
