// Kopf und Mund fuer den Avatar: Drehung des Kopfes und Mund offen, wie sie die Mac-App im Live-Bild sendet.
// Achsen wie der Avatar (x = links der Person, y oben, z zum Betrachter); Blick in die Kamera = keine Drehung.

export type Quat = [number, number, number, number];

/** Kopf fuer den Avatar: Drehung (x, y, z, w) und Mund offen (0..1). */
export interface FacePose {
  q: Quat;
  jaw: number;
}

function normalize(q: Quat): Quat {
  const n = Math.hypot(...q) || 1;
  return [q[0] / n, q[1] / n, q[2] / n, q[3] / n];
}

/** Zwischen zwei Drehungen (k = 0: a, 1: b), auf dem kuerzeren Weg. */
export function mixQuat(a: Quat, b: Quat, k: number): Quat {
  const dot = a[0] * b[0] + a[1] * b[1] + a[2] * b[2] + a[3] * b[3];
  const s = dot < 0 ? -1 : 1;
  return normalize([a[0] + (s * b[0] - a[0]) * k, a[1] + (s * b[1] - a[1]) * k, a[2] + (s * b[2] - a[2]) * k, a[3] + (s * b[3] - a[3]) * k]);
}

export function mixFace(a: FacePose | null, b: FacePose | null, k: number): FacePose | null {
  if (!a || !b) return b;
  return { q: mixQuat(a.q, b.q, k), jaw: a.jaw + (b.jaw - a.jaw) * k };
}
