import { describe, expect, it } from 'vitest';
import { mixFace, mixQuat, type Quat } from './face';

// Drehung um y (Kopf dreht nach links der Person).
const yawQuat = (deg: number): Quat => [0, Math.sin((deg * Math.PI) / 360), 0, Math.cos((deg * Math.PI) / 360)];

describe('Gesicht', () => {
  it('mischt Drehungen auf dem kuerzeren Weg und den Mund linear', () => {
    const a = yawQuat(0),
      b = yawQuat(40);
    const m = mixQuat(a, [-b[0], -b[1], -b[2], -b[3]], 0.5); // gleiche Drehung, anderes Vorzeichen
    expect(m[1]).toBeCloseTo(Math.sin(Math.PI / 18), 2);
    expect(mixFace({ q: a, jaw: 0 }, { q: b, jaw: 1 }, 0.25)!.jaw).toBeCloseTo(0.25);
    expect(mixFace(null, { q: b, jaw: 1 }, 0.5)!.jaw).toBe(1);
  });
});
