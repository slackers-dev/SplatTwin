// Ein Presenter auf der Buehne: eigener Roboter (mit Splat, sobald geladen), Ring am Boden,
// Scheinwerfer und Namensschild. Bekommt die Live-Bilder seines Platzes und blendet zwischen ihnen
// ueber (core/blend), damit es auch bei wenigen Bildern pro Sekunde fluessig aussieht.
import * as THREE from 'three';
import type { LiveFrame, StageMeta } from '../contracts';
import { FrameBlend } from '../core/blend';
import { RootHold } from '../core/root-hold';
import type { Slot } from '../live/protocol';
import { toVectors } from './points';
import type { Retargeter } from './retarget';
import { GLTFLoader } from 'three/addons/loaders/GLTFLoader.js';
import { cloneRobot } from './robot';
import { SEATS, seatPosition } from './room';
import { loadSplatAvatar, type SplatAvatar } from './splat-avatar';

// So lange ohne Bild gilt ein Presenter als offline. Grosszuegig: Stockt das Senden kurz (Netz, Rechner
// ausgelastet), soll der Presenter stocken, aber nicht verschwinden.
const STALE_MS = 5000;
const ROAM = 1.4; // so weit (m) darf ein Presenter von seinem Platz weglaufen
// Gelenkwinkel von GVHMR (Entscheidung 0020) nutzen; zum Vergleich mit ?winkel=0 aus: dann wie bisher aus
// den Punkten.
const ROT_ON = typeof location === 'undefined' || new URLSearchParams(location.search).get('winkel') !== '0';
// Standort ruhig halten (core/root-hold); zum Vergleich mit ?ruhig=0 aus: Position direkt aus dem Livebild.
const HOLD_ON = typeof location === 'undefined' || new URLSearchParams(location.search).get('ruhig') !== '0';
// Aufgesetzte Fuesse festhalten (core/foot-plant); zum Vergleich mit ?fuesse=0 aus: Fuesse folgen der Messung.
const PLANT_ON = typeof location === 'undefined' || new URLSearchParams(location.search).get('fuesse') !== '0';

// Splats nacheinander laden: auf schwachen Geraeten sonst zwei schwere Rechnungen gleichzeitig.
let splatQueue: Promise<void> = Promise.resolve();

// Avatar als Modell (z. B. von Avaturn): data/runs/<lauf>/avatar.glb mit Mixamo-Skelett. Liegt die Datei im
// Lauf, steht dieses Modell statt Roboter und Splat auf dem Platz, bewegt mit demselben Retargeting.
// Einmal laden, je Platz klonen.
const glbCache = new Map<string, Promise<THREE.Object3D | null>>();
function loadAvatarGlb(run: string): Promise<THREE.Object3D | null> {
  const url = `/runs/${encodeURIComponent(run)}/avatar.glb`;
  let p = glbCache.get(url);
  if (!p) {
    p = fetch(url, { method: 'HEAD' })
      .then((r) => (r.ok ? new GLTFLoader().loadAsync(url).then((g) => g.scene) : null))
      .catch(() => null);
    glbCache.set(url, p);
  }
  return p;
}

export class Presenter {
  private rig: Retargeter;
  /** Lauf, dessen Modell (avatar.glb) gerade steht; leer = Roboter */
  private modelRun = '';
  private modelWanted = '';
  private readonly group = new THREE.Group();
  private readonly ring: THREE.Mesh;
  private readonly spot: THREE.SpotLight;
  private readonly label: Label;
  private readonly blend = new FrameBlend();
  /** Standort ruhig halten: Tiefe zittert, nur echte Schritte gehen durch (core/root-hold) */
  private readonly hold = new RootHold();
  private splat: SplatAvatar | null = null;
  private splatRun = '';
  private splatOn = true;
  private frames = 0;
  private rateStart = 0;
  name = '';
  run = '';
  online = false;
  /** ankommende Bilder pro Sekunde */
  rate = 0;
  /** gerade wird der Splat geladen */
  loading = false;

  constructor(
    readonly slot: Slot,
    private readonly scene: THREE.Scene,
    private readonly renderer: THREE.WebGLRenderer,
    private readonly template: THREE.Object3D,
    /** Darf diese Seite den vorgerechneten Splat (skin.bin) hochladen? Nur Presenter und dieser Rechner. */
    private readonly mayUpload: Promise<boolean> = Promise.resolve(false),
  ) {
    const seat = SEATS[slot];
    this.group.position.copy(seatPosition(slot));
    scene.add(this.group);
    this.rig = this.makeRig(template, true);

    this.ring = new THREE.Mesh(new THREE.RingGeometry(0.42, 0.5, 48), new THREE.MeshBasicMaterial({ color: seat.color, transparent: true, opacity: 0.35 }));
    this.ring.rotation.x = -Math.PI / 2;
    this.ring.position.y = 0.01;
    this.group.add(this.ring);

    this.spot = new THREE.SpotLight(0xffffff, 0, 12, 0.32, 0.6, 0);
    this.spot.color.set(seat.color).lerp(new THREE.Color(0xffffff), 0.7);
    this.spot.position.set(seat.x * 0.6, 6, 2.5);
    this.spot.target = this.ring;
    this.spot.castShadow = true;
    this.spot.shadow.mapSize.set(1024, 1024);
    scene.add(this.spot);

    this.label = new Label();
    this.label.sprite.position.y = 2.25;
    this.group.add(this.label.sprite);
  }

  get retargeter(): Retargeter {
    return this.rig;
  }

  /** Eigener Klon des Modells auf diesem Platz; der Roboter bekommt die Farbe des Platzes. */
  private makeRig(template: THREE.Object3D, robot: boolean): Retargeter {
    const rig = cloneRobot(template, this.group);
    if (robot) {
      rig.model.traverse((o) => {
        const m = (o as THREE.Mesh).material as THREE.MeshStandardMaterial | undefined;
        if (m && /joint/i.test(m.name)) m.color.set(SEATS[this.slot].color);
      });
    }
    rig.model.visible = this.online;
    return rig;
  }

  /** Modell des Laufs (avatar.glb) aufstellen, oder zurueck zum Roboter, wenn der Lauf keines hat. */
  private wantModel(run: string): void {
    this.modelWanted = run;
    void (run ? loadAvatarGlb(run) : Promise.resolve(null)).then((glb) => {
      if (this.modelWanted !== run) return; // inzwischen ein anderer Lauf
      const next = glb ? run : '';
      if (next === this.modelRun) return;
      const old = this.rig;
      try {
        this.rig = this.makeRig(glb ?? this.template, !glb);
      } catch (err) {
        console.warn(`Modell von ${run} passt nicht (Skelett), zeige den Roboter:`, err);
        return;
      }
      this.rig.model.position.copy(old.model.position);
      this.group.remove(old.model);
      this.modelRun = next;
      if (glb) {
        // Modell statt Splat
        this.splat?.dispose();
        this.splat = null;
        this.splatRun = '';
      } else if (this.splatOn) this.wantSplat(this.run);
    });
  }

  /** Standort mitten auf seinem Ring (fuer die Kamera-Ansicht) */
  position(): THREE.Vector3 {
    const p = seatPosition(this.slot);
    if (this.online) p.add(new THREE.Vector3(this.retargeter.model.position.x, 0, this.retargeter.model.position.z));
    return p;
  }

  receive(frame: LiveFrame, now: number): void {
    this.blend.receive(frame, now);
    this.frames++;
  }

  /** Name und Lauf; der Splat wird sofort geladen, auch bevor der Presenter sendet. */
  setMeta(meta: StageMeta): void {
    this.name = meta.name;
    this.run = meta.run;
    this.wantModel(meta.run);
    if (this.splatOn) this.wantSplat(meta.run);
  }

  /** Splat statt Roboter (laedt ihn bei Bedarf), oder zurueck zum Roboter. */
  setSplatOn(on: boolean): void {
    this.splatOn = on;
    if (on) this.wantSplat(this.run);
    if (!this.splat) return;
    if (on) this.splat.setVisible(this.online);
    else this.splat.setView({ splat: false });
  }

  private wantSplat(run: string): void {
    if (!run || this.splatRun === run || this.modelRun === run) return;
    this.splatRun = run;
    splatQueue = splatQueue.then(async () => {
      if (this.splatRun !== run) return; // inzwischen ein anderer Lauf gewuenscht
      this.splat?.dispose();
      this.splat = null;
      this.loading = true;
      if (await loadAvatarGlb(run)) {
        this.loading = false;
        return; // Lauf mit eigenem Modell: kein Splat
      }
      try {
        this.splat = await loadSplatAvatar(this.scene, this.renderer, this.retargeter, run, { upload: await this.mayUpload });
        this.splat.setVisible(this.splatOn && this.online);
      } catch (err) {
        console.warn(`Splat fuer Platz ${this.slot} nicht geladen, zeige den Roboter:`, err);
      }
      this.loading = false;
    });
  }

  private lastUpdate = 0;

  update(now: number): void {
    const dt = this.lastUpdate ? (now - this.lastUpdate) / 1000 : undefined;
    this.lastUpdate = now;
    const f = this.blend.sample(now); // null vor dem ersten Bild
    const online = !!f && now - this.blend.lastTime < STALE_MS;
    if (f && online) {
      const r = this.retargeter;
      r.upperBodyOnly = f.upper;
      const clamp = (v: number) => Math.max(-ROAM, Math.min(ROAM, v));
      if (!this.online) {
        // wieder da: Standort und Fuesse sofort, nicht hingleiten
        this.hold.reset();
        r.resetFeet();
      }
      // Standort vor dem Retargeting setzen: Festgehaltene Fuesse bleiben dann im Raum stehen.
      const [x, z] = HOLD_ON ? this.hold.step(f.pos, dt ?? 0) : [f.pos[0]!, f.pos[1]!];
      r.model.position.x = clamp(x);
      r.model.position.z = clamp(z);
      r.footPlant = PLANT_ON;
      r.apply(toVectors(f.pts) ?? [], { Left: toVectors(f.hands.Left), Right: toVectors(f.hands.Right) }, { height: f.height, face: f.face, rot: ROT_ON ? f.rot : null, handRot: ROT_ON ? f.handRot : null, dt });
    }
    if (online !== this.online) {
      this.online = online;
      this.retargeter.model.visible = online;
      if (this.splat) this.splat.setVisible(this.splatOn && online);
    }
    if (now - this.rateStart > 1000) {
      this.rate = Math.round((this.frames * 1000) / (now - this.rateStart || 1));
      this.frames = 0;
      this.rateStart = now;
    }
    // Scheinwerfer weich ein- und ausblenden
    this.spot.intensity += ((online ? 2.2 : 0.35) - this.spot.intensity) * 0.08;
    const { x, z } = this.retargeter.model.position;
    this.ring.position.set(x, 0.01, z);
    this.label.sprite.position.set(x, 2.25, z);
    const title = this.name || `Platz ${this.slot}`;
    this.label.draw(online ? title : `${title} · wartet`, SEATS[this.slot].css, online);
  }
}

/** Namensschild ueber dem Kopf (Canvas als Sprite). */
class Label {
  readonly sprite: THREE.Sprite;
  private readonly canvas = document.createElement('canvas');
  private readonly texture: THREE.CanvasTexture;
  private key = '';

  constructor() {
    this.canvas.width = 512;
    this.canvas.height = 112;
    this.texture = new THREE.CanvasTexture(this.canvas);
    this.texture.colorSpace = THREE.SRGBColorSpace;
    this.sprite = new THREE.Sprite(new THREE.SpriteMaterial({ map: this.texture, depthWrite: false, transparent: true }));
    this.sprite.scale.set(1.1, 0.24, 1);
  }

  draw(text: string, color: string, online: boolean): void {
    const key = text + online;
    if (this.key === key) return;
    this.key = key;
    const g = this.canvas.getContext('2d')!;
    g.clearRect(0, 0, 512, 112);
    g.font = '600 46px system-ui, sans-serif';
    const w = Math.min(500, g.measureText(text).width + 90);
    const left = (512 - w) / 2;
    g.fillStyle = '#14161add';
    g.beginPath();
    g.roundRect(left, 14, w, 84, 42);
    g.fill();
    g.fillStyle = online ? color : '#5a5f69';
    g.beginPath();
    g.arc(left + 40, 56, 11, 0, Math.PI * 2);
    g.fill();
    g.fillStyle = online ? '#e6e8ec' : '#9aa1ad';
    g.textBaseline = 'middle';
    g.fillText(text, left + 64, 58, w - 80);
    this.texture.needsUpdate = true;
  }
}
