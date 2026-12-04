import Foundation

// Extended Kalman Filter fuer die Fusion mehrerer Kameras (SW09 Tracking + 3DRecon),
// Port von ekf.ts aus dem Browser-Prototyp (Git-Tag browser-prototyp).
//
// Statt zuerst zu triangulieren und dann zu glaetten, haelt der Filter pro Gelenk
// den 3D-Zustand  x = [Position (3), Geschwindigkeit (3)]  in Koordinaten von Kamera A.
// Jede Kamera korrigiert ihn einzeln mit ihrem 2D-Bildpunkt:
//
//   Bewegungsmodell:  Constant Velocity, Unsicherheit = zufaellige Beschleunigung sigmaA
//   Messmodell:       h(x) = Projektion von R p + T auf die Bildebene  (nichtlinear -> EKF,
//                     linearisiert ueber die Jacobi-Matrix H)
//
// Vorteile gegenueber der Triangulation:
// - Die Kameras muessen nicht gleichzeitig aufnehmen: jede Messung wird zu ihrem
//   eigenen Zeitpunkt eingerechnet.
// - Sieht nur eine Kamera ein Gelenk, schraenkt sie den Zustand trotzdem ein.
// - Messungen, die nicht zur Vorhersage passen, werden verworfen (Gating).
//
// Zeiten in Millisekunden wie im Original.

public enum EKFConstants {
    /** Chi-Quadrat, 2 Freiheitsgrade, 99.9 % */
    public static let gate2D = 13.8
    /** Chi-Quadrat, 3 Freiheitsgrade, 99.9 % */
    public static let gate3D = 16.3
    /** so viele verworfene Messungen in Folge -> Gelenk neu starten */
    public static let maxRejects = 20
    /** so lange ohne passende Messung -> Gelenk gilt als verloren (ms) */
    public static let lostAfterMs = 1000.0
    /** Unsicherheit der 3D-Schaetzung einer einzelnen Kamera (m) */
    public static let monoSigma = 0.1
}

public final class JointEKF {
    /** [px, py, pz, vx, vy, vz] */
    public var x: [Double]?
    /** 6x6 Kovarianz */
    public var P: LinAlg.Matrix?
    /** Zeitpunkt des Zustands (ms) */
    public var t = 0.0
    public var rejects = 0
    public var lastAccepted = 0.0

    public init() {}

    public var ready: Bool { x != nil }

    /** Position oder nil */
    public var position: Vec3? { x.map { Vec3($0[0], $0[1], $0[2]) } }

    public func initialize(_ p: Vec3, t: Double, sigma: Double = 0.05) {
        x = [p.x, p.y, p.z, 0, 0, 0]
        var P = LinAlg.zeros(6, 6)
        for i in 0..<3 {
            P[i][i] = sigma * sigma
            P[i + 3][i + 3] = 1
        }
        self.P = P
        self.t = t
        rejects = 0
        lastAccepted = t
    }

    public func drop() {
        x = nil
        P = nil
    }

    /**
     * Vorhersage auf den Zeitpunkt t. dt darf leicht negativ sein, wenn das Bild einer
     * Kamera aelter ist als die letzte Korrektur: dann wird zurueckgerechnet.
     */
    public func predict(t: Double, sigmaA: Double) {
        let dt = (t - self.t) / 1000
        self.t = t
        guard dt != 0, var x, var P else { return }
        for i in 0..<3 { x[i] += x[i + 3] * dt }
        // P = F P F^T mit F = [[I, dt I], [0, I]]
        for i in 0..<3 { for j in 0..<6 { P[i][j] += dt * P[i + 3][j] } }
        for i in 0..<6 { for j in 0..<3 { P[i][j] += dt * P[i][j + 3] } }
        // + Q: Prozessrauschen aus zufaelliger Beschleunigung
        let a = abs(dt), q = sigmaA * sigmaA
        for i in 0..<3 {
            P[i][i] += (q * pow(a, 4)) / 4
            P[i][i + 3] += (q * pow(a, 3)) / 2
            P[i + 3][i] += (q * pow(a, 3)) / 2
            P[i + 3][i + 3] += q * a * a
        }
        self.x = x
        self.P = P
    }

    /**
     * Allgemeine Kalman-Korrektur mit Innovation y, Jacobi-Matrix H und Messrauschen sigma.
     * Verwirft die Messung, wenn sie statistisch nicht zur Vorhersage passt.
     */
    private func correct(_ y: [Double], _ H: LinAlg.Matrix, _ sigma: Double, _ gate: Double) -> Bool {
        guard var x, let P else { return false }
        let PHt = LinAlg.mul(P, LinAlg.transpose(H))
        var S = LinAlg.mul(H, PHt)
        for i in 0..<S.count { S[i][i] += sigma * sigma }
        guard let Sinv = LinAlg.inverse(S) else { return false }
        // Mahalanobis-Distanz der Innovation
        var d2 = 0.0
        for i in 0..<y.count { for j in 0..<y.count { d2 += y[i] * Sinv[i][j] * y[j] } }
        if d2 > gate { return false }

        let K = LinAlg.mul(PHt, Sinv)
        for i in 0..<6 { for j in 0..<y.count { x[i] += K[i][j] * y[j] } }
        let KH = LinAlg.mul(K, H)
        var next = LinAlg.zeros(6, 6)
        for i in 0..<6 {
            for j in 0..<6 {
                var s = P[i][j]
                for k in 0..<6 { s -= KH[i][k] * P[k][j] }
                next[i][j] = s
            }
        }
        // symmetrisch halten (Rundungsfehler)
        for i in 0..<6 {
            for j in 0..<i {
                let m = (next[i][j] + next[j][i]) / 2
                next[i][j] = m
                next[j][i] = m
            }
        }
        self.x = x
        self.P = next
        return true
    }

    /**
     * 2D-Messung einer Kamera: n = normierter Bildpunkt, Kamerapose x_cam = R p + T.
     * sigmaMeters ist die Messunsicherheit am Ort des Gelenks; im Bild wird sie mit der Tiefe kleiner.
     */
    @discardableResult
    public func update2D(_ n: Vec2, R: Mat3, T: Vec3, sigmaMeters: Double, scale: Double = 1) -> Bool {
        guard let x else { return false }
        let px = x[0], py = x[1], pz = x[2]
        let r = R.e
        let qx = r[0] * px + r[1] * py + r[2] * pz + T.x
        let qy = r[3] * px + r[4] * py + r[5] * pz + T.y
        let qz = r[6] * px + r[7] * py + r[8] * pz + T.z
        if qz < 0.1 { return false } // hinter der Kamera
        let y = [n.x - qx / qz, n.y - qy / qz]
        // Jacobi-Matrix der Projektion nach der Position: (1/qz) [[1, 0, -qx/qz], [0, 1, -qy/qz]] R
        var H = LinAlg.zeros(2, 6)
        for j in 0..<3 {
            H[0][j] = (r[j] - (qx / qz) * r[6 + j]) / qz
            H[1][j] = (r[3 + j] - (qy / qz) * r[6 + j]) / qz
        }
        return correct(y, H, (sigmaMeters / qz) * scale, EKFConstants.gate2D)
    }

    /** Direkte 3D-Messung (schwache Stuetze aus der Einzelschaetzung einer Kamera). */
    @discardableResult
    public func update3D(_ z: Vec3, sigma: Double) -> Bool {
        guard let x else { return false }
        let y = [z.x - x[0], z.y - x[1], z.z - x[2]]
        var H = LinAlg.zeros(3, 6)
        H[0][0] = 1
        H[1][1] = 1
        H[2][2] = 1
        return correct(y, H, sigma, EKFConstants.gate3D)
    }
}

/** Beobachtung eines Gelenks durch eine Kamera. */
public struct JointObservation: Equatable, Sendable {
    /** normierter, entzerrter Bildpunkt */
    public var n: Vec2
    /** Sichtbarkeit laut Erkennung, 0..1 */
    public var vis: Double
    /** 3D-Schaetzung dieser Kamera relativ zur Huefte, in den Achsen von Kamera A */
    public var mono: Vec3

    public init(n: Vec2, vis: Double, mono: Vec3) {
        self.n = n
        self.vis = vis
        self.mono = mono
    }
}

public struct EKFParams {
    public var sigmaA: Double
    public var sigmaZ: Double
    /** Startpunkt fuer noch unbekannte Gelenke (z.B. aus der Triangulation) */
    public var initial: ((Int) -> Vec3?)?

    public init(sigmaA: Double, sigmaZ: Double, initial: ((Int) -> Vec3?)? = nil) {
        self.sigmaA = sigmaA
        self.sigmaZ = sigmaZ
        self.initial = initial
    }
}

public final class SkeletonEKF {
    public private(set) var joints: [JointEKF]
    /** Position der Huefte in Kamera A (aus der letzten Korrektur) */
    public var offset: Vec3?
    /** verworfene Messungen der letzten Korrektur */
    public var rejected = 0

    public init(count: Int = 33) {
        joints = (0..<count).map { _ in JointEKF() }
    }

    public func reset() {
        joints.forEach { $0.drop() }
        offset = nil
    }

    public func positions() -> [Vec3?] {
        joints.map(\.position)
    }

    /**
     * Rechnet die Beobachtungen EINER Kamera zum Zeitpunkt t (ms) ein.
     * R, T: Pose der Kamera (x_cam = R p + T), fuer Kamera A die Identitaet.
     */
    @discardableResult
    public func updateCamera(t: Double, obs: [JointObservation?], R: Mat3, T: Vec3, params: EKFParams) -> Self {
        rejected = 0
        for j in joints where j.ready { j.predict(t: t, sigmaA: params.sigmaA) }
        let ob = { (i: Int) -> JointObservation? in i < obs.count ? obs[i] : nil }

        // Wo liegt die Huefte? Mittel aus (Zustand - Einzelschaetzung) ueber alle bekannten Gelenke.
        var sum = Vec3(0, 0, 0)
        var count = 0
        for (i, j) in joints.enumerated() {
            guard let x = j.x, let m = ob(i)?.mono else { continue }
            sum = Vec3(sum.x + x[0] - m.x, sum.y + x[1] - m.y, sum.z + x[2] - m.z)
            count += 1
        }
        let c = Double(count)
        let off: Vec3? = count >= 3 ? Vec3(sum.x / c, sum.y / c, sum.z / c) : nil

        for (i, j) in joints.enumerated() {
            let o = ob(i)
            var guess: Vec3?
            if let o, let off { guess = o.mono + off }
            if !j.ready {
                if let start = params.initial?(i) ?? guess { j.initialize(start, t: t) }
                continue
            }
            if let o {
                let accepted = j.update2D(o.n, R: R, T: T, sigmaMeters: params.sigmaZ, scale: 1 / max(o.vis, 0.3))
                if accepted {
                    j.rejects = 0
                    j.lastAccepted = t
                    // Die 3D-Einzelschaetzung haelt die Tiefe, wenn nur eine Kamera das Gelenk sieht.
                    if let guess { j.update3D(guess, sigma: max(EKFConstants.monoSigma, 4 * params.sigmaZ)) }
                } else {
                    j.rejects += 1
                    rejected += 1
                }
            }
            if j.rejects > EKFConstants.maxRejects || t - j.lastAccepted > EKFConstants.lostAfterMs { j.drop() }
        }

        if let off { offset = off }
        return self
    }
}
