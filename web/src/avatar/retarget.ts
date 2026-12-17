// Uebertraegt 3D-Landmarks (MediaPipe Pose, 33 Punkte) auf ein Mixamo-Skelett.
//
// Erwartet Punkte im three.js-Koordinatensystem: x = links der Person,
// y = oben, z = Richtung Betrachter. Fehlende Punkte duerfen null sein,
// der betroffene Koerperteil bleibt dann in der Ruhepose.
import * as THREE from "three";
import { FootPlant } from "../core/foot-plant";
import { LM } from "../core/landmarks";
import type { HandPoints, Points } from "./points";

// MediaPipe Hands: 0 = Handgelenk, danach je 4 Punkte pro Finger.
const FINGERS: [string, number][] = [
  ["Thumb", 1],
  ["Index", 5],
  ["Middle", 9],
  ["Ring", 13],
  ["Pinky", 17],
];
const HAND = { wrist: 0, index: 5, pinky: 17 };
const SIDES = ["Left", "Right"] as const;

// Neutrale Hand (ohne Fingermessung): Hand folgt dem Unterarm, Finger locker gekruemmt, wie eine entspannte
// Hand. Beugung je Gelenk (rad) zur Handflaeche hin: Grund-, Mittel-, Endgelenk; Daumen schwaecher.
const NEUTRAL_CURL = [0.35, 0.5, 0.25];
const NEUTRAL_THUMB = [0.1, 0.25, 0.15];

// Arme ohne Messung: Oberarm haengt entspannt (etwas seitlich und vorne), Unterarm leicht angewinkelt.
// Richtungen im Rumpfsystem: [seitlich nach aussen, oben, vorne], werden mit dem Oberkoerper gedreht.
const RELAXED_UPPER_ARM: [number, number, number] = [0.18, -1, 0.05];
const RELAXED_FOREARM: [number, number, number] = [0.05, -1, 0.35];
// So schnell blendet ein Arm zwischen Messung und entspannter Haltung um (Zeitkonstante in s), damit ein
// kurz auftauchendes oder verschwindendes Gelenk nicht zuckt.
const ARM_BLEND_TIME = 0.25;
// Hoechste Drehung der Hand gegenueber dem Unterarm (rad). Die Handausrichtung kommt aus geschaetzten
// 3D-Punkten der Finger (Apple Vision liefert nur 2D) und ist oft falsch: so verbiegt sie sich nicht
// unnatuerlich. Ein Handgelenk beugt etwa 70 Grad, zur Seite etwa 30.
const MAX_WRIST_TURN = (50 * Math.PI) / 180;

// Knochen, die im Modus "nur Oberkoerper" in einer festen Haltung bleiben.
const LOWER_BODY = [
  "Hips",
  "LeftUpLeg",
  "LeftLeg",
  "LeftFoot",
  "LeftToeBase",
  "RightUpLeg",
  "RightLeg",
  "RightFoot",
  "RightToeBase",
];
const REQUIRED = [
  "Hips",
  "Spine",
  "Neck",
  "Head",
  "LeftArm",
  "LeftForeArm",
  "LeftHand",
  "RightArm",
  "RightForeArm",
  "RightHand",
  "LeftUpLeg",
  "LeftLeg",
  "LeftFoot",
  "RightUpLeg",
  "RightLeg",
  "RightFoot",
] as const;

const HEAD_PITCH_OFFSET = 0.26; // Nase liegt tiefer als die Ohren (~15 Grad)

// Gelenkwinkel von SMPL-X (Feld rot im Livebild, nur mit GVHMR, Entscheidung 0020). Ruhehaltung von
// SMPL-X neutral (betas 0) in Metern relativ zum Becken: Blick +z, links der Person +x, Arme fast waagrecht.
const SMPLX_REST: [number, number, number][] = [
  [0, 0, 0], [0.0582, -0.0928, -0.026], [-0.0633, -0.1039, -0.0213], [-0.0028, 0.1099, -0.0276],
  [0.1129, -0.4715, -0.0354], [-0.1075, -0.4663, -0.0381], [0.0067, 0.2417, -0.0336],
  [0.0694, -0.8746, -0.0673], [-0.0921, -0.877, -0.0583], [-0.0046, 0.294, -0.0051],
  [0.1167, -0.9326, 0.0509], [-0.1309, -0.9353, 0.0608], [-0.0168, 0.4591, -0.0367],
  [0.0417, 0.3789, -0.0123], [-0.0523, 0.3783, -0.0185], [0.008, 0.6196, -0.016],
  [0.161, 0.4367, -0.0278], [-0.1549, 0.4318, -0.0312], [0.4151, 0.3645, -0.0703],
  [-0.4261, 0.3953, -0.0576], [0.6671, 0.3877, -0.0727], [-0.6753, 0.3908, -0.073],
]; // prettier-ignore

/**
 * Knochen des Avatars je Gelenk von SMPL-X, Eltern vor Kindern. align: Richtung des Glieds in SMPL-X
 * (Gelenk von, bis) und im Avatar (Knochen von, bis). Steht der Avatar in der Ruhehaltung anders (z. B.
 * A-Pose statt fast waagrechter Arme), dreht die kleinste Drehung zwischen beiden Richtungen das aus.
 */
const ROT_BONES: {
  bone: string;
  joint: number;
  align?: [number, number, string, string];
}[] = [
  { bone: "Hips", joint: 0 },
  { bone: "Spine", joint: 3 },
  { bone: "Spine1", joint: 6 },
  { bone: "Spine2", joint: 9 },
  { bone: "Neck", joint: 12 },
  { bone: "Head", joint: 15 },
  ...(["Left", "Right"] as const).flatMap((side, k) => [
    {
      bone: `${side}Shoulder`,
      joint: 13 + k,
      align: [13 + k, 16 + k, `${side}Shoulder`, `${side}Arm`] as [
        number,
        number,
        string,
        string,
      ],
    },
    {
      bone: `${side}Arm`,
      joint: 16 + k,
      align: [16 + k, 18 + k, `${side}Arm`, `${side}ForeArm`] as [
        number,
        number,
        string,
        string,
      ],
    },
    {
      bone: `${side}ForeArm`,
      joint: 18 + k,
      align: [18 + k, 20 + k, `${side}ForeArm`, `${side}Hand`] as [
        number,
        number,
        string,
        string,
      ],
    },
    // Die Hand liegt in beiden Ruhehaltungen in Verlaengerung des Unterarms
    {
      bone: `${side}Hand`,
      joint: 20 + k,
      align: [18 + k, 20 + k, `${side}ForeArm`, `${side}Hand`] as [
        number,
        number,
        string,
        string,
      ],
    },
  ]),
  ...(["Left", "Right"] as const).flatMap((side, k) => [
    {
      bone: `${side}UpLeg`,
      joint: 1 + k,
      align: [1 + k, 4 + k, `${side}UpLeg`, `${side}Leg`] as [
        number,
        number,
        string,
        string,
      ],
    },
    {
      bone: `${side}Leg`,
      joint: 4 + k,
      align: [4 + k, 7 + k, `${side}Leg`, `${side}Foot`] as [
        number,
        number,
        string,
        string,
      ],
    },
    {
      bone: `${side}Foot`,
      joint: 7 + k,
      align: [7 + k, 10 + k, `${side}Foot`, `${side}ToeBase`] as [
        number,
        number,
        string,
        string,
      ],
    },
  ]),
];
const ROT_JOINTS = SMPLX_REST.length;

// Fingerwinkel aus MANO (WiLoR, Entscheidung 0021): Ruhehaltung der Finger von SMPL-X (flache Hand), relativ
// zum Handgelenk. Je Hand 15 Gelenke: Zeige-, Mittel-, Klein-, Ringfinger, Daumen, je 3 Glieder.
const SMPLX_FINGERS_LEFT: [number, number, number][] = [
  [0.1019, -0.0087, 0.0194], [0.1339, -0.0065, 0.0224], [0.1564, -0.0088, 0.0224],
  [0.1094, -0.0063, -0.004], [0.14, -0.0055, -0.008], [0.1635, -0.0075, -0.0121],
  [0.084, -0.0145, -0.0437], [0.0995, -0.0157, -0.0557], [0.1151, -0.0173, -0.067],
  [0.0974, -0.0093, -0.0273], [0.1255, -0.0078, -0.0326], [0.1483, -0.0092, -0.0397],
  [0.0406, -0.018, 0.0256], [0.0577, -0.017, 0.0506], [0.0782, -0.0222, 0.0661],
]; // prettier-ignore
const SMPLX_FINGERS_RIGHT: [number, number, number][] = [
  [-0.0999, -0.0118, 0.0196], [-0.1318, -0.0096, 0.0226], [-0.1544, -0.0119, 0.0227],
  [-0.1074, -0.0094, -0.0037], [-0.138, -0.0086, -0.0078], [-0.1615, -0.0106, -0.0119],
  [-0.082, -0.0176, -0.0435], [-0.0975, -0.0188, -0.0555], [-0.113, -0.0204, -0.0667],
  [-0.0954, -0.0124, -0.0271], [-0.1235, -0.0109, -0.0324], [-0.1463, -0.0123, -0.0395],
  [-0.0386, -0.0211, 0.0259], [-0.0556, -0.0201, 0.0508], [-0.0762, -0.0253, 0.0664],
]; // prettier-ignore
const FINGER_NAMES = ["Index", "Middle", "Pinky", "Ring", "Thumb"] as const;
const HAND_ROT_JOINTS = 16;
const ROT_LOWER = new Set([
  "Hips",
  "LeftUpLeg",
  "LeftLeg",
  "LeftFoot",
  "RightUpLeg",
  "RightLeg",
  "RightFoot",
]);

const _v1 = new THREE.Vector3();
const _v2 = new THREE.Vector3();
const _x = new THREE.Vector3();
const _y = new THREE.Vector3();
const _z = new THREE.Vector3();
const _m = new THREE.Matrix4();
const _q = new THREE.Quaternion();
const _pq = new THREE.Quaternion();
const DOWN = new THREE.Vector3(0, -1, 0);

type Vec = THREE.Vector3 | null | undefined;

/** Orientierung aus "links"- und "oben"-Vektor (oben wird orthogonalisiert). */
function basisQuat(
  left: THREE.Vector3,
  up: THREE.Vector3,
  out: THREE.Quaternion,
): THREE.Quaternion {
  _x.copy(left).normalize();
  _z.crossVectors(_x, up).normalize();
  _y.crossVectors(_z, _x);
  return out.setFromRotationMatrix(_m.makeBasis(_x, _y, _z));
}

/** Orientierung der Handflaeche aus Handgelenk, Zeigefinger- und Kleinfinger-Knoechel. */
function handBasis(
  wrist: THREE.Vector3,
  index: THREE.Vector3,
  pinky: THREE.Vector3,
  out: THREE.Quaternion,
): THREE.Quaternion {
  _v1.subVectors(index, wrist);
  _v2.subVectors(pinky, wrist);
  _z.crossVectors(_v1, _v2).normalize();
  _x.addVectors(_v1, _v2).normalize();
  _y.crossVectors(_z, _x);
  return out.setFromRotationMatrix(_m.makeBasis(_x, _y, _z));
}

function mid(
  a: THREE.Vector3,
  b: THREE.Vector3,
  out: THREE.Vector3,
): THREE.Vector3 {
  return out.addVectors(a, b).multiplyScalar(0.5);
}

/**
 * Knie fuer ein Bein von hip nach ankle mit Oberschenkel a und Unterschenkel b (Kosinussatz). Das Knie
 * knickt Richtung pole; liegt pole auf der Linie, Richtung fallback. Zu weit: Bein gestreckt.
 */
export function twoBoneKnee(
  hip: THREE.Vector3,
  ankle: THREE.Vector3,
  a: number,
  b: number,
  pole: THREE.Vector3,
  fallback: THREE.Vector3,
): THREE.Vector3 {
  const axis = new THREE.Vector3().subVectors(ankle, hip);
  const dist = THREE.MathUtils.clamp(
    axis.length(),
    Math.abs(a - b) + 1e-4,
    a + b - 1e-6,
  );
  if (axis.lengthSq() < 1e-10) axis.set(0, -1, 0);
  axis.normalize();
  const along = (a * a - b * b + dist * dist) / (2 * dist);
  const side = Math.sqrt(Math.max(0, a * a - along * along));
  const bend = new THREE.Vector3().subVectors(pole, hip);
  bend.addScaledVector(axis, -bend.dot(axis));
  if (bend.lengthSq() < 1e-8)
    bend.copy(fallback).addScaledVector(axis, -fallback.dot(axis));
  if (bend.lengthSq() < 1e-8) bend.set(0, 0, 1);
  return hip
    .clone()
    .addScaledVector(axis, along)
    .addScaledVector(bend.normalize(), side);
}

interface LegRig {
  side: (typeof SIDES)[number];
  up: THREE.Bone;
  leg: THREE.Bone;
  foot: THREE.Bone;
  toe: THREE.Bone | undefined;
  thigh: number;
  shin: number;
  ankle: number;
  /** haelt den aufgesetzten Fuss am Boden fest (core/foot-plant), in Koordinaten des Elternteils */
  plant: FootPlant;
}

/** Was apply ausser den Punkten bekommen kann. */
export interface ApplyOptions {
  /**
   * Hoehe der Huefte relativ zum aufrechten Stehen in Metern (core/height): negativ in der Hocke,
   * positiv im Sprung. Dann steht die Figur auf dieser Hoehe, und die Beine knicken so ein, dass die
   * Fuesse auf dem Boden bleiben (auch wenn die Kamera die Beine nicht sieht). null: wie bisher
   * bleibt der tiefste Fuss auf dem Boden.
   */
  height?: number | null;
  /**
   * Zeit seit dem letzten apply in Sekunden. Dann dreht sich kein Knochen schneller und ruckartiger,
   * als es ein Koerper kann (siehe MAX_TURN_SPEED): Ausreisser und Spruenge werden zu einer kurzen,
   * weichen Bewegung. Ohne dt: jede Haltung sofort.
   */
  dt?: number;
  /**
   * Kopf und Mund aus dem Gesichtsmodell (core/face): Drehung des Kopfes, Blick in die Kamera = keine
   * Drehung, und Mund offen 0..1. Dann folgt der Kopf dieser Drehung statt Nase und Ohren, und ein
   * Kiefergelenk (SMPL-X: Jaw) oeffnet sich mit. null: Kopf aus Nase und Ohren wie bisher.
   */
  face?: { q: [number, number, number, number]; jaw: number } | null;
  /**
   * Gelenkwinkel von SMPL-X (22 Quaternionen [x, y, z, w], contracts/live-frame rot): Drehung jedes Gelenks
   * gegenueber der Ruhehaltung von SMPL-X in Avatar-Achsen. Dann drehen Rumpf, Arme, Beine und (ohne
   * Gesicht) der Kopf direkt damit, auch um ihre Laengsachse, statt aus den Punkten. Haende und Finger
   * kommen weiter aus den Handpunkten, die Hoehe aus height.
   */
  rot?: readonly (readonly number[])[] | null;
  /**
   * Fingerwinkel aus MANO je Hand (contracts/live-frame handRot): Handgelenk und 15 Fingerglieder, Drehung
   * gegenueber der flachen Hand von SMPL-X in Avatar-Achsen. Hat Vorrang vor den Handpunkten.
   */
  handRot?: {
    Left: readonly (readonly number[])[] | null;
    Right: readonly (readonly number[])[] | null;
  } | null;
}

// Kiefer: jawOpen von MediaPipe liegt beim Sprechen meist bei 0.2 bis 0.5, darum verstaerkt (JAW_GAIN).
// Ganz offen 16 Grad: beim Splat von ExAvatar sah mehr unnatuerlich aus (Mundinnenraum zu gross).
const JAW_MAX = 0.28; // rad
const JAW_GAIN = 1.6;

// Grenzen fuer die Drehung eines Knochens. Schnelle Armbewegungen erreichen etwa 700 Grad/s, eine
// Messung, die von einem Bild zum naechsten um 90 Grad springt, waere 2700 Grad/s.
const MAX_TURN_SPEED = 12; // rad/s
const MAX_TURN_ACCEL = 150; // rad/s^2: von Ruhe auf volle Geschwindigkeit in 0,08 s

// So wenig Unterschied gilt noch als Stehen (Rauschen der Messung). Nach oben mehr: Schwebende Fuesse
// fallen staerker auf als leicht gebeugte Knie, und ein echter Sprung ist hoeher.
const DEADZONE_DOWN = 0.03; // m
const DEADZONE_UP = 0.06; // m
const MAX_JUMP = 0.5; // m
const MIN_HIP = 0.3; // tiefste Huefte als Anteil der Beinlaenge (ganz unten in der Hocke)
const FLOOR_EPS = 0.01; // m: naeher am Boden gilt der Fuss als aufgesetzt
const PLANT_REACH = 0.08; // m: so viel weiter als das Bein lang ist, darf ein festgehaltener Fuss stehen

export type Bones = Record<string, THREE.Bone | undefined> &
  Record<(typeof REQUIRED)[number], THREE.Bone>;

export class Retargeter {
  readonly model: THREE.Object3D;
  readonly bones: Bones;
  /** Nur Oberkoerper: Huefte und Beine werden nicht getrackt, sondern bleiben in lowerPose. */
  upperBodyOnly = false;
  /** Weitere Skelette, die bei jedem apply dieselben Punkte bekommen (z. B. SMPL-X unter einem Splat). */
  readonly followers: Retargeter[] = [];
  private lowerPose: [THREE.Bone, THREE.Quaternion][] | null = null;
  /** Anteil der Messung (0..1) je Oberarm und Unterarm, weich zwischen entspannt und gemessen. */
  private readonly armWeight = new Map<string, number>();
  /** Letzte gezeigte Drehung und Drehschritt pro Knochen (Bewegungsbegrenzer). */
  private readonly motion = new Map<
    THREE.Bone,
    { q: THREE.Quaternion; step: number }
  >();
  private readonly rest = new Map<
    THREE.Bone,
    { local: THREE.Quaternion; world: THREE.Quaternion }
  >();
  private readonly restBasisInv: THREE.Quaternion;
  private readonly hands: Partial<
    Record<
      (typeof SIDES)[number],
      { hand: THREE.Bone; restBasisInv: THREE.Quaternion }
    >
  > = {};
  /** Lokale Drehung jedes Fingerknochens in der neutralen Hand */
  private readonly neutral = new Map<THREE.Bone, THREE.Quaternion>();
  private readonly footBones: THREE.Bone[];
  private readonly restFootY: number;
  /** Beine fuer die Hoehe: Laengen und Hoehe des Knoechels ueber dem Boden in der Ruhehaltung. */
  private readonly legs: LegRig[] = [];
  /** Aufgesetzte Fuesse festhalten (aus: wie frueher, Fuesse folgen der Messung) */
  footPlant = true;
  /** dt des laufenden apply, fuer das Festhalten der Fuesse */
  private stepDt = 0;
  /** festgehaltene Fuesse dieses apply: nach dem Bewegungsbegrenzer nochmals genau dorthin (repin) */
  private readonly pinned: {
    rig: LegRig;
    ankle: THREE.Vector3;
    forward: THREE.Vector3;
    yaw: THREE.Quaternion;
  }[] = [];
  private readonly restForward = new THREE.Vector3();
  private readonly restLeft = new THREE.Vector3();
  /** Hoehe der Hueftgelenke ueber dem Boden beim aufrechten Stehen (Beine gestreckt nach unten). */
  private readonly standHipY: number;
  /** Knochen mit Gelenkwinkeln von SMPL-X: Gelenk und Angleichung der Ruhehaltung (inverse Drehung) */
  private readonly rotBones: {
    bone: THREE.Bone;
    joint: number;
    alignInv: THREE.Quaternion;
  }[] = [];
  /** Knochen mit Fingerwinkeln je Hand: Index in handRot (0 = Handgelenk) und Angleichung der Ruhehaltung */
  private readonly handRotBones: Record<
    (typeof SIDES)[number],
    { bone: THREE.Bone; idx: number; alignInv: THREE.Quaternion }[]
  > = {
    Left: [],
    Right: [],
  };
  /** Ruhehaltung des Avatars -> Ruhehaltung von SMPL-X (Ausrichtung aus Hueften und Hals wie restBasisInv) */
  private readonly toSmplx: THREE.Quaternion;

  constructor(model: THREE.Object3D) {
    this.model = model;
    const bones: Record<string, THREE.Bone> = {};
    model.traverse((o) => {
      if ((o as THREE.Bone).isBone)
        bones[o.name.replace(/^mixamorig:?/, "")] = o as THREE.Bone;
    });
    const missing = REQUIRED.filter((n) => !bones[n]);
    if (missing.length)
      throw new Error("Knochen fehlen im Modell: " + missing.join(", "));
    this.bones = bones as Bones;
    const b = this.bones;

    model.updateMatrixWorld(true);
    for (const bone of Object.values(bones)) {
      this.rest.set(bone, {
        local: bone.quaternion.clone(),
        world: bone.getWorldQuaternion(new THREE.Quaternion()),
      });
    }

    // Ausrichtung des Modells in der Ruhepose (egal in welche Richtung es schaut).
    const left = this.pos(b.LeftUpLeg, new THREE.Vector3()).sub(
      this.pos(b.RightUpLeg, _v1),
    );
    const up = this.pos(b.Neck, new THREE.Vector3()).sub(this.pos(b.Hips, _v1));
    this.restBasisInv = basisQuat(left, up, new THREE.Quaternion()).invert();

    // Haende: Ruhe-Orientierung der Handflaeche, falls das Modell Fingerknochen hat.
    for (const side of SIDES) {
      const hand = b[`${side}Hand`],
        index = b[`${side}HandIndex1`],
        pinky = b[`${side}HandPinky1`];
      if (!hand || !index || !pinky) continue;
      const q = handBasis(
        this.pos(hand, new THREE.Vector3()),
        this.pos(index, new THREE.Vector3()),
        this.pos(pinky, new THREE.Vector3()),
        new THREE.Quaternion(),
      );
      this.hands[side] = { hand, restBasisInv: q.invert() };
      this.buildNeutralHand(side, hand, index, pinky);
    }

    this.footBones = [
      b.LeftToeBase ?? b.LeftFoot,
      b.RightToeBase ?? b.RightFoot,
    ];
    this.restFootY = this.lowestFoot();

    _z.crossVectors(left, up);
    this.restForward.copy(_z).normalize();
    this.restLeft.copy(left).normalize();
    for (const side of SIDES) {
      const up = b[`${side}UpLeg`],
        leg = b[`${side}Leg`],
        foot = b[`${side}Foot`],
        toe = b[`${side}ToeBase`];
      const H = this.pos(up, new THREE.Vector3()),
        K = this.pos(leg, new THREE.Vector3()),
        A = this.pos(foot, new THREE.Vector3());
      // Knoechel ueber dem Boden, wenn der Fuss flach steht: so hoch wie ueber der Zehe in der Ruhehaltung.
      const ankle = toe ? Math.max(0, A.y - this.pos(toe, _v1).y) : 0;
      this.legs.push({
        side,
        up,
        leg,
        foot,
        toe,
        thigh: H.distanceTo(K),
        shin: K.distanceTo(A),
        ankle,
        plant: new FootPlant(),
      });
    }
    this.standHipY = Math.min(
      ...this.legs.map((l) => l.thigh + l.shin + l.ankle),
    );

    // Gelenkwinkel: Ausrichtung des Avatars auf die von SMPL-X, gleich gemessen (Hueften, Hals ueber Becken).
    // Steht der Avatar wie SMPL-X, ist das keine Drehung, auch wenn SMPL-X etwas nach hinten geneigt ist.
    const sx = (j: number) => new THREE.Vector3(...SMPLX_REST[j]!);
    this.toSmplx = basisQuat(
      sx(1).sub(sx(2)),
      sx(12).sub(sx(0)),
      new THREE.Quaternion(),
    ).multiply(this.restBasisInv);
    // Danach die Ruherichtung jedes Glieds im Avatar gegenueber SMPL-X.
    for (const { bone: name, joint, align } of ROT_BONES) {
      const bone = b[name];
      if (!bone) continue;
      const alignInv = new THREE.Quaternion();
      const from = align && b[align[2]],
        to = align && b[align[3]];
      if (align && from && to) {
        const avatar = this.pos(to, new THREE.Vector3())
          .sub(this.pos(from, _v1))
          .applyQuaternion(this.toSmplx);
        const smplx = new THREE.Vector3(...SMPLX_REST[align[1]]!).sub(
          _v1.set(...SMPLX_REST[align[0]]!),
        );
        if (avatar.lengthSq() > 1e-10)
          alignInv
            .setFromUnitVectors(smplx.normalize(), avatar.normalize())
            .invert();
      }
      this.rotBones.push({ bone, joint, alignInv });
    }

    // Fingerwinkel: Handgelenk nach der Richtung zum Mittelfinger, jedes Fingerglied nach seiner Richtung.
    const align = (
      smplxDir: THREE.Vector3,
      from?: THREE.Bone,
      to?: THREE.Bone,
    ): THREE.Quaternion => {
      const q = new THREE.Quaternion();
      if (!from || !to) return q;
      const avatar = this.pos(to, new THREE.Vector3())
        .sub(this.pos(from, _v1))
        .applyQuaternion(this.toSmplx);
      if (avatar.lengthSq() > 1e-10 && smplxDir.lengthSq() > 1e-10)
        q.setFromUnitVectors(smplxDir.normalize(), avatar.normalize()).invert();
      return q;
    };
    for (const side of SIDES) {
      const F = side === "Left" ? SMPLX_FINGERS_LEFT : SMPLX_FINGERS_RIGHT;
      const at = (i: number) => new THREE.Vector3(...F[i]!);
      const hand = b[`${side}Hand`];
      if (hand)
        this.handRotBones[side].push({
          bone: hand,
          idx: 0,
          alignInv: align(at(3), hand, b[`${side}HandMiddle1`]),
        });
      FINGER_NAMES.forEach((name, f) => {
        for (let k = 0; k < 3; k++) {
          const bone = b[`${side}Hand${name}${k + 1}`];
          if (!bone) continue;
          // Letztes Glied: Richtung wie das vorletzte, falls der Avatar keine Fingerspitze hat
          const i = f * 3 + k;
          const smplx = k < 2 ? at(i + 1).sub(at(i)) : at(i).sub(at(i - 1));
          const next = b[`${side}Hand${name}${k + 2}`];
          const prev = k > 0 ? b[`${side}Hand${name}${k}`] : undefined;
          const alignInv =
            k < 2 || next ? align(smplx, bone, next) : align(smplx, prev, bone);
          this.handRotBones[side].push({ bone, idx: 1 + i, alignInv });
        }
      });
    }
  }

  /**
   * Nach dem Bewegungsbegrenzer: Springt das gemessene Knie, haelt der Begrenzer die Beinknochen zurueck,
   * und der festgehaltene Fuss wanderte ein paar Bilder lang weg. Darum das Bein nochmals zum festgehaltenen
   * Fuss beugen, mit dem begrenzten Knie als Richtung: Knie weich, Fuss genau an seiner Stelle.
   */
  private repin(): void {
    for (const { rig, ankle, forward, yaw } of this.pinned) {
      const hip = this.pos(rig.up, new THREE.Vector3());
      const knee = twoBoneKnee(
        hip,
        ankle,
        rig.thigh,
        rig.shin,
        this.pos(rig.leg, new THREE.Vector3()),
        forward,
      );
      this.aim(rig.up, rig.leg, hip, knee);
      this.aim(rig.leg, rig.foot, knee, ankle);
      _q.copy(yaw).multiply(this.rest.get(rig.foot)!.world);
      rig.foot.parent!.getWorldQuaternion(_pq).invert();
      rig.foot.quaternion.copy(_pq).multiply(_q);
      for (const bone of [rig.up, rig.leg, rig.foot])
        this.motion.get(bone)?.q.copy(bone.quaternion);
    }
    if (this.pinned.length) this.model.updateMatrixWorld(true);
    this.pinned.length = 0;
  }

  /** Festgehaltene Fuesse loslassen (Presenter war weg): naechste Messung gilt sofort. */
  resetFeet(): void {
    for (const l of this.legs) l.plant.reset();
    for (const f of this.followers) f.resetFeet();
  }

  private pos(bone: THREE.Bone, out: THREE.Vector3): THREE.Vector3 {
    return bone.getWorldPosition(out);
  }

  private lowestFoot(): number {
    let y = Infinity;
    for (const f of this.footBones) y = Math.min(y, this.pos(f, _v1).y);
    return y - this.model.position.y;
  }

  /** Setzt die Welt-Orientierung eines Knochens relativ zur Ruhepose. */
  private orient(bone: THREE.Bone, targetBasis: THREE.Quaternion): void {
    const rest = this.rest.get(bone)!;
    _q.copy(targetBasis).multiply(this.restBasisInv).multiply(rest.world);
    bone.parent!.getWorldQuaternion(_pq).invert();
    bone.quaternion.copy(_pq).multiply(_q);
  }

  /** Dreht einen Knochen so, dass er von "from" nach "to" zeigt. */
  private aim(
    bone: THREE.Bone | undefined,
    child: THREE.Bone | undefined,
    from: Vec,
    to: Vec,
  ): void {
    if (!bone || !child || !from || !to) return;
    const cur = this.pos(child, _v1).sub(this.pos(bone, _v2)).normalize();
    const tgt = _v2.subVectors(to, from);
    if (tgt.lengthSq() < 1e-8) return;
    _q.setFromUnitVectors(cur, tgt.normalize());
    bone.parent!.getWorldQuaternion(_pq);
    // lokal = parent^-1 * q * parent * lokal
    bone.quaternion.premultiply(_pq).premultiply(_q).premultiply(_pq.invert());
  }

  /** Dreht einen Knochen so, dass er in Richtung dir (Welt) zeigt. */
  private aimDir(
    bone: THREE.Bone | undefined,
    child: THREE.Bone | undefined,
    dir: THREE.Vector3,
  ): void {
    if (!bone || !child) return;
    const from = this.pos(bone, new THREE.Vector3());
    this.aim(bone, child, from, from.clone().add(dir));
  }

  /**
   * Arme: getrackte Punkte, wo vorhanden. Fehlt der Ellbogen, haengt der Oberarm entspannt nach unten
   * statt in der Ruhehaltung des Modells zu bleiben (T- oder A-Pose, Arme waagrecht). Fehlt das
   * Handgelenk, ist der Unterarm leicht angewinkelt. Zwischen beidem blendet der Arm weich um
   * (ARM_BLEND_TIME), damit ein Gelenk, das kurz auftaucht oder verschwindet, nicht zuckt.
   * dt undefiniert (einzelnes Bild, Tests): sofort umschalten.
   */
  private aimArms(P: Points, lSh: Vec, rSh: Vec, dt: number | undefined): void {
    const b = this.bones;
    const spineTurn = b.Spine.getWorldQuaternion(
      new THREE.Quaternion(),
    ).multiply(this.rest.get(b.Spine)!.world.clone().invert());
    const forward = this.restForward.clone().applyQuaternion(spineTurn);
    const k = dt === undefined ? 1 : Math.min(1, dt / ARM_BLEND_TIME);
    for (const [side, sh, el, wr, sign] of [
      ["Left", lSh, LM.lEl, LM.lWr, 1],
      ["Right", rSh, LM.rEl, LM.rWr, -1],
    ] as const) {
      const outward = this.restLeft
        .clone()
        .multiplyScalar(sign)
        .applyQuaternion(spineTurn);
      const relaxed = (d: readonly [number, number, number]) =>
        outward
          .clone()
          .multiplyScalar(d[0])
          .add(_v1.set(0, d[1], 0))
          .add(forward.clone().multiplyScalar(d[2]));
      const E = P[el],
        W = P[wr];
      this.blendAim(
        `${side}Arm`,
        b[`${side}Arm`],
        b[`${side}ForeArm`],
        sh && E ? [sh, E] : null,
        relaxed(RELAXED_UPPER_ARM),
        k,
      );
      this.blendAim(
        `${side}ForeArm`,
        b[`${side}ForeArm`],
        b[`${side}Hand`],
        E && W ? [E, W] : null,
        relaxed(RELAXED_FOREARM),
        k,
      );
    }
  }

  /** Knochen weich zwischen entspannter Richtung und Messung (from, to), Anteil der Messung folgt k. */
  private blendAim(
    key: string,
    bone: THREE.Bone | undefined,
    child: THREE.Bone | undefined,
    measured: [THREE.Vector3, THREE.Vector3] | null,
    relaxedDir: THREE.Vector3,
    k: number,
  ): void {
    if (!bone || !child) return;
    const prev = this.armWeight.get(key) ?? (measured ? 1 : 0);
    const w = prev + ((measured ? 1 : 0) - prev) * k;
    this.armWeight.set(key, w);
    const start = bone.quaternion.clone();
    this.aimDir(bone, child, relaxedDir);
    if (w <= 1e-3 || !measured) return;
    const relaxed = bone.quaternion.clone();
    bone.quaternion.copy(start);
    this.model.updateMatrixWorld(true);
    this.aim(bone, child, measured[0], measured[1]);
    if (w < 0.999) bone.quaternion.copy(relaxed.slerp(bone.quaternion, w));
    this.model.updateMatrixWorld(true);
  }

  /**
   * Beine: getrackte Punkte, wo vorhanden. Fehlt ein Punkt (ausserhalb des Bildes, zu unsicher),
   * haengt das Bein gerade nach unten statt in der Ruhehaltung der Aufnahme zu bleiben. Die kann
   * gespreizt sein (ExAvatar steht als X). Der Fuss bleibt dann flach und dreht nur mit dem Becken.
   * P = null: ganz ohne Punkte (nur Oberkoerper ohne festgehaltene Haltung).
   */
  private aimLegs(P: Points | null, lHip: Vec, rHip: Vec): void {
    const b = this.bones;
    const hipsTurn = b.Hips.getWorldQuaternion(new THREE.Quaternion()).multiply(
      this.rest.get(b.Hips)!.world.clone().invert(),
    );
    for (const [side, hip, kn, an, toe] of [
      ["Left", lHip, LM.lKn, LM.lAn, LM.lToe],
      ["Right", rHip, LM.rKn, LM.rAn, LM.rToe],
    ] as const) {
      const up = b[`${side}UpLeg`],
        leg = b[`${side}Leg`],
        foot = b[`${side}Foot`],
        toeBone = b[`${side}ToeBase`];
      const K = P?.[kn],
        A = P?.[an],
        T = P?.[toe];
      if (hip && K) this.aim(up, leg, hip, K);
      else this.aimDir(up, leg, DOWN);
      // Ohne Knoechel: Unterschenkel in Verlaengerung des Oberschenkels (gestrecktes Bein).
      if (K && A) this.aim(leg, foot, K, A);
      else
        this.aimDir(
          leg,
          foot,
          this.pos(leg, new THREE.Vector3()).sub(this.pos(up, _v1)),
        );
      if (A && T) this.aim(foot, toeBone, A, T);
      else {
        // Fuss flach wie in der Ruhehaltung, nur mit dem Becken gedreht.
        _q.copy(hipsTurn).multiply(this.rest.get(foot)!.world);
        foot.parent!.getWorldQuaternion(_pq).invert();
        foot.quaternion.copy(_pq).multiply(_q);
      }
    }
  }

  /**
   * Stellt die Figur auf die gemessene Hoehe und knickt die Beine (Zwei-Knochen-IK), damit die Fuesse
   * auf dem Boden bleiben. Getrackte Beine geben vor, wohin Knie und Fuss zeigen; ungesehene Beine
   * stehen senkrecht unter der Huefte, das Knie knickt nach vorne.
   */
  private standAt(
    height: number,
    P: Points | null,
    lHip: Vec,
    rHip: Vec,
  ): void {
    const legLen = this.standHipY;
    let d =
      height < 0
        ? Math.min(0, height + DEADZONE_DOWN)
        : Math.max(0, height - DEADZONE_UP);
    d = THREE.MathUtils.clamp(d, -(1 - MIN_HIP) * legLen, MAX_JUMP);

    // Hueftgelenke auf Hoehe standHipY + d ueber dem Boden. Der Boden liegt in Weltkoordinaten bei
    // restFootY (dort standen die Zehen in der Ruhehaltung).
    const floor = this.restFootY;
    const hipNow =
      (this.pos(this.legs[0]!.up, _v1).y + this.pos(this.legs[1]!.up, _v2).y) /
      2;
    this.model.position.y += floor + legLen + d - hipNow;
    this.model.updateMatrixWorld(true);

    const b = this.bones;
    const hipsTurn = b.Hips.getWorldQuaternion(new THREE.Quaternion()).multiply(
      this.rest.get(b.Hips)!.world.clone().invert(),
    );
    const forward = this.restForward.clone().applyQuaternion(hipsTurn).setY(0);
    if (forward.lengthSq() < 1e-6) forward.copy(this.restForward);
    forward.normalize();
    // Nur die Drehung um die senkrechte Achse: ein aufgesetzter Fuss bleibt flach.
    const yaw = new THREE.Quaternion().setFromUnitVectors(
      _v1.copy(this.restForward).setY(0).normalize(),
      forward,
    );

    for (const rig of this.legs) {
      const hip = this.pos(rig.up, new THREE.Vector3());
      const L = rig.side === "Left";
      const K = P?.[L ? LM.lKn : LM.rKn],
        A = P?.[L ? LM.lAn : LM.rAn],
        T = P?.[L ? LM.lToe : LM.rToe];
      const H = L ? lHip : rHip;
      const ankle = new THREE.Vector3(),
        pole = new THREE.Vector3();
      if (H && K && A) {
        // Richtung der getrackten Glieder, Laengen des Avatars.
        const knee = hip
          .clone()
          .addScaledVector(_v1.subVectors(K, H).normalize(), rig.thigh);
        ankle
          .copy(knee)
          .addScaledVector(_v1.subVectors(A, K).normalize(), rig.shin);
        pole.copy(knee);
      } else {
        ankle.set(hip.x, hip.y - rig.thigh - rig.shin, hip.z);
        pole
          .copy(hip)
          .addScaledVector(forward, 1)
          .addScaledVector(DOWN, rig.thigh);
      }
      let planted = ankle.y <= floor + rig.ankle + FLOOR_EPS;
      if (this.footPlant && this.stepDt > 0) {
        // Aufgesetzt bleibt der Fuss stehen, wo er aufgesetzt hat (core/foot-plant). Festgehalten im Raum
        // des Elternteils (Platz), damit er stehen bleibt, wenn der Standort des Modells wandert.
        const parent = this.model.parent;
        const local = ankle.clone();
        parent?.worldToLocal(local);
        const res = rig.plant.step(
          [local.x, local.z],
          ankle.y - floor - rig.ankle,
          this.stepDt,
        );
        planted = res.planted;
        if (planted) {
          local.x = res.at[0];
          local.z = res.at[1];
          parent?.localToWorld(local);
          local.y = floor + rig.ankle;
          // Reicht das Bein weit nicht mehr bis dorthin (die Huefte ist weggegangen), macht der Fuss einen
          // Schritt zur Messung. Knapp zu kurz (gestreckt, Fuesse breit) bleibt er stehen, das Bein zeigt
          // gestreckt dorthin, der Fuss schwebt dann um wenige cm.
          if (local.distanceTo(hip) > rig.thigh + rig.shin + PLANT_REACH)
            rig.plant.release();
          else {
            ankle.set(local.x, floor + rig.ankle, local.z);
            this.pinned.push({
              rig,
              ankle: ankle.clone(),
              forward: forward.clone(),
              yaw: yaw.clone(),
            });
          }
        }
      } else rig.plant.reset();
      if (planted) ankle.y = floor + rig.ankle;
      const knee = twoBoneKnee(hip, ankle, rig.thigh, rig.shin, pole, forward);
      this.aim(rig.up, rig.leg, hip, knee);
      this.aim(rig.leg, rig.foot, knee, ankle);
      if (!planted && A && T) this.aim(rig.foot, rig.toe, A, T);
      // Fuss flach (nur mit dem Becken gedreht), wenn er aufsteht oder die Zehe sonst im Boden steckt.
      if (
        planted ||
        !A ||
        !T ||
        (rig.toe && this.pos(rig.toe, _v1).y < floor)
      ) {
        _q.copy(yaw).multiply(this.rest.get(rig.foot)!.world);
        rig.foot.parent!.getWorldQuaternion(_pq).invert();
        rig.foot.quaternion.copy(_pq).multiply(_q);
      }
    }
  }

  /**
   * Neutrale Hand aus der Ruhehaltung: jeder Fingerknochen um seine Scharnierachse zur Handflaeche hin
   * gebeugt. Seite der Handflaeche wie palmSide in der App (HandRules.swift): rechts -n, links +n.
   */
  private buildNeutralHand(
    side: (typeof SIDES)[number],
    hand: THREE.Bone,
    index: THREE.Bone,
    pinky: THREE.Bone,
  ): void {
    const w = this.pos(hand, new THREE.Vector3());
    const n = this.pos(index, new THREE.Vector3())
      .sub(w)
      .cross(this.pos(pinky, _v1).sub(w))
      .normalize();
    const palmar = side === "Right" ? n.negate() : n;
    for (const [name] of FINGERS) {
      const curl = name === "Thumb" ? NEUTRAL_THUMB : NEUTRAL_CURL;
      for (let k = 0; k < 3; k++) {
        const bone = this.bones[`${side}Hand${name}${k + 1}`],
          next = this.bones[`${side}Hand${name}${k + 2}`];
        if (!bone || !next) continue;
        const dir = this.pos(next, new THREE.Vector3())
          .sub(this.pos(bone, _v1))
          .normalize();
        const axis = dir.clone().cross(palmar); // dreht dir zur Handflaeche hin
        if (axis.lengthSq() < 1e-8) continue;
        // Achse in die lokalen Achsen des Knochens (Ruhe), dann lokal drehen
        axis
          .normalize()
          .applyQuaternion(this.rest.get(bone)!.world.clone().invert());
        this.neutral.set(
          bone,
          this.rest
            .get(bone)!
            .local.clone()
            .multiply(new THREE.Quaternion().setFromAxisAngle(axis, curl[k]!)),
        );
      }
    }
  }

  /** Hand ohne Messung: folgt dem Unterarm (Ruhedrehung), Finger in der neutralen Haltung. */
  private neutralHand(side: (typeof SIDES)[number]): void {
    const rig = this.hands[side];
    if (!rig) return;
    rig.hand.quaternion.copy(this.rest.get(rig.hand)!.local);
    for (const [name] of FINGERS) {
      for (let k = 1; k <= 3; k++) {
        const bone = this.bones[`${side}Hand${name}${k}`];
        const q = bone && this.neutral.get(bone);
        if (q) bone.quaternion.copy(q);
      }
    }
  }

  /**
   * Jeder Knochen dreht sich hoechstens mit MAX_TURN_SPEED und beschleunigt hoechstens mit
   * MAX_TURN_ACCEL Richtung seiner neuen Haltung. Normale Bewegungen kommen unveraendert durch.
   */
  private limitMotion(dt: number): void {
    for (const bone of this.rest.keys()) {
      const prev = this.motion.get(bone);
      if (!prev) {
        this.motion.set(bone, { q: bone.quaternion.clone(), step: 0 });
        continue;
      }
      const angle = prev.q.angleTo(bone.quaternion);
      const step = Math.min(
        angle,
        MAX_TURN_SPEED * dt,
        prev.step + MAX_TURN_ACCEL * dt * dt,
      );
      if (step < angle) {
        _q.copy(bone.quaternion);
        bone.quaternion.copy(prev.q).rotateTowards(_q, step);
      }
      prev.q.copy(bone.quaternion);
      prev.step = step;
    }
    this.model.updateMatrixWorld(true);
  }

  /** Kiefer oeffnen: um die Querachse des Kopfes, Kinn nach unten. Ohne Kiefergelenk (Roboter) nichts. */
  private openJaw(open: number): void {
    const jaw = this.bones.Jaw;
    if (!jaw || !(open > 0)) return;
    // Querachse des Kopfes in der Welt: die Ruhe-Querachse mit der Drehung des Kopfes seit der Ruhehaltung.
    const head = this.bones.Head;
    const turn = head
      .getWorldQuaternion(new THREE.Quaternion())
      .multiply(this.rest.get(head)!.world.clone().invert());
    const axis = _v1.copy(this.restLeft).applyQuaternion(turn);
    _q.setFromAxisAngle(axis, Math.min(1, open * JAW_GAIN) * JAW_MAX).multiply(
      jaw.getWorldQuaternion(_pq),
    );
    jaw.parent!.getWorldQuaternion(_pq).invert();
    jaw.quaternion.copy(_pq).multiply(_q);
  }

  /**
   * Knochen aus den Gelenkwinkeln von SMPL-X: Welt = Winkel * Glied * Ausrichtung * Ruhe. skip: diese
   * Knochen nicht (z. B. Huefte und Beine im Modus nur Oberkoerper). only: nur dieser Knochen.
   */
  private applyRot(
    rot: readonly (readonly number[])[],
    skip?: Set<string>,
    only?: THREE.Bone,
  ): void {
    for (const { bone, joint, alignInv } of this.rotBones) {
      if (
        (only && bone !== only) ||
        skip?.has(bone.name.replace(/^mixamorig:?/, ""))
      )
        continue;
      const q = rot[joint];
      if (!q || q.length !== 4 || !q.every(Number.isFinite)) continue;
      _q.set(q[0]!, q[1]!, q[2]!, q[3]!)
        .normalize()
        .multiply(alignInv)
        .multiply(this.toSmplx)
        .multiply(this.rest.get(bone)!.world);
      bone.parent!.getWorldQuaternion(_pq).invert();
      bone.quaternion.copy(_pq).multiply(_q);
    }
  }

  /** Hand und Finger aus den Fingerwinkeln (Handgelenk zuerst, dann die Glieder der Reihe nach). */
  private applyHandRot(
    side: (typeof SIDES)[number],
    rot: readonly (readonly number[])[],
  ): void {
    for (const { bone, idx, alignInv } of this.handRotBones[side]) {
      const q = rot[idx];
      if (!q || q.length !== 4 || !q.every(Number.isFinite)) continue;
      _q.set(q[0]!, q[1]!, q[2]!, q[3]!)
        .normalize()
        .multiply(alignInv)
        .multiply(this.toSmplx)
        .multiply(this.rest.get(bone)!.world);
      bone.parent!.getWorldQuaternion(_pq).invert();
      bone.quaternion.copy(_pq).multiply(_q);
    }
  }

  /** Merkt sich die aktuelle Haltung von Huefte und Beinen fuer den Modus "nur Oberkoerper". */
  holdLowerBody(): void {
    this.lowerPose = LOWER_BODY.flatMap((n) => {
      const bone = this.bones[n];
      return bone
        ? [[bone, bone.quaternion.clone()] as [THREE.Bone, THREE.Quaternion]]
        : [];
    });
  }

  /** P: 33 Koerperpunkte. hands: je 21 Handpunkte oder null. */
  apply(P: Points, hands: HandPoints = {}, options: ApplyOptions = {}): void {
    const b = this.bones;
    for (const [bone, rest] of this.rest) bone.quaternion.copy(rest.local);
    const upper = this.upperBodyOnly;
    if (upper && this.lowerPose)
      for (const [bone, q] of this.lowerPose) bone.quaternion.copy(q);

    const lSh = P[LM.lSh],
      rSh = P[LM.rSh];
    const lHip = upper ? null : P[LM.lHip],
      rHip = upper ? null : P[LM.rHip];
    const basis = new THREE.Quaternion();
    const left = new THREE.Vector3();
    const up = new THREE.Vector3();
    const a = new THREE.Vector3();
    const c = new THREE.Vector3();

    if (lSh && rSh && lHip && rHip) {
      up.subVectors(mid(lSh, rSh, a), mid(lHip, rHip, c));
      // Becken folgt der Hueftlinie, Oberkoerper der Schulterlinie.
      this.orient(b.Hips, basisQuat(left.subVectors(lHip, rHip), up, basis));
      this.orient(b.Spine, basisQuat(left.subVectors(lSh, rSh), up, basis));
    } else if (lSh && rSh) {
      // Nur Oberkoerper sichtbar (z.B. am Schreibtisch): Rumpf bleibt aufrecht.
      up.set(0, 1, 0);
      this.orient(b.Spine, basisQuat(left.subVectors(lSh, rSh), up, basis));
    }

    const nose = P[LM.nose],
      lEar = P[LM.lEar],
      rEar = P[LM.rEar];
    const face = options.face;
    const rot =
      options.rot && options.rot.length === ROT_JOINTS ? options.rot : null;
    // Gelenkwinkel: Rumpf, Kopf, Arme und Beine direkt. Nur Oberkoerper: Huefte und Beine bleiben.
    if (rot) this.applyRot(rot, upper ? ROT_LOWER : undefined);
    if (face) {
      this.orient(
        b.Head,
        basis.set(face.q[0], face.q[1], face.q[2], face.q[3]),
      );
      this.openJaw(face.jaw);
    } else if (rot) {
      // Kopf schon aus den Winkeln
    } else if (nose && lEar && rEar) {
      left.subVectors(lEar, rEar).normalize();
      const fwd = a
        .subVectors(nose, mid(lEar, rEar, c))
        .applyAxisAngle(left, -HEAD_PITCH_OFFSET);
      up.crossVectors(fwd, left);
      this.orient(b.Head, basisQuat(left, up, basis));
    }

    if (!rot) this.aimArms(P, lSh, rSh, options.dt);

    if (!upper) {
      if (!rot) this.aimLegs(P, lHip, rHip);
    }
    // Nur Oberkoerper ohne festgehaltene Haltung (z. B. SMPL-X-Mitlaeufer): Beine gerade.
    else if (!this.lowerPose) this.aimLegs(null, null, null);

    for (const side of SIDES) {
      const H = hands[side];
      const rig = this.hands[side];
      const fingerRot = options.handRot?.[side];
      if (fingerRot && fingerRot.length === HAND_ROT_JOINTS) {
        this.applyHandRot(side, fingerRot);
        continue;
      }
      const wrist = H?.[HAND.wrist],
        index = H?.[HAND.index],
        pinky = H?.[HAND.pinky];
      if (!H || !rig || !wrist || !index || !pinky) {
        // Ohne Fingermessung (aus, oder die Erkennung ist unsicher): neutrale Hand, weich dank limitMotion.
        // Mit Gelenkwinkeln dreht die Hand wie das Handgelenk von SMPL-X.
        this.neutralHand(side);
        if (rot && rig) this.applyRot(rot, undefined, rig.hand);
        continue;
      }
      handBasis(wrist, index, pinky, basis);
      // Ohne Messung folgt die Hand dem Unterarm (lokale Ruhedrehung); gemessen hoechstens MAX_WRIST_TURN davon weg.
      const follow = this.rest.get(rig.hand)!.local;
      _q.copy(basis)
        .multiply(rig.restBasisInv)
        .multiply(this.rest.get(rig.hand)!.world);
      rig.hand.parent!.getWorldQuaternion(_pq).invert();
      rig.hand.quaternion.copy(_pq).multiply(_q);
      if (follow.angleTo(rig.hand.quaternion) > MAX_WRIST_TURN) {
        rig.hand.quaternion.copy(
          follow.clone().rotateTowards(rig.hand.quaternion, MAX_WRIST_TURN),
        );
      }
      for (const [name, i0] of FINGERS) {
        for (let k = 0; k < 3; k++) {
          this.aim(
            b[`${side}Hand${name}${k + 1}`],
            b[`${side}Hand${name}${k + 2}`],
            H[i0 + k],
            H[i0 + k + 1],
          );
        }
      }
    }

    const height = options.height;
    this.pinned.length = 0;
    this.stepDt =
      options.dt !== undefined && options.dt > 0
        ? Math.min(options.dt, 0.1)
        : 0;
    if (height === null || height === undefined || !Number.isFinite(height)) {
      // Tiefster Fuss bleibt auf dem Boden.
      this.model.position.y = this.restFootY - this.lowestFoot();
    } else this.standAt(height, upper ? null : P, lHip, rHip);

    if (options.dt !== undefined && options.dt > 0)
      this.limitMotion(Math.min(options.dt, 0.1));
    this.repin();

    for (const f of this.followers) {
      f.upperBodyOnly = upper;
      // gleicher Standort wie hier, damit festgehaltene Fuesse auch beim Mitlaeufer stehen bleiben
      f.model.position.x = this.model.position.x;
      f.model.position.z = this.model.position.z;
      f.footPlant = this.footPlant;
      f.apply(P, hands, options);
    }
  }
}
