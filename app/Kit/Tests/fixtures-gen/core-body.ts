// Goldene Werte fuer den Swift-Port von web/src/core (pose-hold, body-limits, height, settle, face, hands, turn).
// Fuehrt den TypeScript-Code mit festen Eingaben aus und schreibt Ein- und Ausgaben als JSON nach
// app/Kit/Tests/SplattwinKitTests/Fixtures/core-body/. Die Swift-Tests (CoreBodyTests) vergleichen mit Toleranz 1e-9.
//
// Aufruf: cd web && npx vite-node ../app/Kit/Tests/fixtures-gen/core-body.ts   (sonst npx tsx)
import { mkdirSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { limitBody, limitKnee, type LimitReport } from '../../../../web/src/core/body-limits';
import { headCrop, mixFace, mixQuat, quatFromMatrix, type FacePose, type Quat } from '../../../../web/src/core/face';
import { assignHands } from '../../../../web/src/core/hands';
import { StandingHeight } from '../../../../web/src/core/height';
import { toThree, type Landmark } from '../../../../web/src/core/landmarks';
import { PoseHold, torsoBasis } from '../../../../web/src/core/pose-hold';
import { Settle } from '../../../../web/src/core/settle';
import { random, skeleton } from '../../../../web/src/core/testing';
import { shoulderYaw, TurnCounter, wrapDegrees } from '../../../../web/src/core/turn';
import type { Vec3 } from '../../../../web/src/core/vec';

const here = dirname(fileURLToPath(import.meta.url));
const outDir = join(here, '..', 'SplattwinKitTests', 'Fixtures', 'core-body');
mkdirSync(outDir, { recursive: true });

const rnd = random(2101);
const uni = (a: number, b: number) => a + (b - a) * rnd();
const write = (name: string, data: unknown) => {
  writeFileSync(join(outDir, `${name}.json`), JSON.stringify(data) + '\n');
  console.log(`${name}.json`);
};

/** Dreht p um die senkrechte Achse (y) um a. */
const yawRot = (p: Vec3, a: number): Vec3 => [p[0] * Math.cos(a) + p[2] * Math.sin(a), p[1], -p[0] * Math.sin(a) + p[2] * Math.cos(a)];
/** Stehende Person in Avatar-Achsen (aus dem Test-Skelett), mit Rauschen, Drehung und Verschiebung. */
function person(a: number, shift: Vec3, noise: number): Vec3[] {
  return skeleton().map((p) => {
    const q = toThree({ x: p[0], y: p[1], z: p[2] });
    const r = yawRot([q[0] + uni(-noise, noise), q[1] + uni(-noise, noise), q[2] + uni(-noise, noise)], a);
    return [r[0] + shift[0], r[1] + shift[1], r[2] + shift[2]];
  });
}

// --- pose-hold: Folge von Bildern mit verlorenen Gelenken, Drehung, Bildern ohne Person ---
{
  const h = new PoseHold(0.5);
  const steps: unknown[] = [];
  let a = 0;
  for (let k = 0; k < 120; k++) {
    a += uni(-0.05, 0.12);
    const dt = uni(0.02, 0.06);
    let input: (Vec3 | null)[] | null = person(a, [uni(-0.02, 0.02), uni(-0.02, 0.02), 0], 0.01);
    // Gelenke fallen in Bloecken weg, damit das Halten und das Aufgeben vorkommen
    const phase = Math.floor(k / 15) % 4;
    input = input.map((p, i) => {
      if (phase === 1 && [13, 15, 17, 19, 21].includes(i)) return null; // linker Arm weg
      if (phase === 2 && i >= 25) return null; // Beine weg
      if (phase === 3 && [11, 12].includes(i) && k % 3 === 0) return null; // Schultern flackern
      return rnd() < 0.08 ? null : p;
    });
    if (k >= 100 && k < 104) input = null; // Person ganz weg
    if (k >= 104 && k < 106) input = input!.map((p, i) => ([11, 12, 23, 24].includes(i) ? null : p)); // Rumpf weg
    const output = h.step(input, dt);
    steps.push({ input, dt, output });
  }
  const hand: Vec3[] = Array.from({ length: 21 }, (_, i) => [0.3 + 0.01 * Math.sin(i), -0.01 * i, 0.02 * Math.cos(i)]);
  const handSteps: unknown[] = [];
  for (let k = 0; k < 60; k++) {
    const side = k % 2 ? 'Right' : 'Left';
    const visible = k < 10 || (k > 40 && k < 44);
    const input = visible ? hand.map((p) => [p[0] + uni(-0.01, 0.01), p[1], p[2]] as Vec3) : null;
    const wrist: Vec3 | null = k === 20 ? null : [uni(0.2, 0.4), uni(-0.1, 0.1), uni(-0.1, 0.1)];
    const dt = uni(0.02, 0.06);
    handSteps.push({ side, input, wrist, dt, output: h.stepHand(side, input, wrist, dt) });
  }
  const basis = Array.from({ length: 20 }, () => {
    const pts: (Vec3 | null)[] = person(uni(-3, 3), [0, 0, 0], 0.05).map((p) => (rnd() < 0.2 ? null : p));
    return { input: pts, output: torsoBasis(pts) };
  });
  write('pose-hold', { maxHoldS: 0.5, steps, handSteps, basis });
}

// --- body-limits: Haende im Rumpf und am Kopf, Knie durchgedrueckt ---
{
  const cases: unknown[] = [];
  for (let k = 0; k < 80; k++) {
    const a = uni(-Math.PI, Math.PI);
    const P: (Vec3 | null)[] = person(a, [uni(-1, 1), uni(-0.3, 0.3), uni(-1, 1)], 0.01);
    const c = P[0]!; // Kopf
    const mid: Vec3 = [(P[11]![0] + P[24]![0]) / 2, (P[11]![1] + P[24]![1]) / 2, (P[11]![2] + P[24]![2]) / 2];
    const near = (base: Vec3, r: number): Vec3 => [base[0] + uni(-r, r), base[1] + uni(-r, r), base[2] + uni(-r, r)];
    if (k % 4 === 0) P[15] = near(mid, 0.15);
    if (k % 4 === 1) P[16] = near(c, 0.12);
    if (k % 4 === 2) P[13] = near(mid, 0.1);
    if (k % 5 === 0) P[27] = near(P[25]!, 0.45); // Knoechel irgendwo um das Knie
    if (k % 7 === 0) P[16] = [...mid] as Vec3; // genau in der Mitte
    if (k % 11 === 3) P[7] = null; // ohne Kopf
    if (k % 13 === 5) P[11] = null; // ohne Rumpf: unveraendert
    const report: LimitReport = { pushed: 0, knees: 0 };
    cases.push({ input: P, output: limitBody(P, report), report });
  }
  const knees: unknown[] = [];
  for (let k = 0; k < 60; k++) {
    const H: Vec3 = [uni(-0.2, 0.2), uni(-0.1, 0.1), uni(-0.1, 0.1)];
    const K: Vec3 = [H[0] + uni(-0.05, 0.05), H[1] - 0.45, H[2] + uni(-0.1, 0.1)];
    const b = uni(-1.2, 1.2);
    const A: Vec3 = [K[0] + uni(-0.1, 0.1), K[1] - 0.4 * Math.cos(b), K[2] + 0.4 * Math.sin(b)];
    const left: Vec3 = [Math.cos(uni(-0.5, 0.5)), 0, Math.sin(uni(-0.5, 0.5))];
    knees.push({ H, K, A, left, output: limitKnee(H, K, A, left) });
  }
  write('body-limits', { cases, knees, nullInput: limitBody(null) });
}

// --- height ---
{
  const h = new StandingHeight();
  const steps: unknown[] = [];
  const seq: (number | null)[] = [
    1.9, 0.4, 1.5, 0.9,
    ...Array.from({ length: 12 }, () => 1.0 + uni(-0.01, 0.01)),
    ...Array.from({ length: 10 }, () => 0.7 + uni(-0.02, 0.02)), // Hocke
    ...Array.from({ length: 12 }, () => 1.3), // Sprung
    ...Array.from({ length: 60 }, () => 1.2 + uni(-0.005, 0.005)), // neues Stehen
    ...Array.from({ length: 5 }, () => null),
    1.1,
    ...Array.from({ length: 40 }, () => null), // weg: Neubeginn
    ...Array.from({ length: 12 }, () => 0.9 + uni(-0.01, 0.01)),
  ];
  for (const y of seq) {
    const dt = uni(0.02, 0.05);
    steps.push({ y, dt, output: h.step(y, dt) });
  }
  write('height', { steps });
}

// --- settle ---
{
  const runs = [
    { frames: 8, spread: 0.15 },
    { frames: 4, spread: 0.1 },
  ].map(({ frames, spread }) => {
    const s = new Settle(frames, spread);
    const steps: unknown[] = [];
    for (let k = 0; k < 40; k++) {
      const far = k < 6 || (k > 25 && k < 28);
      const r = far ? 2 : 0.03;
      const p: Vec3 | null = k === 15 ? null : [uni(-r, r), 1 + uni(-r, r), -3 + uni(-r, r)];
      steps.push({ input: p, output: s.step(p) });
    }
    return { frames, spread, steps };
  });
  write('settle', { runs });
}

// --- face ---
{
  /** 4x4 spaltenweise aus Drehung (Achse, Winkel), Skalierung und Verschiebung. */
  function matrix(axis: Vec3, angle: number, s: number): number[] {
    const n = Math.hypot(...axis);
    const [x, y, z] = axis.map((v) => v / n) as Vec3;
    const c = Math.cos(angle),
      si = Math.sin(angle),
      t = 1 - c;
    const R = [
      [t * x * x + c, t * x * y - si * z, t * x * z + si * y],
      [t * x * y + si * z, t * y * y + c, t * y * z - si * x],
      [t * x * z - si * y, t * y * z + si * x, t * z * z + c],
    ];
    const m: number[] = [];
    for (let col = 0; col < 3; col++) m.push(R[0]![col]! * s, R[1]![col]! * s, R[2]![col]! * s, 0);
    m.push(uni(-5, 5), uni(-5, 5), uni(-40, -10), 1);
    return m;
  }
  const quats = Array.from({ length: 60 }, (_, k) => {
    // grosse Winkel um x, y, z fuer alle Zweige der Umrechnung
    const axis: Vec3 = k % 4 === 0 ? [1, uni(-0.1, 0.1), 0] : k % 4 === 1 ? [0, 1, uni(-0.1, 0.1)] : k % 4 === 2 ? [uni(-0.1, 0.1), 0, 1] : [uni(-1, 1), uni(-1, 1), uni(-1, 1)];
    const m = matrix(axis, uni(-Math.PI, Math.PI), uni(0.5, 4));
    return { m, output: quatFromMatrix(m) };
  });
  quats.push({ m: [3, 0, 0, 0, 0, 3, 0, 0, 0, 0, 3, 0, 1, 2, -30, 1], output: quatFromMatrix([3, 0, 0, 0, 0, 3, 0, 0, 0, 0, 3, 0, 1, 2, -30, 1]) });
  const randomQuat = (): Quat => quatFromMatrix(matrix([uni(-1, 1), uni(-1, 1), uni(-1, 1)], uni(-Math.PI, Math.PI), 1));
  const mixes = Array.from({ length: 30 }, () => {
    const a = randomQuat(),
      b = randomQuat(),
      k = uni(0, 1);
    return { a, b, k, output: mixQuat(a, b, k) };
  });
  const faces = Array.from({ length: 10 }, (_, i) => {
    const a: FacePose | null = i % 4 === 0 ? null : { q: randomQuat(), jaw: uni(0, 1) };
    const b: FacePose | null = i % 5 === 1 ? null : { q: randomQuat(), jaw: uni(0, 1) };
    const k = uni(0, 1);
    return { a, b, k, output: mixFace(a, b, k) };
  });
  const crops = Array.from({ length: 30 }, (_, i) => {
    const img: Landmark[] = Array.from({ length: 33 }, () => ({ x: uni(0, 1), y: uni(0, 1), z: 0, visibility: 1 }));
    const cx = uni(-0.1, 1.1),
      cy = uni(-0.1, 1.1);
    img[0] = { x: cx, y: cy, z: 0, visibility: i % 9 === 4 ? 0.3 : uni(0.5, 1) };
    img[7] = { x: cx + uni(0, 0.05), y: cy - uni(0, 0.02), z: 0, visibility: 1 };
    img[8] = { x: cx - uni(0, 0.05), y: cy - uni(0, 0.02), z: 0, visibility: 1 };
    img[11] = { x: cx + uni(0, 0.2), y: cy + uni(0.05, 0.15), z: 0, visibility: 1 };
    img[12] = { x: cx - uni(0, 0.2), y: cy + uni(0.05, 0.15), z: 0, visibility: 1 };
    const width = i % 2 ? 1920 : 720,
      height = i % 2 ? 1080 : 1280;
    return { img, width, height, output: headCrop(img, width, height) };
  });
  write('face', { quats, mixes, faces, crops });
}

// --- hands ---
{
  const lm = (x: number, y: number, z = 0): Landmark => ({ x, y, z, visibility: 1 });
  const cases = Array.from({ length: 40 }, (_, k) => {
    const img = Array.from({ length: 33 }, () => lm(uni(0, 1), uni(0, 1)));
    const n = k % 4; // 0 bis 3 Haende
    const hands = Array.from({ length: n }, (_, h) => {
      const target = img[h % 2 ? 16 : 15]!;
      const off = k % 3 === 0 ? 0.3 : 0.08;
      const wx = target.x + uni(-off, off),
        wy = target.y + uni(-off, off);
      return {
        handedness: rnd() < 0.5 ? 'Left' : 'Right',
        score: uni(0.5, 1),
        image: Array.from({ length: 21 }, (_, i) => lm(i === 0 ? wx : wx + uni(-0.05, 0.05), i === 0 ? wy : wy + uni(-0.05, 0.05), uni(-0.1, 0.1))),
        world: Array.from({ length: 21 }, () => lm(uni(-0.1, 0.1), uni(-0.1, 0.1), uni(-0.1, 0.1))),
      };
    });
    const output = assignHands({ landmarks: hands.map((h) => h.image), worldLandmarks: hands.map((h) => h.world) }, img);
    return { img, hands, output };
  });
  write('hands', { cases });
}

// --- turn ---
{
  const wraps = [-725, -540, -190, -180, -179.5, 0, 10, 179.9, 180, 190, 360, 539, 540, 1000.25].concat(Array.from({ length: 20 }, () => uni(-1000, 1000)));
  const wrap = wraps.map((deg) => ({ deg, output: wrapDegrees(deg) }));
  const yaws = Array.from({ length: 20 }, () => {
    const world = Array.from({ length: 33 }, () => ({ x: uni(-1, 1), y: uni(-1, 1), z: uni(-1, 1), visibility: 1 }));
    return { world, output: shoulderYaw(world) };
  });
  const c = new TurnCounter(5, 0);
  let t = 0,
    yaw = 5;
  const steps: unknown[] = [];
  for (let k = 0; k < 200; k++) {
    t += k % 37 === 5 ? 0 : uni(20, 60); // manchmal gleiche Zeit
    yaw = wrapDegrees(yaw + uni(-2, 8));
    const y = k % 17 === 3 ? null : k % 23 === 7 ? wrapDegrees(yaw + 180) : yaw;
    c.update(y, t);
    steps.push({ yaw: y, now: t, turned: c.turned, speed: c.speed, fraction: c.fraction });
  }
  write('turn', { wrap, yaws, counter: { yaw: 5, now: 0, steps } });
}
