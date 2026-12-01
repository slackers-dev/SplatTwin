// Erzeugt die Golden-Daten fuer TrackerTests.swift: laesst den echten Tracker aus
// web/src/tracking/tracker.ts mit einer festen Folge synthetischer Erkennungen beider Kameras
// laufen (eine Kamera, Kalibrierung, Stereo, Ausfall und Verspaetung von B, Person weg,
// fehlgeschlagene Kalibrierung) und speichert Eingaben und TrackFrames als JSON.
// Erkennung, Video und Kameras werden durch einfache Attrappen ersetzt.
//
// Aufruf aus der Wurzel des Repos (Node 23.6 oder neuer; tracker.ts braucht transform-types
// wegen der Konstruktor-Parameter):
//   node --experimental-transform-types --import ./app/Kit/Tests/fixtures-gen/ts-resolve.mjs app/Kit/Tests/fixtures-gen/tracker.ts
// Ausgabe: app/Kit/Tests/SplattwinKitTests/Fixtures/tracker/tracker.json
import { mkdirSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

import type { FacePose } from '../../../../web/src/core/face.ts';
import type { HandDetection } from '../../../../web/src/core/hands.ts';
import type { Landmark } from '../../../../web/src/core/landmarks.ts';
import type { CameraModel } from '../../../../web/src/core/measure.ts';
import { focalFromFov, normalizePoint, undistort } from '../../../../web/src/core/stereo.ts';
import { random, skeleton, yaw } from '../../../../web/src/core/testing.ts';
import { add, mulMV, scale, sub, type Vec3 } from '../../../../web/src/core/vec.ts';
import type { Detection } from '../../../../web/src/tracking/detection.ts';
import { type TrackFrame, Tracker, type TrackSettings } from '../../../../web/src/tracking/tracker.ts';

const here = dirname(fileURLToPath(import.meta.url));
const out = join(here, '../SplattwinKitTests/Fixtures/tracker/tracker.json');

const rnd = random(2101);
const noise = (s: number) => (rnd() - 0.5) * 2 * s;
const r5 = (x: number) => Math.round(x * 1e5) / 1e5;

// --- Kameras: A ohne Kameradaten (Oeffnungswinkel 50 Grad), B mit Kameradaten der App
const A = { width: 1920, height: 1080, fov: 50 };
const B = { width: 1280, height: 720, k: { fx: 1000 / 1280, fy: 1000 / 720, cx: 0.5, cy: 0.5, dist: [0, 0, 0, 0, 0] } };
const focalA = focalFromFov(A.fov);
const modelA: CameraModel = { aspect: A.width / A.height, focal: focalA, normalize: (p) => normalizePoint(p, A.width / A.height, focalA) };
const modelB: CameraModel = {
  aspect: B.width / B.height,
  focal: B.k.fy,
  normalize: (p) => undistort((p.x - B.k.cx) / B.k.fx, (p.y - B.k.cy) / B.k.fy, B.k.dist),
};
const cameras = { model: (cam: 'A' | 'B') => (cam === 'A' ? modelA : modelB) };

// Kamera B: x_B = R x_A + T, steht rechts vorne und schaut zur Person.
const RB = yaw(35);
const centerB: Vec3 = [1.8, -0.1, 0.4];
const TB = scale(mulMV(RB, centerB), -1);

// --- Szene: Person geht herum, dreht sich etwas, winkt, geht in die Knie
const base = skeleton();
function body(t: number): { root: Vec3; rel: Vec3[] } {
  const s = t / 1000;
  const root: Vec3 = [0.3 * Math.sin(0.4 * s), 0.1 + 0.08 * Math.max(0, Math.sin(0.7 * s)), 3 + 0.4 * Math.cos(0.3 * s)];
  const R = yaw(15 * Math.sin(0.5 * s));
  const rel = base.map((p, i) => {
    let q = p;
    if (i === 15 || i === 13) q = add(q, [0.05 * Math.sin(2 * s), -0.25 * Math.max(0, Math.sin(1.3 * s)) * (i === 15 ? 1 : 0.5), 0]);
    if (i === 16 || i === 14) q = add(q, [-0.05 * Math.sin(1.7 * s), -0.2 * Math.max(0, Math.cos(1.1 * s)) * (i === 16 ? 1 : 0.5), 0.03]);
    if (i === 25 || i === 26) q = add(q, [0, 0, -0.06 * Math.max(0, Math.sin(0.7 * s))]);
    return mulMV(R, q);
  });
  return { root, rel };
}

function toImage(cam: 'A' | 'B', X: Vec3): { x: number; y: number } {
  const nx = X[0] / X[2],
    ny = X[1] / X[2];
  if (cam === 'A') return { x: 0.5 + (nx * focalA) / modelA.aspect, y: 0.5 + ny * focalA };
  return { x: B.k.cx + nx * B.k.fx, y: B.k.cy + ny * B.k.fy };
}

interface HandIn {
  img: { x: number; y: number }[];
  world: Vec3[];
}
interface DetIn {
  t: number;
  stamp: number;
  width: number;
  height: number;
  /** je Gelenk [x, y, wx, wy, wz, vis] */
  lm: number[][] | null;
  hands: HandIn[] | null;
  face: FacePose | null;
}

/** Hand: 21 Punkte als kleiner Faecher um das Handgelenk (Weltpunkte relativ zur Hand). */
function handAt(cam: 'A' | 'B', wristCam: Vec3, side: number, s: number): HandIn {
  const world: Vec3[] = [];
  const img: { x: number; y: number }[] = [];
  for (let j = 0; j < 21; j++) {
    const finger = j === 0 ? 0 : Math.floor((j - 1) / 4);
    const seg = j === 0 ? 0 : ((j - 1) % 4) + 1;
    const w: Vec3 = [r5(side * (0.02 * finger - 0.04) + noise(0.002)), r5(0.022 * seg + 0.01 * Math.sin(s + finger)), r5(0.01 * finger + noise(0.002))];
    world.push(w);
    const p = toImage(cam, add(wristCam, w));
    img.push({ x: r5(p.x + noise(0.002)), y: r5(p.y + noise(0.002)) });
  }
  return { img, world };
}

function detect(cam: 'A' | 'B', t: number, stamp: number, opts: { person: boolean; hands: number[]; face: boolean }): DetIn {
  const size = cam === 'A' ? A : B;
  if (!opts.person) return { t, stamp, width: size.width, height: size.height, lm: null, hands: null, face: null };
  const { root, rel } = body(stamp);
  const lm: number[][] = [];
  for (let i = 0; i < 33; i++) {
    const XA = add(root, rel[i]!);
    const X = cam === 'A' ? XA : add(mulMV(RB, XA), TB);
    const wRel = cam === 'A' ? rel[i]! : mulMV(RB, rel[i]!);
    const p = toImage(cam, X);
    // Meist sicher, manchmal unsicher (unter der Schwelle von measure.ts)
    const vis = rnd() < 0.08 ? 0.3 + 0.2 * rnd() : 0.8 + 0.2 * rnd();
    lm.push([r5(p.x + noise(0.002)), r5(p.y + noise(0.002)), r5(wRel[0] + noise(0.01)), r5(wRel[1] + noise(0.01)), r5(wRel[2] + noise(0.01)), r5(vis)]);
  }
  const s = stamp / 1000;
  const hands = opts.hands.map((wrist) => {
    const XA = add(root, rel[wrist]!);
    const X = cam === 'A' ? XA : add(mulMV(RB, XA), TB);
    return handAt(cam, X, wrist === 15 ? 1 : -1, s);
  });
  const a = 0.2 * Math.sin(0.9 * s);
  const face = opts.face ? { q: [r5(0.05 * Math.sin(s)), r5(Math.sin(a / 2)), r5(0.02), r5(Math.cos(a / 2))], jaw: r5(0.5 + 0.5 * Math.sin(2.3 * s)) } : null;
  return { t, stamp, width: size.width, height: size.height, lm, hands: hands.length ? hands : opts.hands.length === 0 && rnd() < 0.5 ? [] : null, face };
}

function toDetection(d: DetIn): Detection {
  const img: Landmark[] | null = d.lm ? d.lm.map((l) => ({ x: l[0]!, y: l[1]!, z: 0, visibility: l[5]! })) : null;
  const world: Landmark[] | null = d.lm ? d.lm.map((l) => ({ x: l[2]!, y: l[3]!, z: l[4]!, visibility: l[5]! })) : null;
  const hands: HandDetection | null = d.hands
    ? {
        landmarks: d.hands.map((h) => h.img.map((p) => ({ x: p.x, y: p.y, z: 0 }))),
        worldLandmarks: d.hands.map((h) => h.world.map((w) => ({ x: w[0], y: w[1], z: w[2], visibility: 1 }))),
      }
    : null;
  return { t: d.t, stamp: d.stamp, img: img as never, world, hands, face: d.face, ms: 0 };
}

// --- Ablauf als Ereignisse: Bilder von A und B, Steuerbefehle
type Event =
  | { kind: 'A' | 'B'; det: DetIn; settings: TrackSettings }
  | { kind: 'startCalibration' | 'recenter' | 'cancelCalibration' | 'reset' | 'resetB'; now: number };

const events: Event[] = [];
const defaults: TrackSettings = { sigmaA: 8, sigmaZ: 0.02, fingers: true, face: true, smoothing: 0.5 };

interface Phase {
  until: number;
  stepA: number;
  stepB: number;
  /** Aufnahmezeit B minus Ankunft, zusaetzlich zu 30 ms */
  lagB?: number;
  noB?: boolean;
  noPerson?: boolean;
  settings?: Partial<TrackSettings>;
}
const phases: Phase[] = [
  { until: 2000, stepA: 33.3, stepB: 41.7 }, // eine Kamera
  { until: 14300, stepA: 200, stepB: 200 }, // Kalibrierung (startet bei 2000, 12 s)
  { until: 17300, stepA: 33.3, stepB: 41.7 }, // Stereo
  { until: 18100, stepA: 33.3, stepB: 41.7, noB: true }, // B kurz weg: Stereo halten
  { until: 19300, stepA: 33.3, stepB: 41.7 },
  { until: 21800, stepA: 33.3, stepB: 41.7, lagB: 400 }, // B verspaetet: Lag-Sperre, dann eine Kamera
  { until: 23500, stepA: 33.3, stepB: 41.7, settings: { smoothing: 0 } }, // wieder Stereo, ohne Glaettung
  { until: 25000, stepA: 33.3, stepB: 41.7, noPerson: true }, // Person weg
  { until: 27000, stepA: 33.3, stepB: 41.7, settings: { fingers: false, smoothing: 0.9 } },
  { until: 28500, stepA: 50, stepB: 50, noB: true }, // B ganz weg: eine Kamera
  { until: 41000, stepA: 250, stepB: 250, noB: true }, // zweite Kalibrierung ohne B (scheitert)
];

let tA = 0,
  tB = 10,
  start = 0;
let frameA = 0;
for (const ph of phases) {
  while (Math.min(tA, tB) < ph.until) {
    const settings = { ...defaults, ...ph.settings };
    if (tB <= tA) {
      if (!ph.noB) {
        const stamp = r5(tB - 30 - (ph.lagB ?? 0));
        const hands = Math.floor(tB / 700) % 3 === 0 ? [15, 16] : [15];
        events.push({ kind: 'B', det: detect('B', r5(tB), stamp, { person: !ph.noPerson, hands, face: false }), settings });
      }
      tB += ph.stepB;
    } else {
      // Kamera A: linke Hand (15) zeitweise verdeckt, Gesicht mit Luecken (kurz und lang)
      const hands = Math.floor(tA / 500) % 4 === 1 ? [16] : Math.floor(tA / 500) % 4 === 2 ? [] : [15, 16];
      const faceGap = (tA > 900 && tA < 1150) || (tA > 15500 && tA < 16200);
      const person = !ph.noPerson && !(frameA >= 20 && frameA <= 25);
      events.push({ kind: 'A', det: detect('A', r5(tA), r5(tA - 40), { person, hands, face: !faceGap }), settings });
      frameA++;
      tA += ph.stepA;
    }
    if (start === 0 && tA >= 2000) {
      start = 1;
      events.push({ kind: 'startCalibration', now: r5(tA) });
    }
    if (start === 1 && tA >= 20500) {
      start = 2;
      events.push({ kind: 'recenter', now: r5(tA) });
    }
    if (start === 2 && tA >= 28500) {
      start = 3;
      events.push({ kind: 'startCalibration', now: r5(tA) });
    }
  }
}

// --- Tracker mit Attrappen laufen lassen
const next = { A: null as Detection | null, B: null as Detection | null };
const fake = (cam: 'A' | 'B') => ({
  submit: () => {},
  take: () => {
    const d = next[cam];
    next[cam] = null;
    return d;
  },
  reset: () => {},
});
const video = {} as HTMLVideoElement;
const baseline = 1.6;
const tracker = new Tracker({ A: fake('A'), B: fake('B') } as never, video, video, cameras as never, () => baseline);

const v = (p: Vec3 | null | undefined) => (p ? [p[0], p[1], p[2]] : null);
const hands = (h: { Left: Vec3[] | null; Right: Vec3[] | null }) => ({ Left: h.Left?.map(v) ?? null, Right: h.Right?.map(v) ?? null });
const sum = (pts: (Vec3 | null)[]) => pts.reduce((s, p) => (p ? add(s, p) : s), [0, 0, 0] as Vec3);

function record(f: TrackFrame, full: boolean) {
  const c = f.calibration;
  return {
    personSeen: f.personSeen,
    mode: f.mode,
    nTri: f.nTri,
    modeSwitches: f.modeSwitches,
    lagB: f.lagB,
    fused: f.fused,
    rejected: f.rejected,
    fps: f.fps,
    rawRoot: v(f.rawRoot),
    root: v(f.root),
    origin: v(f.origin),
    height: f.height,
    face: f.face,
    limits: f.limits,
    sumRaw: sum(f.raw),
    sumFiltered: sum(f.filtered),
    nFiltered: f.filtered.filter(Boolean).length,
    handsFiltered: { Left: f.filteredHands.Left?.length ?? null, Right: f.filteredHands.Right?.length ?? null },
    calibration: c
      ? c.state === 'collecting'
        ? { state: c.state, left: c.left, frames: c.frames }
        : c.state === 'failed'
          ? { state: c.state, error: c.error }
          : { state: c.state, R: c.result.R, T: c.result.T, rms: c.result.rms, baseline: c.result.baseline, pairs: c.result.pairs, frames: c.result.frames }
      : null,
    ...(full
      ? { raw: f.raw.map(v), filtered: f.filtered.map(v), rawHands: hands(f.rawHands), filteredHands: hands(f.filteredHands) }
      : {}),
  };
}

const outputs: unknown[] = [];
let nA = 0;
for (const e of events) {
  if (e.kind === 'A' || e.kind === 'B') {
    next[e.kind] = toDetection(e.det);
    if (e.kind === 'B') {
      const b = tracker.stepB(e.det.t, e.settings);
      outputs.push({ kind: 'B', handsImg: b?.handsImg.length ?? null });
    } else {
      const f = tracker.stepA(e.det.t, e.settings)!;
      const calibrating = f.calibration?.state === 'collecting';
      outputs.push({ kind: 'A', ...record(f, !calibrating && nA % 4 === 0) });
      nA++;
    }
  } else if (e.kind === 'startCalibration') tracker.startCalibration(e.now);
  else if (e.kind === 'recenter') tracker.recenter();
}

const counts = outputs.reduce<Record<string, number>>((m, o) => {
  const f = o as { kind: string; mode?: string; calibration?: { state: string } | null };
  const key = f.kind === 'A' ? `A-${f.mode}` : 'B';
  m[key] = (m[key] ?? 0) + 1;
  if (f.calibration && f.calibration.state !== 'collecting') m[f.calibration.state] = (m[f.calibration.state] ?? 0) + 1;
  return m;
}, {});
console.log(events.length, 'Ereignisse', counts);

const fixture = {
  cameras: { A: { width: A.width, height: A.height, fov: A.fov }, B: { width: B.width, height: B.height, ...B.k } },
  baseline,
  events: events.map((e) => (e.kind === 'A' || e.kind === 'B' ? { kind: e.kind, det: e.det, settings: e.settings } : e)),
  outputs,
};
mkdirSync(dirname(out), { recursive: true });
writeFileSync(out, JSON.stringify(fixture));
console.log('geschrieben:', out);

// Ueberblick: Moduswechsel und Kalibrierung ueber die Zeit
let lastMode = '';
outputs.forEach((o, i) => {
  const f = o as { kind: string; mode?: string; modeSwitches?: number; lagB?: number | null; calibration?: { state: string } | null };
  const e = events.filter((x) => x.kind === 'A' || x.kind === 'B')[i] as { det: DetIn } | undefined;
  if (f.kind === 'A' && (f.mode !== lastMode || (f.calibration && f.calibration.state !== 'collecting'))) {
    console.log(e?.det.t, f.mode, f.modeSwitches, f.lagB, f.calibration?.state ?? '');
    lastMode = f.mode!;
  }
});
