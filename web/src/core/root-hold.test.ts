import { describe, expect, it } from 'vitest';
import { RootHold } from './root-hold';

// Reproduzierbares Rauschen (LCG), gleichverteilt in [-1, 1]
function noise(seed: number): () => number {
  let s = seed;
  return () => {
    s = (s * 1664525 + 1013904223) % 4294967296;
    return (s / 4294967296) * 2 - 1;
  };
}

/** Spielt eine Bahn pos(t) mit fps ab, Rueckgabe: Standorte je Bild. */
function play(path: (t: number) => [number, number], seconds: number, fps: number, hold = new RootHold()) {
  const out: { t: number; p: [number, number] }[] = [];
  for (let i = 0; i <= seconds * fps; i++) out.push({ t: i / fps, p: hold.step(path(i / fps), i ? 1 / fps : 0) });
  return out;
}

describe('Standort ruhig halten', () => {
  it('bleibt stehen, wenn die Messung nur zittert (Tiefe +-20 cm, seitlich +-4 cm)', () => {
    const r = noise(1);
    const out = play(() => [0.3 + 0.04 * r(), -1 + 0.2 * r()], 10, 30);
    for (const { p } of out) {
      expect(Math.abs(p[0] - 0.3)).toBeLessThan(0.05);
      expect(Math.abs(p[1] + 1)).toBeLessThan(0.2);
    }
    // nach dem Einschwingen bewegt sich der Avatar gar nicht mehr
    const late = out.filter((o) => o.t > 1);
    const moved = late.slice(1).reduce((s, o, i) => s + Math.hypot(o.p[0] - late[i]!.p[0], o.p[1] - late[i]!.p[1]), 0);
    expect(moved).toBeLessThan(0.01);
  });

  it('geht einen echten Schritt mit (60 cm zur Seite) und steht danach wieder', () => {
    const out = play((t) => [t < 2 ? 0 : 0.6, 0], 5, 30);
    const at = (t: number) => out.find((o) => o.t >= t)!.p;
    expect(at(1.9)[0]).toBeCloseTo(0, 5);
    expect(at(3.5)[0]).toBeGreaterThan(0.5);
    expect(at(5)[0]).toBeCloseTo(at(4.5)[0], 2);
  });

  it('geht einen Schritt nach vorne mit (50 cm in der Tiefe)', () => {
    const out = play((t) => [0, t < 1 ? -1 : -0.5], 4, 30);
    expect(out.at(-1)!.p[1]).toBeGreaterThan(-0.62);
  });

  it('haengt nicht von der Bildrate ab', () => {
    const path = (t: number): [number, number] => [t < 1 ? 0 : 0.8, t < 1 ? 0 : 0.4];
    const a = play(path, 3, 30).find((o) => o.t >= 1.8)!.p;
    const b = play(path, 3, 120).find((o) => o.t >= 1.8)!.p;
    expect(Math.abs(a[0] - b[0])).toBeLessThan(0.03);
    expect(Math.abs(a[1] - b[1])).toBeLessThan(0.03);
  });

  it('nach reset gilt die naechste Position sofort', () => {
    const h = new RootHold();
    h.step([0, 0], 0);
    h.step([0.05, 0], 1 / 30);
    h.reset();
    expect(h.step([1, -1], 1 / 30)).toEqual([1, -1]);
  });
});
