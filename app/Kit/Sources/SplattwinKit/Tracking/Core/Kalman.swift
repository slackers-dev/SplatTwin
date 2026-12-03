import Foundation

// Kalman-Filter mit Constant-Velocity-Modell fuer einen 3D-Punkt (SW09 Tracking),
// Port von kalman.ts aus dem Browser-Prototyp (Git-Tag browser-prototyp).
//
// Zustand pro Achse:  x = [Position, Geschwindigkeit]
// Systemmodell:       F = [[1, dt], [0, 1]], Prozessrauschen aus zufaelliger Beschleunigung (sigmaA)
// Messmodell:         H = [1, 0], Messrauschen sigmaZ
//
// Die drei Achsen sind unabhaengig und haben dieselben Parameter, deshalb
// teilen sie sich eine einzige 2x2-Kovarianzmatrix P.

public final class KalmanPoint {
    /** Position, nil solange noch nie gemessen wurde. */
    public var p: Vec3?
    public var v = Vec3(0, 0, 0)
    /** Kovarianz [[a, b], [c, d]] als [a, b, c, d] */
    public var P: [Double] = [1, 0, 0, 1]

    public init() {}

    public func reset() {
        p = nil
    }

    /**
     * z: Messung oder nil (keine Messung -> nur Vorhersage).
     * Rueckgabe: gefilterte Position oder nil, solange noch nie gemessen wurde.
     */
    @discardableResult
    public func step(_ z: Vec3?, dt: Double, sigmaA: Double, sigmaZ: Double) -> Vec3? {
        guard var p else {
            guard let z else { return nil }
            self.p = z
            v = Vec3(0, 0, 0)
            P = [sigmaZ * sigmaZ, 0, 0, 1]
            return z
        }

        // --- Vorhersage: x = F x,  P = F P F^T + Q
        p += v * dt
        var a = P[0], b = P[1], c = P[2], d = P[3]
        let q = sigmaA * sigmaA
        let dt2 = dt * dt
        a = a + dt * (b + c) + dt2 * d + (q * dt2 * dt2) / 4
        b = b + dt * d + (q * dt2 * dt) / 2
        c = c + dt * d + (q * dt2 * dt) / 2
        d = d + q * dt2

        guard let z else {
            // Ohne Messung laeuft der Punkt mit abklingender Geschwindigkeit weiter.
            v *= 0.85
            P = [min(a, 1), b, c, min(d, 10)]
            self.p = p
            return p
        }

        // --- Korrektur: K = P H^T / (H P H^T + R)
        let S = a + sigmaZ * sigmaZ
        let k0 = a / S
        let k1 = c / S
        let y = z - p // Innovation
        p += k0 * y
        v += k1 * y
        P = [(1 - k0) * a, (1 - k0) * b, c - k1 * a, d - k1 * b]
        self.p = p
        return p
    }
}
