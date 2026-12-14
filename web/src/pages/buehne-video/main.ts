// Werkzeug fuer das Buehnenvideo (scripts/buehne-video), nur im Vite-Dev-Server: dieselbe Buehne wie
// live.html (Raum, Presenter mit Splat oder Modell, Folie auf der Leinwand, Kopfzeile), aber ohne WebSocket
// und mit einem Takt von aussen. Das Skript laedt je Platz die aufgenommenen Livebilder (unveraendert, wie
// sie an /ws/send gingen) und laesst Bild fuer Bild rendern: Jedes Livebild kommt zu seiner Sendezeit beim
// Presenter an (receive), dann update und frame wie in der Bildschleife der Buehne. So ist jedes Videobild
// genau zu seiner Zeit, auch wenn das Rendern langsamer ist als Echtzeit.
import '../live/style.css';
import type { LiveFrame, StageMeta } from '../../contracts';
import { Presenter } from '../../avatar/presenter';
import { loadRobotTemplate } from '../../avatar/robot';
import { createRoom, seatPosition, type ViewName } from '../../avatar/room';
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
}
interface Setup {
  slots: Partial<Record<Slot, SlotSetup>>;
  view?: ViewName;
  /** Seite des Folien-PDFs (/stage/slides.pdf des eigenen Servers), null = Platzhalter der Buehne */
  slides?: { doc: string; page: number } | null;
}

const statusEl = byId('status');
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
    drawHeader();
    // Spark sortiert die Kleckse nebenher: ein paar Durchgaenge mit derselben Haltung, dann ist das Bild fertig
    for (let k = 0; k < 2; k++) {
      room.frame(t);
      await nextFrame();
    }
    room.frame(t);
  },
};
(window as unknown as { buehne: typeof api }).buehne = api;
