// Mesh-Avatar: ein Skelett wie von Avaturn (Namen von Mixamo ohne Praefix, T-Pose, keine Fingerkuppen)
// laesst sich vom Retargeter bewegen und haengt als Mitlaeufer am Roboter.
import * as THREE from 'three';
import { describe, expect, it } from 'vitest';
import { LM } from '../core/landmarks';
import { addFingerTips, meshAvatar, prepareMeshModel } from './mesh-avatar';
import type { Points } from './points';
import { JAW_MORPH, Retargeter } from './retarget';

type P3 = [number, number, number];

// [Knochen, Elternknochen, Ort in der Welt] der linken Seite und der Mitte; rechts wird gespiegelt.
const CENTER: [string, string | null, P3][] = [
  ['Hips', null, [0, 0.97, 0]],
  ['Spine', 'Hips', [0, 1.06, 0]],
  ['Spine2', 'Spine', [0, 1.34, 0]],
  ['Neck', 'Spine2', [0, 1.52, -0.05]],
  ['Head', 'Neck', [0, 1.64, -0.02]],
];
const LEFT: [string, string, P3][] = [
  ['Shoulder', 'Spine2', [0.05, 1.5, 0]],
  ['Arm', 'LeftShoulder', [0.2, 1.5, 0]],
  ['ForeArm', 'LeftArm', [0.45, 1.5, 0]],
  ['Hand', 'LeftForeArm', [0.71, 1.5, 0]],
  ['HandIndex1', 'LeftHand', [0.79, 1.5, 0.03]],
  ['HandIndex2', 'LeftHandIndex1', [0.83, 1.5, 0.03]],
  ['HandIndex3', 'LeftHandIndex2', [0.85, 1.5, 0.03]],
  ['HandPinky1', 'LeftHand', [0.785, 1.5, -0.04]],
  ['HandPinky2', 'LeftHandPinky1', [0.81, 1.5, -0.04]],
  ['HandPinky3', 'LeftHandPinky2', [0.83, 1.5, -0.04]],
  ['UpLeg', 'Hips', [0.086, 0.94, 0]],
  ['Leg', 'LeftUpLeg', [0.086, 0.52, 0]],
  ['Foot', 'LeftLeg', [0.086, 0.09, 0]],
  ['ToeBase', 'LeftFoot', [0.086, 0.015, 0.13]],
];

/** Skelett in T-Pose. Jeder Knochen ist in der Ruhehaltung verdreht wie in einem echten GLB. */
function avaturnLike(): { model: THREE.Group; bones: Record<string, THREE.Bone>; face: THREE.Mesh } {
  const model = new THREE.Group();
  model.name = 'Armature';
  const bones: Record<string, THREE.Bone> = {};
  const add = (name: string, parent: string | null, p: P3) => {
    const bone = new THREE.Bone();
    bone.name = name;
    bones[name] = bone;
    const above = parent ? bones[parent]! : model;
    above.add(bone);
    above.updateMatrixWorld(true);
    bone.position.copy(above.worldToLocal(new THREE.Vector3(...p)));
    bone.quaternion.setFromEuler(new THREE.Euler(0.4, -0.3, 0.9));
    bone.updateMatrixWorld(true);
  };
  for (const [name, parent, p] of CENTER) add(name, parent, p);
  for (const side of ['Left', 'Right']) {
    for (const [name, parent, p] of LEFT) {
      const mirror = (n: string) => (side === 'Right' ? n.replace('Left', 'Right') : n);
      add(side + name, mirror(parent), side === 'Right' ? [-p[0], p[1], p[2]] : p);
    }
  }
  // Gesicht mit dem Blendshape jawOpen (wie GLTFLoader ihn aus targetNames einrichtet).
  const face = new THREE.Mesh(new THREE.BufferGeometry(), new THREE.MeshStandardMaterial());
  face.morphTargetDictionary = { browInnerUp: 0, [JAW_MORPH]: 1 };
  face.morphTargetInfluences = [0, 0];
  model.add(face);
  model.updateMatrixWorld(true);
  return { model, bones, face };
}

const pos = (o: THREE.Object3D) => o.getWorldPosition(new THREE.Vector3());

/** Aufrecht stehend, linker Arm gerade nach oben. */
function armUp(): Points {
  const P: Points = new Array(33).fill(null);
  P[LM.lSh] = new THREE.Vector3(0.2, 1.5, 0);
  P[LM.rSh] = new THREE.Vector3(-0.2, 1.5, 0);
  P[LM.lHip] = new THREE.Vector3(0.086, 0.94, 0);
  P[LM.rHip] = new THREE.Vector3(-0.086, 0.94, 0);
  P[LM.lEl] = new THREE.Vector3(0.2, 1.75, 0);
  P[LM.lWr] = new THREE.Vector3(0.2, 2.0, 0);
  return P;
}

describe('Mesh-Avatar', () => {
  it('hat mit den Namen von Avaturn alle Knochen, die der Retargeter braucht', () => {
    const { model } = avaturnLike();
    expect(() => new Retargeter(model)).not.toThrow();
  });

  it('meldet fehlende Knochen', () => {
    const { model, bones } = avaturnLike();
    bones.LeftForeArm!.name = 'Elbow_L';
    expect(() => new Retargeter(model)).toThrow(/LeftForeArm/);
  });

  it('dreht den Arm aus der T-Pose in die getrackte Richtung', () => {
    const { model, bones } = avaturnLike();
    new Retargeter(model).apply(armUp());
    model.updateMatrixWorld(true);
    const upper = pos(bones.LeftForeArm!).sub(pos(bones.LeftArm!));
    const fore = pos(bones.LeftHand!).sub(pos(bones.LeftForeArm!));
    expect(upper.length()).toBeCloseTo(0.25, 5); // Laenge des Avatars, nicht der Messung
    expect(upper.normalize().y).toBeGreaterThan(0.99);
    expect(fore.normalize().y).toBeGreaterThan(0.99);
  });

  it('ergaenzt die Fingerkuppen in Verlaengerung des letzten Glieds', () => {
    const { model, bones } = avaturnLike();
    expect(addFingerTips(model)).toBe(4); // Zeige- und Kleinfinger, links und rechts
    model.updateMatrixWorld(true);
    const tip = bones.LeftHandIndex3!.children[0]!;
    expect(tip.name).toBe('LeftHandIndex4');
    // Index2 -> Index3 sind 2 cm entlang x, die Kuppe liegt 0.8 mal so weit dahinter.
    expect(pos(tip).distanceTo(new THREE.Vector3(0.866, 1.5, 0.03))).toBeLessThan(1e-6);
    expect(addFingerTips(model)).toBe(0); // schon da (Mixamo): nichts doppelt
  });

  it('bewegt mit den Fingerkuppen auch das letzte Glied', () => {
    const { model, bones } = avaturnLike();
    prepareMeshModel(model);
    const r = new Retargeter(model);
    // Hand flach wie in der Ruhehaltung, nur der Zeigefinger knickt am letzten Gelenk nach vorne (+z).
    const hand: Points = new Array(21).fill(null);
    hand[0] = new THREE.Vector3(0.71, 1.5, 0);
    hand[5] = new THREE.Vector3(0.79, 1.5, 0.03);
    hand[6] = new THREE.Vector3(0.83, 1.5, 0.03);
    hand[7] = new THREE.Vector3(0.85, 1.5, 0.03);
    hand[8] = new THREE.Vector3(0.85, 1.5, 0.05);
    hand[17] = new THREE.Vector3(0.785, 1.5, -0.04);
    const P: Points = new Array(33).fill(null);
    P[LM.lSh] = new THREE.Vector3(0.2, 1.5, 0);
    P[LM.lEl] = new THREE.Vector3(0.45, 1.5, 0);
    P[LM.lWr] = new THREE.Vector3(0.71, 1.5, 0);
    r.apply(P, { Left: hand });
    model.updateMatrixWorld(true);
    const last = pos(bones.LeftHandIndex3!.children[0]!).sub(pos(bones.LeftHandIndex3!)).normalize();
    expect(last.z).toBeGreaterThan(0.99);
  });

  it('oeffnet den Mund ueber den Blendshape jawOpen und schliesst ihn ohne Gesicht wieder', () => {
    const { model, face } = avaturnLike();
    const r = new Retargeter(model);
    r.apply(armUp(), {}, { face: { q: [0, 0, 0, 1], jaw: 0.5 } });
    expect(face.morphTargetInfluences![1]).toBeCloseTo(0.8, 5); // verstaerkt wie das Kiefergelenk
    expect(face.morphTargetInfluences![0]).toBe(0); // andere Blendshapes bleiben
    r.apply(armUp(), {}, { face: { q: [0, 0, 0, 1], jaw: 1 } });
    expect(face.morphTargetInfluences![1]).toBe(1);
    r.apply(armUp());
    expect(face.morphTargetInfluences![1]).toBe(0);
  });

  it('geht als Mitlaeufer mit dem Roboter mit und laesst sich wieder entfernen', () => {
    const scene = new THREE.Scene();
    const seat = new THREE.Group();
    seat.position.set(2, 0, -1);
    scene.add(seat);
    const robot = avaturnLike().model;
    seat.add(robot);
    seat.updateMatrixWorld(true);
    const leader = new Retargeter(robot);
    const { model, bones } = avaturnLike();
    const avatar = meshAvatar(scene, leader, model);
    expect(model.parent).toBe(seat);
    expect(leader.followers).toHaveLength(1);

    leader.apply(armUp());
    leader.place(0.5, -0.3);
    scene.updateMatrixWorld(true);
    expect(pos(bones.LeftForeArm!).sub(pos(bones.LeftArm!)).normalize().y).toBeGreaterThan(0.99);
    expect(model.position.x).toBe(0.5);
    expect(model.position.z).toBe(-0.3);

    // Netz statt Roboter, und zurueck
    expect(model.visible).toBe(true);
    avatar.setVisible(false);
    expect(model.visible).toBe(false);
    avatar.dispose();
    expect(model.parent).toBeNull();
    expect(leader.followers).toHaveLength(0);
  });

  it('laesst den Roboter stehen, wenn das Skelett nicht passt', () => {
    const scene = new THREE.Scene();
    const robot = avaturnLike().model;
    scene.add(robot);
    const leader = new Retargeter(robot);
    const broken = new THREE.Group();
    broken.add(new THREE.Bone());
    expect(() => meshAvatar(scene, leader, broken)).toThrow(/Knochen fehlen/);
    expect(broken.parent).toBeNull();
    expect(leader.followers).toHaveLength(0);
  });
});
