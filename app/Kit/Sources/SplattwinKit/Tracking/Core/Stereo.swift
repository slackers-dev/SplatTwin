import Foundation

// Zwei-Kamera-Geometrie (3DRecon 1-4): Kalibrierung der relativen Kamerapose
// aus den Gelenkpunkten einer Person und Triangulation der Gelenke. Port von stereo.ts aus dem Browser-Prototyp (Git-Tag browser-prototyp).
//
// Konventionen
// - Kamerakoordinaten: x nach rechts, y nach unten, z in Blickrichtung.
// - Normierte Bildkoordinaten n = K^-1 * Pixel, also n = [X/Z, Y/Z].
// - Relative Pose: x_B = R * x_A + T  (R als 3x3 zeilenweise).

/** Relative Pose von Kamera B zu Kamera A: x_B = R x_A + T, T in Metern. */
public struct StereoPose: Equatable, Sendable, Codable {
    public var R: Mat3
    public var T: Vec3

    public init(R: Mat3, T: Vec3) {
        self.R = R
        self.T = T
    }
}

public struct StereoCalibration: Equatable, Sendable {
    public var R: Mat3
    public var T: Vec3
    /** mittlerer Reprojektionsfehler in normierten Bildkoordinaten */
    public var rms: Double
    /** Kameraabstand in Metern */
    public var baseline: Double
    public var pairs: Int
    public var frames: Int

    public var pose: StereoPose { StereoPose(R: R, T: T) }
}

/** Ein Bild waehrend der Kalibrierung: dieselben Gelenke in beiden Kameras. */
public struct CalibrationFrame: Equatable, Sendable {
    public var nA: [Vec2]
    public var nB: [Vec2]
    /** 3D-Schaetzung je Kamera, Ursprung in der Huefte, Achsen der jeweiligen Kamera */
    public var WA: [Vec3]
    public var WB: [Vec3]

    public init(nA: [Vec2] = [], nB: [Vec2] = [], WA: [Vec3] = [], WB: [Vec3] = []) {
        self.nA = nA
        self.nB = nB
        self.WA = WA
        self.WB = WB
    }
}

/** Gruende, warum die Kalibrierung nicht gelingt. */
public enum StereoCalibrationError: Error, Equatable, LocalizedError {
    case tooFewFrames
    case noCameraPositions
    case camerasTooClose

    public var errorDescription: String? {
        switch self {
        case .tooFewFrames: return "Zu wenige Aufnahmen, in denen beide Kameras die Person sehen."
        case .noCameraPositions: return "Kamerapositionen konnten nicht geschätzt werden."
        case .camerasTooClose: return "Die Kameras stehen zu nah beieinander."
        }
    }
}

public enum Stereo {
    /** Brennweite in Bildhoehen aus dem vertikalen Oeffnungswinkel. */
    public static func focalFromFov(_ fovYDeg: Double) -> Double { 0.5 / tan((fovYDeg * Double.pi) / 360) }

    /** MediaPipe-Bildpunkt (0..1) -> normierte Bildkoordinaten. */
    public static func normalizePoint(_ p: Landmark, aspect: Double, focal: Double) -> Vec2 {
        Vec2(((p.x - 0.5) * aspect) / focal, (p.y - 0.5) / focal)
    }

    /**
     * Linsenverzeichnung rueckgaengig machen (OpenCV-Modell k1, k2, p1, p2, k3).
     * Eingabe: verzeichnete normierte Koordinaten. Das Modell ist nur vorwaerts
     * geschlossen loesbar, die Umkehrung laeuft als Fixpunkt-Iteration.
     */
    public static func undistort(_ xd: Double, _ yd: Double, _ dist: [Double]) -> Vec2 {
        let k = { (i: Int) -> Double in i < dist.count ? dist[i] : 0 }
        let k1 = k(0), k2 = k(1), p1 = k(2), p2 = k(3), k3 = k(4)
        var x = xd, y = yd
        for _ in 0..<20 {
            let r2 = x * x + y * y
            let radial = 1 + r2 * (k1 + r2 * (k2 + r2 * k3))
            let dx = 2 * p1 * x * y + p2 * (r2 + 2 * x * x)
            let dy = p1 * (r2 + 2 * y * y) + 2 * p2 * x * y
            x = (xd - dx) / radial
            y = (yd - dy) / radial
        }
        return Vec2(x, y)
    }

    /** Rotationsvektor -> Rotationsmatrix (Rodrigues). */
    public static func rodrigues(_ w: Vec3) -> Mat3 {
        let theta = w.norm
        if theta < 1e-12 { return .identity }
        let u = w * (1 / theta)
        let x = u.x, y = u.y, z = u.z
        let c = cos(theta), s = sin(theta), t = 1 - c
        return Mat3([
            t * x * x + c, t * x * y - s * z, t * x * z + s * y,
            t * x * y + s * z, t * y * y + c, t * y * z - s * x,
            t * x * z - s * y, t * y * z + s * x, t * z * z + c,
        ])
    }

    /**
     * Wo steht die Kamera relativ zur Person? Gegeben 3D-Punkte W (Kameraachsen,
     * Ursprung in der Huefte) und ihre Bildpunkte n, gesucht t mit n ~ W + t.
     * Aus u = (Wx+tx)/(Wz+tz) folgt linear:  tx - u*tz = u*Wz - Wx  (analog fuer v).
     */
    public static func solveTranslation(_ W: [Vec3], _ n: [Vec2]) -> Vec3? {
        var A: LinAlg.Matrix = [[0, 0, 0], [0, 0, 0], [0, 0, 0]]
        var b = [0.0, 0, 0]
        func accumulate(_ row: [Double], _ rhs: Double) {
            for i in 0..<3 {
                b[i] += row[i] * rhs
                for j in 0..<3 { A[i][j] += row[i] * row[j] }
            }
        }
        for k in 0..<W.count {
            let u = n[k].x, v = n[k].y
            accumulate([1, 0, -u], u * W[k].z - W[k].x)
            accumulate([0, 1, -v], v * W[k].z - W[k].y)
        }
        guard let x = LinAlg.solve(A, b) else { return nil }
        return Vec3(x[0], x[1], x[2])
    }

    /** Rotation R mit b ~ R a (Horn 1987, Quaternion als groesster Eigenvektor). */
    public static func hornRotation(_ a: [Vec3], _ b: [Vec3]) -> Mat3 {
        var S = [Double](repeating: 0, count: 9)
        for k in 0..<a.count {
            for i in 0..<3 { for j in 0..<3 { S[i * 3 + j] += a[k][i] * b[k][j] } }
        }
        let Sxx = S[0], Sxy = S[1], Sxz = S[2], Syx = S[3], Syy = S[4], Syz = S[5], Szx = S[6], Szy = S[7], Szz = S[8]
        let N: [[Double]] = [
            [Sxx + Syy + Szz, Syz - Szy, Szx - Sxz, Sxy - Syx],
            [Syz - Szy, Sxx - Syy - Szz, Sxy + Syx, Szx + Sxz],
            [Szx - Sxz, Sxy + Syx, -Sxx + Syy - Szz, Syz + Szy],
            [Sxy - Syx, Szx + Sxz, Syz + Szy, -Sxx - Syy + Szz],
        ]
        // Potenzmethode auf der verschobenen Matrix (alle Eigenwerte positiv).
        let shift = N.map { row in row.reduce(0) { $0 + abs($1) } }.max()!
        var q = [1.0, 0, 0, 0]
        for _ in 0..<2000 {
            var r = [Double](repeating: 0, count: 4)
            for i in 0..<4 {
                var s = 0.0
                for j in 0..<4 { s += N[i][j] * q[j] }
                r[i] = s + shift * q[i]
            }
            let len = (r[0] * r[0] + r[1] * r[1] + r[2] * r[2] + r[3] * r[3]).squareRoot()
            q = r.map { $0 / len }
        }
        let w = q[0], x = q[1], y = q[2], z = q[3]
        return Mat3([
            1 - 2 * (y * y + z * z), 2 * (x * y - w * z), 2 * (x * z + w * y),
            2 * (x * y + w * z), 1 - 2 * (x * x + z * z), 2 * (y * z - w * x),
            2 * (x * z - w * y), 2 * (y * z + w * x), 1 - 2 * (x * x + y * y),
        ])
    }

    /**
     * Triangulation ueber den Mittelpunkt der kuerzesten Verbindung beider Sehstrahlen.
     * Rueckgabe: Punkt in Koordinaten von Kamera A oder nil (parallel / hinter der Kamera).
     */
    public static func triangulate(_ nA: Vec2, _ nB: Vec2, R: Mat3, T: Vec3) -> Vec3? {
        let dA = Vec3(nA.x, nA.y, 1)
        let dB = R.mulT(Vec3(nB.x, nB.y, 1))
        let C = R.mulT(T) * -1 // Zentrum von Kamera B
        let a = dA.dot(dA), b = dA.dot(dB), c = dB.dot(dB), d = dA.dot(C), e = dB.dot(C)
        let den = a * c - b * b
        if den < 1e-9 { return nil }
        let s = (d * c - b * e) / den
        let u = (b * d - a * e) / den
        if s <= 0 || u <= 0 { return nil }
        return (dA * s + (C + dB * u)) * 0.5
    }

    /** Reprojektionsfehler eines Punktepaars (4 Residuen, normierte Koordinaten). */
    static func residual(_ nA: Vec2, _ nB: Vec2, _ R: Mat3, _ T: Vec3) -> [Double] {
        guard let X = triangulate(nA, nB, R: R, T: T) else { return [0.1, 0.1, 0.1, 0.1] }
        let Y = R.mul(X) + T
        return [X.x / X.z - nA.x, X.y / X.z - nA.y, Y.x / Y.z - nB.x, Y.y / Y.z - nB.y]
    }

    /**
     * Nichtlineare Minimierung des Reprojektionsfehlers (Levenberg-Marquardt) ueber
     * 3 Rotations- und 3 Translationsparameter. Die Laenge von T bleibt fest, weil
     * der Massstab aus Bildpunkten allein nicht bestimmbar ist.
     */
    static func refine(_ pairs: [(Vec2, Vec2)], _ R0: Mat3, _ T0: Vec3) -> (R: Mat3, T: Vec3, residuals: [Double]) {
        let len = T0.norm
        func apply(_ R: Mat3, _ T: Vec3, _ p: [Double]) -> (Mat3, Vec3) {
            let Tn = T + Vec3(p[3], p[4], p[5])
            return (rodrigues(Vec3(p[0], p[1], p[2])).mul(R), Tn * (len / Tn.norm))
        }
        func evaluate(_ R: Mat3, _ T: Vec3) -> [Double] {
            var r: [Double] = []
            r.reserveCapacity(pairs.count * 4)
            for (nA, nB) in pairs { r.append(contentsOf: residual(nA, nB, R, T)) }
            return r
        }
        func cost(_ r: [Double]) -> Double { r.reduce(0) { $0 + $1 * $1 } }

        var R = R0, T = T0
        var r = evaluate(R, T)
        var c = cost(r)
        var lambda = 1e-3
        let eps = 1e-6
        for _ in 0..<40 {
            var J: [[Double]] = []
            for k in 0..<6 {
                var p = [0.0, 0, 0, 0, 0, 0]
                p[k] = eps
                let (Rk, Tk) = apply(R, T, p)
                let rk = evaluate(Rk, Tk)
                J.append(rk.enumerated().map { i, v in (v - r[i]) / eps })
            }
            let JtJ = J.map { ji in
                J.map { jj in
                    var s = 0.0
                    for i in 0..<ji.count { s += ji[i] * jj[i] }
                    return s
                }
            }
            let g = J.map { ji in
                var s = 0.0
                for i in 0..<ji.count { s += ji[i] * r[i] }
                return -s
            }
            var improved = false
            var attempt = 0
            while attempt < 8 && !improved {
                let A = JtJ.enumerated().map { i, row in
                    row.enumerated().map { j, v in i == j ? v * (1 + lambda) + 1e-12 : v }
                }
                if let step = LinAlg.solve(A, g) {
                    let (Rn, Tn) = apply(R, T, step)
                    let rn = evaluate(Rn, Tn)
                    let cn = cost(rn)
                    if cn < c {
                        improved = cn < c * (1 - 1e-9)
                        R = Rn
                        T = Tn
                        r = rn
                        c = cn
                        lambda /= 3
                        break
                    }
                }
                lambda *= 5
                attempt += 1
            }
            if !improved { break }
        }
        return (R, T, r)
    }

    /** Kalibrierung aus aufgezeichneten Frames. Wirft einen Fehler, wenn die Daten nicht reichen. */
    public static func calibrate(_ frames: [CalibrationFrame]) throws -> StereoCalibration {
        let usable = frames.filter { $0.nA.count >= 6 }
        if usable.count < 20 { throw StereoCalibrationError.tooFewFrames }

        // 1) Startwert Rotation: beide Kameras schaetzen dieselbe Koerperpose,
        //    nur in ihren eigenen Achsen. Die Rotation dazwischen ist die Kamerarotation.
        let R0 = hornRotation(usable.flatMap(\.WA), usable.flatMap(\.WB))

        // 2) Startwert Translation: Position jeder Kamera relativ zur Huefte, pro Frame.
        var Ts: [Vec3] = []
        for f in usable {
            if let tA = solveTranslation(f.WA, f.nA), let tB = solveTranslation(f.WB, f.nB), tA.z > 0, tB.z > 0 {
                Ts.append(tB - R0.mul(tA))
            }
        }
        if Ts.count < 10 { throw StereoCalibrationError.noCameraPositions }
        let T0 = Vec3(VecMath.median(Ts.map(\.x)), VecMath.median(Ts.map(\.y)), VecMath.median(Ts.map(\.z)))
        if T0.norm < 0.05 { throw StereoCalibrationError.camerasTooClose }

        // 3) Verfeinerung: Reprojektionsfehler minimieren, danach Ausreisser
        //    (z.B. vertauschte Seiten) entfernen und noch einmal.
        var pairs: [(Vec2, Vec2)] = usable.flatMap { f in f.nA.enumerated().map { i, nA in (nA, f.nB[i]) } }
        var fit = refine(pairs, R0, T0)
        func errOf(_ res: [Double], _ i: Int) -> Double {
            let a = res[i * 4], b = res[i * 4 + 1], c = res[i * 4 + 2], d = res[i * 4 + 3]
            return (a * a + b * b + c * c + d * d).squareRoot()
        }
        let limit = 3 * VecMath.median(pairs.indices.map { errOf(fit.residuals, $0) }) + 1e-6
        let res0 = fit.residuals
        pairs = pairs.indices.filter { errOf(res0, $0) <= limit }.map { pairs[$0] }
        fit = refine(pairs, fit.R, fit.T)
        let R = fit.R
        var T = fit.T

        // 4) Massstab: Rumpfstrecken der triangulierten Punkte mit der metrischen
        //    Koerperschaetzung vergleichen.
        var ratios: [Double] = []
        for f in usable {
            let X = f.nA.enumerated().map { i, nA in triangulate(nA, f.nB[i], R: R, T: T) }
            var tri = 0.0, ref = 0.0
            for i in 0..<X.count {
                for j in (i + 1)..<max(X.count, i + 1) {
                    guard let Xi = X[i], let Xj = X[j] else { continue }
                    tri += (Xi - Xj).norm
                    ref += (f.WA[i] - f.WA[j]).norm
                }
            }
            if tri > 1e-6 { ratios.append(ref / tri) }
        }
        if !ratios.isEmpty { T = T * VecMath.median(ratios) }

        let rms = (fit.residuals.reduce(0) { $0 + $1 * $1 } / Double(max(1, pairs.count * 2))).squareRoot()
        return StereoCalibration(R: R, T: T, rms: rms, baseline: T.norm, pairs: pairs.count, frames: usable.count)
    }
}
