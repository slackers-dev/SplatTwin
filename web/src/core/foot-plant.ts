// Aufgesetzten Fuss am Boden festhalten, statt ihn rutschen zu lassen.
//
// Die Huefte steht am ruhig gehaltenen Standort (core/root-hold), die Beine zeigen dorthin, wohin die Kamera
// sie misst. Diese Richtung rauscht, und Gewicht verlagern oder Buecken bewegt die Beine unter der Huefte:
// Ohne Festhalten gleiten die Fuesse dann hin und her ueber den Boden.
//
// Darum wie beim Gehen: Setzt der Fuss auf, bleibt er an dieser Stelle (das Bein knickt per IK dorthin).
// Erst wenn die Messung weiter als eine Schrittlaenge weg ist (echter Schritt) oder der Fuss sich hebt,
// geht er schnell zur Messung und setzt dort wieder auf. Hoehe mit Hysterese, damit ein Fuss knapp ueber
// dem Boden nicht flackert. Zeitkonstanten in s, darum unabhaengig von der Bildrate.

export interface FootPlantOptions {
  /** so hoch (m) ueber der Standhoehe setzt der Fuss auf */
  down: number;
  /** so hoch (m) ueber der Standhoehe hebt ein aufgesetzter Fuss wieder ab */
  up: number;
  /** so weit (m) darf die Messung vom aufgesetzten Fuss weg sein, ohne dass er einen Schritt macht */
  release: number;
  /** so schnell geht der Fuss beim Schritt zur Messung, s */
  step: number;
  /** naeher (m) an der Messung: Schritt fertig, wieder festhalten */
  settle: number;
}

export const FOOT_PLANT: FootPlantOptions = { down: 0.06, up: 0.1, release: 0.25, step: 0.1, settle: 0.03 };

const blendK = (dt: number, tau: number) => (tau > 0 ? 1 - Math.exp(-dt / tau) : 1);

export class FootPlant {
  /** Stelle des aufgesetzten Fusses (x, z), null = in der Luft */
  private at: [number, number] | null = null;
  private stepping = false;
  private readonly opts: FootPlantOptions;

  constructor(opts: FootPlantOptions = FOOT_PLANT) {
    this.opts = opts;
  }

  /** Neu anfangen: naechste Messung gilt sofort. */
  reset(): void {
    this.at = null;
    this.stepping = false;
  }

  /** Naechstes Mal sofort einen Schritt zur Messung (z. B. Bein reicht nicht bis zum festgehaltenen Fuss). */
  release(): void {
    if (this.at) this.stepping = true;
  }

  get planted(): boolean {
    return this.at !== null;
  }

  /**
   * meas: gemessene Stelle des Fusses (x, z) in m, lift: Hoehe ueber der Standhoehe in m, dt in s.
   * Rueckgabe: Stelle, an der der Fuss steht, und ob er aufgesetzt ist.
   */
  step(meas: readonly [number, number], lift: number, dt: number): { at: [number, number]; planted: boolean } {
    const [mx, mz] = meas;
    const limit = this.at ? this.opts.up : this.opts.down;
    if (!(lift <= limit) || !Number.isFinite(mx + mz)) {
      this.reset();
      return { at: [mx, mz], planted: false };
    }
    if (!this.at) {
      this.at = [mx, mz];
      return { at: [mx, mz], planted: true };
    }
    if (!this.stepping && Math.hypot(mx - this.at[0], mz - this.at[1]) > this.opts.release) this.stepping = true;
    if (this.stepping) {
      const k = blendK(Math.max(0, dt), this.opts.step);
      this.at[0] += (mx - this.at[0]) * k;
      this.at[1] += (mz - this.at[1]) * k;
      if (Math.hypot(mx - this.at[0], mz - this.at[1]) < this.opts.settle) this.stepping = false;
    }
    return { at: [this.at[0], this.at[1]], planted: true };
  }
}
