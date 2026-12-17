// Standort eines Presenters auf der Buehne ruhig halten.
//
// Die Position am Boden (pos im Livebild) kommt aus einer Kamera: seitlich ist sie recht genau, in der
// Tiefe schwankt sie um 10 bis 20 cm von Bild zu Bild (GVHMR wie MediaPipe). Direkt angewendet wankt der
// Avatar vor und zurueck, obwohl die Person still steht.
//
// Darum wie ein Fotograf mit Stativ: Der Avatar bleibt stehen, solange die geglaettete Position in einer
// Zone um seinen Standort bleibt (seitlich schmal, in der Tiefe breiter). Verlaesst sie die Zone, geht der
// Avatar weich hinterher, bis er wieder nah dran ist, und bleibt dann dort stehen. Echte Schritte kommen
// so durch, Zittern nicht. Alle Zeitkonstanten in Sekunden, darum unabhaengig von der Bildrate.

export interface RootHoldOptions {
  /** halbe Breite der Zone seitlich (x) und in der Tiefe (z), m */
  zone: [number, number];
  /** Glaettung der gemessenen Position, s */
  smooth: number;
  /** so schnell folgt der Avatar, wenn er geht, s */
  follow: number;
  /** naeher als dieser Anteil der Zone: angekommen, wieder stehen */
  settle: number;
}

export const ROOT_HOLD: RootHoldOptions = { zone: [0.12, 0.3], smooth: 0.3, follow: 0.25, settle: 0.25 };

const blendK = (dt: number, tau: number) => (tau > 0 ? 1 - Math.exp(-dt / tau) : 1);

export class RootHold {
  private filt: [number, number] | null = null;
  private out: [number, number] = [0, 0];
  private moving = false;
  private readonly opts: RootHoldOptions;

  constructor(opts: RootHoldOptions = ROOT_HOLD) {
    this.opts = opts;
  }

  /** Neu anfangen (Presenter war weg): naechste Position gilt sofort. */
  reset(): void {
    this.filt = null;
    this.moving = false;
  }

  /** Abstand der geglaetteten Position vom Standort, in Zonen (1 = Rand). */
  private distance(): number {
    const [zx, zz] = this.opts.zone;
    return Math.hypot((this.filt![0] - this.out[0]) / zx, (this.filt![1] - this.out[1]) / zz);
  }

  /** pos: gemessene Position (x, z) in m, dt: Zeit seit dem letzten Aufruf in s. Rueckgabe: Standort. */
  step(pos: readonly [number, number] | readonly number[], dt: number): [number, number] {
    const x = pos[0]!,
      z = pos[1]!;
    if (!this.filt) {
      this.filt = [x, z];
      this.out = [x, z];
      return [x, z];
    }
    const d = Math.max(0, dt);
    const ks = blendK(d, this.opts.smooth);
    this.filt[0] += (x - this.filt[0]) * ks;
    this.filt[1] += (z - this.filt[1]) * ks;
    if (!this.moving && this.distance() > 1) this.moving = true;
    if (this.moving) {
      const kf = blendK(d, this.opts.follow);
      this.out[0] += (this.filt[0] - this.out[0]) * kf;
      this.out[1] += (this.filt[1] - this.out[1]) * kf;
      if (this.distance() < this.opts.settle) this.moving = false;
    }
    return [this.out[0], this.out[1]];
  }
}
