// Werkzeug fuer das Vergleichsvideo (scripts/gvhmr-stream/roboter_video.py), nur im Vite-Dev-Server:
// zwei Roboter nebeneinander, links mit den Livebildern aus MediaPipe, rechts mit denen aus GVHMR.
// sync: GVHMR zeigt das Bild, das zum selben Kamerabild gehoert (Verzoegerung herausgerechnet),
// sonst das, was bis zu diesem Zeitpunkt live angekommen war.
// Das Skript laedt die Aufnahme (window.vergleich.load) und laesst Bild fuer Bild rendern
// (window.vergleich.render); kein eigener Takt, damit jedes Bild genau zu seiner Zeit passt.
import * as THREE from 'three';
import { GLTFLoader } from 'three/addons/loaders/GLTFLoader.js';
import type { LiveFrame } from '../../contracts';
import { toVectors } from '../../avatar/points';
import type { Retargeter } from '../../avatar/retarget';
import { cloneRobot, loadRobotTemplate } from '../../avatar/robot';
import { decodeFrame } from '../../live/protocol';
import { byId } from '../../ui/dom';

interface Recorded {
  time: number;
  b64: string;
  /** Kamerabild, aus dem das Livebild gerechnet wurde (nur GVHMR) */
  frame?: number | null;
}
interface Side {
  robot: Retargeter;
  frames: { time: number; frame: LiveFrame; image?: number | null }[];
  next: number;
}

const ROAM = 1.0;
const canvas = byId<HTMLCanvasElement>('scene');
const renderer = new THREE.WebGLRenderer({ canvas, antialias: true, preserveDrawingBuffer: true });
renderer.setPixelRatio(1);
renderer.shadowMap.enabled = true;
renderer.setScissorTest(true);

const scene = new THREE.Scene();
scene.background = new THREE.Color(0x1b1e25);
scene.add(new THREE.HemisphereLight(0xcfd6e6, 0x1a1c22, 0.9));
const key = new THREE.DirectionalLight(0xffffff, 1.4);
key.position.set(1.5, 5, 4);
key.castShadow = true;
scene.add(key);
const floor = new THREE.Mesh(new THREE.CircleGeometry(2.2, 64), new THREE.MeshStandardMaterial({ color: 0x2a2e38, roughness: 0.95 }));
floor.rotation.x = -Math.PI / 2;
floor.receiveShadow = true;
scene.add(floor);
const camera = new THREE.PerspectiveCamera(32, 1, 0.1, 50);
camera.position.set(0, 1.05, 4.6);
camera.lookAt(0, 0.9, 0);

// ?modell=/runs/<lauf>/avatar.glb: anderes Modell mit Mixamo-Skelett statt des Roboters
const modelUrl = new URLSearchParams(location.search).get('modell');
const template = modelUrl ? (await new GLTFLoader().loadAsync(modelUrl)).scene : await loadRobotTemplate();
const sides: Side[] = [];
for (const color of ['#4cd93c', '#ff3cb4']) {
  const group = new THREE.Group();
  scene.add(group);
  const robot = cloneRobot(template, group);
  robot.model.traverse((o) => {
    const m = (o as THREE.Mesh).material as THREE.MeshStandardMaterial | undefined;
    if (m && /joint/i.test(m.name)) m.color.set(color);
  });
  robot.model.visible = false;
  sides.push({ robot, frames: [], next: 0 });
}

const decode = (r: Recorded) => {
  const bin = Uint8Array.from(atob(r.b64), (c) => c.charCodeAt(0));
  return { time: r.time, frame: decodeFrame(bin.buffer), image: r.frame };
};

/** Neuestes Livebild, das bis zur Zeit time angekommen war. */
function arrived(side: Side, time: number): LiveFrame | null {
  let f: LiveFrame | null = null;
  while (side.next < side.frames.length && side.frames[side.next]!.time <= time) f = side.frames[side.next++]!.frame;
  return f;
}

/** Livebilder je Kamerabild (die Zeit im Livebild ist die beim Senden, nicht die des Kamerabilds). */
let byImage = new Map<number, LiveFrame>();

function apply(side: Side, f: LiveFrame | null, dt: number): void {
  if (!f) return;
  const r = side.robot;
  r.upperBodyOnly = f.upper;
  r.apply(toVectors(f.pts) ?? [], { Left: toVectors(f.hands.Left), Right: toVectors(f.hands.Right) }, { height: f.height, face: f.face, rot: f.rot, handRot: f.handRot, dt });
  const clamp = (v: number) => Math.max(-ROAM, Math.min(ROAM, v));
  r.model.position.x = clamp(f.pos[0]!);
  r.model.position.z = clamp(f.pos[1]!);
  r.model.visible = true;
}

let last = 0;
let sync = true;
/** Kamera: ganzer Koerper oder nah am Oberkoerper (fuer die Haende) */
let view = { y: 1.05, dist: 4.6, target: 0.9 };
const api = {
  ready: true,
  load(mediapipe: Recorded[], gvhmr: Recorded[], width: number, height: number, inSync = true, close = false) {
    sync = inSync;
    view = close ? { y: 1.25, dist: 2.6, target: 1.05 } : { y: 1.05, dist: 4.6, target: 0.9 };
    sides[0]!.frames = mediapipe.map(decode);
    sides[1]!.frames = gvhmr.map(decode);
    byImage = new Map(sides[1]!.frames.filter((f) => f.image != null).map((f) => [f.image!, f.frame]));
    renderer.setSize(width * 2, height, false);
    camera.aspect = width / height;
    camera.updateProjectionMatrix();
    last = 0;
  },
  /** Beide Roboter zur Zeit time (s seit Start der Aufnahme) und zum Kamerabild image, links und rechts im Bild. */
  render(time: number, image: number) {
    const dt = last ? time - last : undefined;
    last = time;
    const w = canvas.width / 2,
      h = canvas.height;
    const mp = arrived(sides[0]!, time);
    const gv = sync ? (byImage.get(image) ?? null) : arrived(sides[1]!, time);
    apply(sides[0]!, mp, dt ?? 1 / 30);
    apply(sides[1]!, gv, dt ?? 1 / 30);
    sides.forEach((side, k) => {
      sides.forEach((s, j) => (s.robot.model.parent!.visible = j === k));
      // Kamera folgt dem Roboter seitlich, damit er im Bild bleibt
      const x = side.robot.model.position.x;
      const z = side.robot.model.position.z;
      camera.position.set(x, view.y, z + view.dist);
      camera.lookAt(x, view.target, z);
      renderer.setViewport(k * w, 0, w, h);
      renderer.setScissor(k * w, 0, w, h);
      renderer.render(scene, camera);
    });
    return { mediapipe: sides[0]!.robot.model.visible, gvhmr: sides[1]!.robot.model.visible };
  },
};
(window as unknown as { vergleich: typeof api }).vergleich = api;
