// Erzeugt die Golden-Daten fuer CoreMathTests.swift: rechnet web/src/core mit festen Eingaben
// und speichert Eingaben und Ergebnisse als JSON. Die Swift-Tests rechnen dieselben Eingaben
// und vergleichen (Toleranz 1e-9, bei iterativen Verfahren 1e-6).
//
// Aufruf aus der Wurzel des Repos (Node 23.6 oder neuer, Typen werden eingebaut entfernt):
//   node --import ./app/Kit/Tests/fixtures-gen/ts-resolve.mjs app/Kit/Tests/fixtures-gen/core-math.ts
// Ausgabe: app/Kit/Tests/SplattwinKitTests/Fixtures/core-math/core-math.json
import { mkdirSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

import { SkeletonEKF } from '../../../../web/src/core/ekf.ts';
import { KalmanPoint } from '../../../../web/src/core/kalman.ts';
import type { Landmark } from '../../../../web/src/core/landmarks.ts';
import { inverse, solve } from '../../../../web/src/core/linalg.ts';
import { buildObs, type CameraModel, calibrationFrame, estimateRoot, measureMono, measureStereo } from '../../../../web/src/core/measure.ts';
import { OneEuroGroup, OneEuroPoint, smoothingParams } from '../../../../web/src/core/one-euro.ts';
import {
  type CalibrationFrame,
  calibrate,
  focalFromFov,
  hornRotation,
  normalizePoint,
  rodrigues,
  solveTranslation,
  triangulate,
  undistort,
} from '../../../../web/src/core/stereo.ts';
import { project, random, skeleton, toB, yaw } from '../../../../web/src/core/testing.ts';
import { add, type Mat3, mulMV, type Vec3 } from '../../../../web/src/core/vec.ts';

const here = dirname(fileURLToPath(import.meta.url));
const out = join(here, '../SplattwinKitTests/Fixtures/core-math/core-math.json');

const rnd = random(42);
const noise = (s: number) => (rnd() - 0.5) * 2 * s;
const lm = (p: Vec3, visibility = 1): Landmark => ({ x: p[0], y: p[1], z: p[2], visibility });

// --- Kameras: A Lochkamera, B kalibriert mit Verzeichnung (wie CameraSetup in web/src/tracking)
const camAInfo = { aspect: 16 / 9, focal: 1.2 };
const camBInfo = { aspect: 4 / 3, fx: 1.05, fy: 1.4, cx: 0.51, cy: 0.49, dist: [0.05, -0.02, 0.001, -0.0005, 0.003] };
const camA: CameraModel = { ...camAInfo, normalize: (p) => normalizePoint(p, camAInfo.aspect, camAInfo.focal) };
const camB: CameraModel = {
  aspect: camBInfo.aspect,
  focal: camBInfo.fy,
  normalize: (p) => undistort((p.x - camBInfo.cx) / camBInfo.fx, (p.y - camBInfo.cy) / camBInfo.fy, camBInfo.dist),
};
const R = yaw(-30);
const T: Vec3 = [1, 0, 0.2];

/** Bildpunkt (0..1) von Kamera A fuer einen Punkt in deren Koordinaten. */
const imageA = (p: Vec3, vis: number): Landmark => {
  const [u, v] = project(p);
  return lm([(u * camAInfo.focal) / camAInfo.aspect + 0.5 + noise(0.002), v * camAInfo.focal + 0.5 + noise(0.002), 0], vis);
};
/** Bildpunkt von Kamera B: Verzeichnung vorwaerts, dann Pixel (0..1). */
const imageB = (p: Vec3, vis: number): Landmark => {
  const [x, y] = project(p);
  const [k1, k2, p1, p2, k3] = camBInfo.dist;
  const r2 = x * x + y * y;
  const radial = 1 + k1 * r2 + k2 * r2 * r2 + k3 * r2 ** 3;
  const xd = x * radial + 2 * p1 * x * y + p2 * (r2 + 2 * x * x);
  const yd = y * radial + p1 * (r2 + 2 * y * y) + 2 * p2 * x * y;
  return lm([xd * camBInfo.fx + camBInfo.cx + noise(0.002), yd * camBInfo.fy + camBInfo.cy + noise(0.002), 0], vis);
};

const body = skeleton();

/** Szene zum Zeitpunkt t (ms): Landmarks beider Kameras mit Rauschen. */
function scene(t: number) {
  const hip: Vec3 = [0.3 * Math.sin(t / 900), 0.1 + 0.05 * Math.sin(t / 400), 3 + 0.3 * Math.cos(t / 900)];
  const turn = yaw(20 * Math.sin(t / 1500));
  const W = body.map((p) => mulMV(turn, p));
  const vis = W.map(() => (rnd() < 0.1 ? 0.2 + 0.3 * rnd() : 0.7 + 0.3 * rnd()));
  const worldA = W.map((w, i) => lm([w[0] + noise(0.01), w[1] + noise(0.01), w[2] + noise(0.03)], vis[i]));
  const worldB = W.map((w, i) => {
    const b = mulMV(R, w);
    return lm([b[0] + noise(0.01), b[1] + noise(0.01), b[2] + noise(0.03)], vis[i]);
  });
  const imgA = W.map((w, i) => imageA(add(hip, w), vis[i]));
  const imgB = W.map((w, i) => imageB(toB(add(hip, w), R, T), vis[i]));
  return { worldA, imgA, worldB, imgB };
}

const fixtures: Record<string, unknown> = {};

// --- linalg
{
  const n = 6;
  const M = Array.from({ length: n }, (_, i) => Array.from({ length: n }, (_, j) => noise(1) + (i === j ? 3 : 0)));
  const b = Array.from({ length: n }, () => noise(2));
  fixtures.linalg = { M, b, inverse: inverse(M), solve: solve(M, b) };
}

// --- Kalman
{
  const zs: (Vec3 | null)[] = [];
  const dts: number[] = [];
  for (let k = 0; k < 120; k++) {
    zs.push(k % 11 === 5 ? null : [Math.sin(k / 10) + noise(0.02), 0.5 * k / 30 + noise(0.02), noise(0.02)]);
    dts.push(1 / 30 + noise(0.004));
  }
  const f = new KalmanPoint();
  const steps = zs.map((z, k) => {
    const p = f.step(z, dts[k], 6, 0.02);
    return { p: p ? [...p] : null, v: [...f.v], P: [...f.P] };
  });
  fixtures.kalman = { sigmaA: 6, sigmaZ: 0.02, zs, dts, steps };
}

// --- One-Euro
{
  const params = smoothingParams(0.6)!;
  const ps: (Vec3 | null)[] = [];
  const dts: number[] = [];
  for (let k = 0; k < 200; k++) {
    ps.push(k === 120 ? null : [0.5 * Math.sin(k / 15) + noise(0.01), noise(0.01), (k > 100 ? 1 : 0) + noise(0.01)]);
    dts.push(k === 60 ? 0 : 1 / 30 + noise(0.003));
  }
  const f = new OneEuroPoint();
  const outPoint = ps.map((p, k) => {
    const r = f.step(p, dts[k], params);
    return r ? [...r] : null;
  });
  const g = new OneEuroGroup(3);
  const gp = smoothingParams(0.3);
  const groupIn = ps.slice(0, 50).map((p, k): (Vec3 | null)[] | null => (k === 30 ? null : [p, k % 7 === 0 ? null : [k * 0.01, 0, 0], [0, k * 0.02, noise(0.05)]]));
  const groupOut = groupIn.map((pts, k) => g.step(pts, dts[k], gp)?.map((v) => (v ? [...v] : null)) ?? null);
  fixtures.oneEuro = {
    levels: [0, 0.2, 0.6, 1, 1.5].map((l) => ({ level: l, params: smoothingParams(l) })),
    params,
    ps,
    dts,
    out: outPoint,
    groupLevel: 0.3,
    groupIn,
    groupOut,
  };
}

// --- Stereo-Bausteine
{
  const X: Vec3 = [0.2, -0.3, 2.5];
  const nA = project(X);
  const nB = project(toB(X, R, T));
  const tri = [{ nA, nB, X: triangulate(nA, nB, R, T) }, { nA: [0.1, 0.05], nB: [0.3, 0.02], X: triangulate([0.1, 0.05], [0.3, 0.02], R, T) }];
  const rod = [[0.3, -0.2, 0.5], [0, 0, 0], [1e-13, 0, 0], [-1.2, 0.4, 2.0]].map((w) => ({ w, R: rodrigues(w as Vec3) }));
  const dist = [0.1, -0.2, 0.001, -0.002, 0.05];
  const und = [[0.3, -0.2], [0.05, 0.4], [-0.5, -0.5]].map(([x, y]) => ({ xd: x, yd: y, dist, n: undistort(x, y, dist) }));
  const pts = body.map((p) => add(p, [noise(0.02), noise(0.02), noise(0.02)]));
  const horn = { a: pts, b: pts.map((p) => add(mulMV(R, p), [noise(0.01), noise(0.01), noise(0.01)])) };
  const W = body.slice(0, 13);
  const nW = W.map((w) => project(add(w, [0.3, -0.1, 3.2])));
  fixtures.stereoParts = {
    R,
    T,
    triangulate: tri,
    rodrigues: rod,
    undistort: und,
    horn: { ...horn, R: hornRotation(horn.a, horn.b) },
    solveTranslation: { W, n: nW, t: solveTranslation(W, nW) },
    focalFromFov: [40, 50, 63.5].map((fov) => ({ fov, focal: focalFromFov(fov) })),
  };
}

// --- estimateRoot und measureMono
{
  const cases = [
    { hip: [0.4, 0, 3.2] as Vec3, crop: 1.01 },
    { hip: [0.1, 0.6, 2.2] as Vec3, crop: 0.8 },
    { hip: [-0.3, 0.2, 4] as Vec3, crop: 1.01 },
  ].map(({ hip, crop }) => {
    const world = body.map((p) => lm([p[0] + noise(0.01), p[1] + noise(0.01), p[2] + noise(0.02)], 0.6 + 0.4 * rnd()));
    const img = body.map((p) => imageA(add(hip, p), 0.6 + 0.4 * rnd())).map((l) => (l.y > crop ? { ...l, y: 2 } : l));
    img[5]!.visibility = 0.1;
    world[14]!.visibility = 0.3; // Ellbogen rechts unsicher
    const mono = measureMono(world, img, camA);
    return { world, img, root: estimateRoot(img, world, camA), mono: { pts: mono.pts, vis: mono.vis, root: mono.root, nTri: mono.nTri } };
  });
  fixtures.mono = { cam: camAInfo, cases };
}

// --- measureStereo und calibrationFrame
{
  const cases = [0, 400, 1300].map((t) => {
    const s = scene(t);
    const m = measureStereo(s.worldA, s.imgA, s.worldB, s.imgB, { R, T }, camA, camB);
    const cf = calibrationFrame(s.worldA, s.imgA, s.worldB, s.imgB, camA, camB);
    return { ...s, measurement: m, calibrationFrame: cf };
  });
  fixtures.stereo = { camA: camAInfo, camB: camBInfo, R, T, cases };
}

// --- Stereo-Kalibrierung aus 40 Bildern mit Rauschen und zwei vertauschten Gelenken
{
  const R2 = yaw(-35);
  const T2: Vec3 = [1.1, 0.05, 0.3];
  const frames: CalibrationFrame[] = [];
  const joints = [0, 11, 12, 13, 14, 15, 16, 23, 24, 25, 26, 27, 28];
  for (let k = 0; k < 40; k++) {
    const hip: Vec3 = [(rnd() - 0.5) * 1.2, (rnd() - 0.5) * 0.3, 3 + rnd() * 1.5];
    const turn = yaw((rnd() - 0.5) * 60);
    const WA = joints.map((i) => mulMV(turn, body[i]!));
    const XA = WA.map((w) => add(hip, w));
    const nA = XA.map((X) => project(X).map((v) => v + noise(0.001)) as [number, number]);
    const nB = XA.map((X) => project(toB(X, R2, T2)).map((v) => v + noise(0.001)) as [number, number]);
    if (k % 9 === 4) [nB[1], nB[2]] = [nB[2]!, nB[1]!]; // links/rechts vertauscht
    frames.push({
      nA,
      nB,
      WA: WA.map((w) => add(w, [noise(0.01), noise(0.01), noise(0.02)])),
      WB: WA.map((w) => add(mulMV(R2, w), [noise(0.01), noise(0.01), noise(0.02)])),
    });
  }
  const c = calibrate(frames);
  fixtures.calibrate = { frames, result: c, truth: { R: R2, T: T2 } };
}

// --- EKF ueber 60 Bilder mit zwei Kameras (A bei 33 k ms, B jeweils 11 ms spaeter)
{
  const params = { sigmaA: 3, sigmaZ: 0.015 };
  const ekf = new SkeletonEKF(33);
  const frames: unknown[] = [];
  let init: (Vec3 | null)[] | null = null;
  for (let k = 0; k < 60; k++) {
    const tA = 33 * k;
    const tB = tA + 11;
    const a = scene(tA);
    const b = scene(tB);
    if (k === 30) b.imgB[16] = { ...b.imgB[16]!, x: b.imgB[16]!.x + 0.3 }; // Ausreisser Handgelenk
    if (k >= 40 && k < 46) a.imgA[15] = { ...a.imgA[15]!, x: 1.5 }; // Handgelenk links ausserhalb des Bildes
    if (k === 0) init = measureStereo(a.worldA, a.imgA, b.worldB, b.imgB, { R, T }, camA, camB)?.abs ?? null;
    const initFn = init ? (i: number) => init![i] : null;
    ekf.updateCamera(tA, buildObs(a.worldA, a.imgA, camA, null), [1, 0, 0, 0, 1, 0, 0, 0, 1] as Mat3, [0, 0, 0], { ...params, init: initFn });
    const afterA = { positions: ekf.positions(), rejected: ekf.rejected, offset: ekf.offset };
    ekf.updateCamera(tB, buildObs(b.worldB, b.imgB, camB, R), R, T, params);
    const afterB = { positions: ekf.positions(), rejected: ekf.rejected, offset: ekf.offset };
    frames.push({ tA, tB, worldA: a.worldA, imgA: a.imgA, worldB: b.worldB, imgB: b.imgB, afterA, afterB });
  }
  fixtures.ekf = { camA: camAInfo, camB: camBInfo, R, T, params, frames };
}

mkdirSync(dirname(out), { recursive: true });
writeFileSync(out, JSON.stringify(fixtures));
console.log(`geschrieben: ${out}`);
