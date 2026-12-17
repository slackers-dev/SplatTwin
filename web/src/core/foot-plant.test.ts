import { describe, expect, it } from 'vitest';
import { FootPlant } from './foot-plant';

// Reproduzierbares Rauschen (LCG), gleichverteilt in [-1, 1]
function noise(seed: number): () => number {
  let s = seed;
  return () => {
    s = (s * 1664525 + 1013904223) % 4294967296;
    return (s / 4294967296) * 2 - 1;
  };
}

/** Spielt Messungen (Stelle, Hoehe) mit fps ab, Rueckgabe: Stelle des Fusses je Bild. */
function play(meas: (t: number) => { at: [number, number]; lift: number }, seconds: number, fps: number, plant = new FootPlant()) {
  const out: { t: number; at: [number, number]; planted: boolean }[] = [];
  for (let i = 0; i <= seconds * fps; i++) {
    const m = meas(i / fps);
    out.push({ t: i / fps, ...plant.step(m.at, m.lift, i ? 1 / fps : 0) });
  }
  return out;
}

const path = (out: { at: [number, number] }[]) =>
  out.slice(1).reduce((s, o, i) => s + Math.hypot(o.at[0] - out[i]!.at[0], o.at[1] - out[i]!.at[1]), 0);

describe('Fuss festhalten', () => {
  it('bleibt stehen, wenn die gemessene Stelle nur rauscht (+-10 cm)', () => {
    const r = noise(3);
    const out = play(() => ({ at: [0.1 + 0.1 * r(), -0.05 + 0.1 * r()], lift: 0.01 * r() }), 10, 30);
    expect(out.every((o) => o.planted)).toBe(true);
    expect(path(out)).toBe(0);
  });

  it('macht einen echten Schritt mit und steht danach wieder', () => {
    const out = play((t) => ({ at: [t < 2 ? 0 : 0.4, 0], lift: 0 }), 4, 30);
    const end = out.at(-1)!;
    expect(end.at[0]).toBeCloseTo(0.4, 1);
    // der Schritt dauert hoechstens eine halbe Sekunde
    const arrived = out.find((o) => o.t > 2 && Math.abs(o.at[0] - 0.4) < 0.03)!;
    expect(arrived.t - 2).toBeLessThan(0.5);
    // danach steht er still
    expect(path(out.filter((o) => o.t > arrived.t + 0.3))).toBeLessThan(0.03);
  });

  it('folgt der Messung, solange der Fuss in der Luft ist, und setzt dort wieder auf', () => {
    const out = play((t) => ({ at: [t, 0], lift: t > 1 && t < 2 ? 0.2 : 0 }), 3, 30);
    const air = out.filter((o) => o.t > 1.05 && o.t < 1.95);
    expect(air.every((o) => !o.planted && Math.abs(o.at[0] - o.t) < 1e-9)).toBe(true);
    // wieder unten: festgehalten an der Stelle des Aufsetzens, obwohl die Messung weiter wandert (unter 25 cm)
    const down = out.find((o) => o.t > 2 && o.planted)!;
    const later = out.find((o) => o.t > down.t + 0.15)!;
    expect(later.at[0]).toBeCloseTo(down.at[0], 6);
  });

  it('flackert nicht knapp ueber dem Boden (Hysterese)', () => {
    const r = noise(7);
    // erst aufgesetzt, dann rauscht die Hoehe zwischen 0 und 8 cm: bleibt unten
    const out = play((t) => ({ at: [0, 0], lift: t < 0.5 ? 0 : 0.04 + 0.04 * r() }), 5, 30);
    expect(out.every((o) => o.planted)).toBe(true);
  });

  it('haengt nicht von der Bildrate ab', () => {
    const step = (fps: number) => play((t) => ({ at: [t < 1 ? 0 : 0.5, 0], lift: 0 }), 1.2, fps).at(-1)!.at[0];
    expect(Math.abs(step(30) - step(60))).toBeLessThan(0.02);
  });
});
