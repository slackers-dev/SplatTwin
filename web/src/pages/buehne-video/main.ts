// Werkzeug fuer das Buehnenvideo (scripts/buehne-video), nur im Vite-Dev-Server: dieselbe Buehne wie
// live.html (Raum, Presenter mit Splat oder Modell, Folie auf der Leinwand, Kopfzeile), aber ohne WebSocket
// und mit einem Takt von aussen. Das Skript laedt je Platz die aufgenommenen Livebilder (unveraendert, wie
// sie an /ws/send gingen) und laesst Bild fuer Bild rendern: Jedes Livebild kommt zu seiner Sendezeit beim
// Presenter an (receive), dann update und frame wie in der Bildschleife der Buehne. So ist jedes Videobild
// genau zu seiner Zeit, auch wenn das Rendern langsamer ist als Echtzeit.
import '../live/style.css';
import * as THREE from 'three';
import type { LiveFrame, StageMeta } from '../../contracts';
import { Presenter } from '../../avatar/presenter';
import { RootHold } from '../../core/root-hold';
import { loadRobotTemplate } from '../../avatar/robot';
import { createRoom, seatPosition, STAGE_Y, type ViewName } from '../../avatar/room';
import { decodeFrame, type Slot } from '../../live/protocol';
import { drawPlaceholder, loadSlides, renderSlide } from '../../slides/slides';
import { byId } from '../../ui/dom';

interface Recorded {
  /** Sendezeit in s seit Beginn der Aufnahme */
  time: number;
  b64: string;
}
interface SlotSetup {
  meta: StageMeta;
  frames: Recorded[];
  /** Zeitraum der Aufnahme im Video (s), fuer die Kamera der Ansicht nah */
  window?: [number, number];
}
interface Setup {
  slots: Partial<Record<Slot, SlotSetup>>;
  view?: ViewName;
  /** Seite des Folien-PDFs (/stage/slides.pdf des eigenen Servers), null = Platzhalter der Buehne */
  slides?: { doc: string; page: number } | null;
  /** Kamera nah an die Presenter: ganzer Koerper mit etwas Rand, die Leinwand darf angeschnitten sein */
  zoom?: boolean;
  /** Kamera ganz nah an Oberkoerper und Haende dieses Platzes, folgt seinem Standort */
  hands?: Slot;
}

/** Weltpunkte einiger Knochen je Platz, zum Messen der Verzoegerung gegen das Kamerabild */
type XY = [number, number];
type XYZ = [number, number, number];
type Probe = Partial<
  Record<Slot, { hand: [XY, XY]; shoulder: [XY, XY]; hips: XYZ; feet: [XYZ, XYZ]; root: XYZ } | null>
>;
const PROBE_BONES = ['LeftHand', 'RightHand', 'LeftArm', 'RightArm', 'Hips', 'LeftFoot', 'RightFoot'] as const;
const boneCache = new WeakMap<THREE.Object3D, Map<string, THREE.Object3D>>();
function bones(model: THREE.Object3D): Map<string, THREE.Object3D> {
  let m = boneCache.get(model);
  if (!m) {
    m = new Map();
    model.traverse((o) => {
      const name = o.name.replace(/^mixamorig:?/, '');
      if ((PROBE_BONES as readonly string[]).includes(name) && !m!.has(name)) m!.set(name, o);
    });
    boneCache.set(model, m);
  }
  return m;
}
const ROAM = 1.4; // wie presenter.ts

const statusEl = byId('status');
let handsSlot: Slot | null = null;
const handsAt = new THREE.Vector3();
const presenters: Partial<Record<Slot, Presenter>> = {};
const room = createRoom(byId<HTMLCanvasElement>('scene'), {
  low: false,
  autoLow: false,
  presenterAt: (slot) => presenters[slot]?.position() ?? seatPosition(slot),
});
const template = await loadRobotTemplate();
for (const slot of ['A', 'B'] as const) presenters[slot] = new Presenter(slot, room.scene, room.renderer, template);

const queues: Partial<Record<Slot, { frames: { at: number; frame: LiveFrame }[]; next: number }>> = {};

const decode = (r: Recorded) => {
  const bin = Uint8Array.from(atob(r.b64), (c) => c.charCodeAt(0));
  return { at: r.time * 1000, frame: decodeFrame(bin.buffer) };
};

const nextFrame = () => new Promise<void>((resolve) => requestAnimationFrame(() => resolve()));

/** Kopfzeile wie in live/main.ts */
function drawHeader(): void {
  const list = Object.values(presenters);
  for (const p of list) {
    const chip = byId('chip' + p.slot);
    chip.classList.toggle('on', p.online);
    chip.textContent = `${p.slot} · ${p.name || (p.online ? 'live' : 'frei')}` + (p.online ? ` · ${p.rate} B/s` : '');
  }
  const live = list.filter((p) => p.online).length;
  statusEl.classList.toggle('ok', live > 0);
  statusEl.textContent = live ? `live · ${live === 2 ? 'beide Presenter' : '1 Presenter'} auf der Bühne` : 'verbunden · warte auf die Presenter …';
}

/** Feste Kamera ueber die Plaetze, so nah, dass jeder Platz in seinem ganzen Bereich im Bild bleibt. */
function frameSlots(setup: Setup): void {
  // Bereich je Platz im gezeigten Zeitraum: wo der Presenter auf der Buehne steht (Standort ruhig gehalten wie im
  // Presenter), 2. bis 98. Perzentil seitlich und in der Tiefe
  const pts = (Object.entries(setup.slots) as [Slot, SlotSetup][]).flatMap(([slot, s]) => {
    const [t0, t1] = s.window ?? [0, Infinity];
    const clamp = (v: number) => Math.max(-ROAM, Math.min(ROAM, v));
    const hold = new RootHold();
    const xs: number[] = [],
      zs: number[] = [];
    let last: number | null = null;
    for (const q of queues[slot]!.frames) {
      if (q.frame.pos[0] === 0 && q.frame.pos[1] === 0) continue;
      const [x, z] = hold.step(q.frame.pos, last === null ? 0 : (q.at - last) / 1000);
      last = q.at;
      if (q.at < t0 * 1000 || q.at > t1 * 1000) continue;
      xs.push(clamp(x));
      zs.push(clamp(z));
    }
    const pct = (vals: number[], k: number) => [...vals].sort((a, b) => a - b)[Math.floor(k * (vals.length - 1))] ?? 0;
    return [0.02, 0.98].flatMap((kx) => [0.02, 0.98].map((kz) => seatPosition(slot).add(new THREE.Vector3(pct(xs, kx), 0, pct(zs, kz)))));
  });
  const xs = pts.map((p) => p.x),
    zs = pts.map((p) => p.z);
  const margin = 0.7; // m seitlich: ausgestreckte Arme
  const target = new THREE.Vector3((Math.max(...xs) + Math.min(...xs)) / 2, STAGE_Y + 1.0, (Math.max(...zs) + Math.min(...zs)) / 2);
  const cam = room.camera;
  const t = Math.tan(THREE.MathUtils.degToRad(cam.fov) / 2);
  // Abstand zur Mitte: hoch genug fuer den ganzen Koerper, und jeder Punkt samt Rand seitlich im Bild (wer
  // naeher an der Kamera steht, wirkt weiter aussen)
  let d = 2.4 / 2 / t;
  for (const p of pts) d = Math.max(d, (Math.abs(p.x - target.x) + margin) / (t * cam.aspect) + (p.z - target.z));
  d *= 1.03;
  cam.position.copy(target).addScaledVector(new THREE.Vector3(0, 0.12, 1).normalize(), d);
  room.controls.target.copy(target);
  room.controls.update();
}

/** Kamera nah vor die Haende: Mitte zwischen beiden Haenden (weich), 1,25 m hoch im Bild. */
function frameHands(p: Presenter): void {
  const m = p.retargeter.model;
  m.updateMatrixWorld(true);
  const b = bones(m);
  const l = b.get('LeftHand'),
    r = b.get('RightHand');
  const goal = new THREE.Vector3();
  if (l && r && p.online) goal.addVectors(l.getWorldPosition(v), r.getWorldPosition(new THREE.Vector3())).multiplyScalar(0.5);
  else goal.copy(p.position()).add(new THREE.Vector3(0, STAGE_Y + 1.15, 0));
  // nicht tiefer als die Huefte und nicht hoeher als die Schultern
  goal.y = Math.max(STAGE_Y + 0.85, Math.min(STAGE_Y + 1.35, goal.y));
  if (handsAt.lengthSq() === 0) handsAt.copy(goal);
  else handsAt.lerp(goal, 0.06);
  const cam = room.camera;
  const d = 1.25 / 2 / Math.tan(THREE.MathUtils.degToRad(cam.fov) / 2);
  cam.position.copy(handsAt).addScaledVector(new THREE.Vector3(0, 0.08, 1).normalize(), d);
  room.controls.target.copy(handsAt);
  room.controls.update();
}

function advance(t: number, times: Partial<Record<Slot, number>>): void {
  for (const slot of ['A', 'B'] as const) {
    const q = queues[slot];
    const p = presenters[slot]!;
    const now = times[slot] ?? t;
    while (q && q.next < q.frames.length && q.frames[q.next]!.at <= now) {
      const f = q.frames[q.next++]!;
      p.receive(f.frame, f.at);
    }
    p.update(now);
  }
}

const v = new THREE.Vector3();
function probe(): Probe {
  const out: Probe = {};
  for (const slot of ['A', 'B'] as const) {
    const p = presenters[slot]!;
    if (!queues[slot]) continue;
    const m = p.retargeter.model;
    if (!p.online) {
      out[slot] = null;
      continue;
    }
    m.updateMatrixWorld(true);
    const b = bones(m);
    const xy = (n: string): XY => {
      const o = b.get(n);
      if (!o) return [NaN, NaN];
      o.getWorldPosition(v);
      return [v.x, v.y];
    };
    const xyz = (n: string): XYZ => {
      const o = b.get(n);
      if (!o) return [NaN, NaN, NaN];
      o.getWorldPosition(v);
      return [v.x, v.y, v.z];
    };
    const r = m.position;
    out[slot] = {
      hand: [xy('LeftHand'), xy('RightHand')],
      shoulder: [xy('LeftArm'), xy('RightArm')],
      hips: xyz('Hips'),
      feet: [xyz('LeftFoot'), xyz('RightFoot')],
      root: [r.x, r.y, r.z],
    };
  }
  return out;
}

const api = {
  ready: true,
  /** Rueckgabe je Platz: Livebilder, davon mit Gelenkwinkeln (rot) und mit Fingerwinkeln (handRot) */
  async setup(setup: Setup): Promise<Partial<Record<Slot, { frames: number; rot: number; handRot: number }>>> {
    const counts: Partial<Record<Slot, { frames: number; rot: number; handRot: number }>> = {};
    for (const [slot, s] of Object.entries(setup.slots) as [Slot, SlotSetup][]) {
      presenters[slot]!.setMeta(s.meta);
      const frames = s.frames.map(decode);
      queues[slot] = { frames, next: 0 };
      counts[slot] = {
        frames: frames.length,
        rot: frames.filter((f) => f.frame.rot).length,
        handRot: frames.filter((f) => f.frame.handRot?.Left || f.frame.handRot?.Right).length,
      };
    }
    const aspect = setup.slides
      ? await renderSlide(await loadSlides(setup.slides.doc), setup.slides.page, room.screenCanvas, 2048)
      : drawPlaceholder(room.screenCanvas, 'Gleich geht es los');
    room.screenChanged(aspect);
    room.setView(setup.view ?? 'publikum', true);
    if (setup.zoom) frameSlots(setup);
    handsSlot = setup.hands ?? null;
    // warten, bis Modelle und Splats geladen sind (Presenter.loading, dazu das Modell aus avatar.glb)
    for (let i = 0; i < 600; i++) {
      await new Promise((r) => setTimeout(r, 100));
      if (!Object.values(presenters).some((p) => p.loading) && i > 20) break;
    }
    return counts;
  },
  /** Buehne zeichnen; je Platz die Zeit seiner Aufnahme (ms), bis zu der die Livebilder angekommen sind.
   *  Jeder Platz hat seine eigene Aufnahme und damit seine eigene Uhr. t: Zeit des Videos (ms). */
  async render(t: number, times: Partial<Record<Slot, number>>): Promise<void> {
    advance(t, times);
    drawHeader();
    if (handsSlot) frameHands(presenters[handsSlot]!);
    // Spark sortiert die Kleckse nebenher: ein paar Durchgaenge mit derselben Haltung, dann ist das Bild fertig
    for (let k = 0; k < 2; k++) {
      room.frame(t);
      await nextFrame();
    }
    room.frame(t);
  },
  /** Ohne Zeichnen weiterrechnen (Messen): viele Zeitpunkte auf einmal, je einer pro Videobild. */
  measure(steps: { t: number; times: Partial<Record<Slot, number>> }[]): Probe[] {
    return steps.map(({ t, times }) => {
      advance(t, times);
      return probe();
    });
  },
};
(window as unknown as { buehne: typeof api }).buehne = api;
