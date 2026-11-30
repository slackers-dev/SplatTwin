import Foundation

// Gelernter Posen-Prior (Entscheidung 0015): ein Gauss-Mischmodell ueber die Richtungen von Hals,
// Oberarmen, Unterarmen, Oberschenkeln und Unterschenkeln im Rumpfsystem, gelernt aus der CMU Motion
// Capture Database (scripts/pose-prior/train.py). Es kennt, wie Glieder eines Menschen zueinander stehen.
//
// Pro Bild: zuerst die wahrscheinlichste Komponente k aus den sicher gesehenen Gliedern (select), dann
// die MAP-Schaetzung zu ihr (map):
//   x = argmin  sum_i w_i (x_i - z_i)^2  +  (x - mu_k)^T P_k (x - mu_k)  =  (W + P_k)^-1 (W z + P_k mu_k)
// w_i: Vertrauen in die Messung. Unsichere und verdeckte Glieder bekommen wenig und folgen dem Prior,
// gegeben die sicheren (der "Leitfaden"). Sichere Glieder bleiben, ausser die ganze Pose ist
// passt einzeln nicht zum Rest (bedingter Mahalanobis ueber der Schwelle), dann zieht der Prior es mit.

public final class PosePrior: @unchecked Sendable {
    public static let dimension = 27
    let weights: [Double]
    let means: [[Double]]
    let precisions: [[[Double]]]
    /** Dieselben Matrizen flach (zeilenweise), fuer die schnellen Schleifen */
    let flat: [[Double]]
    /** logdet - 2 log Gewicht je Komponente */
    let offsets: [Double]
    let logdets: [Double]

    struct File: Decodable {
        var bones: [String]
        var dimension: Int
        var weights: [Double]
        var means: [[Double]]
        var precisions: [[Double]]
        var logdets: [Double]
    }

    public enum LoadError: Error { case format(String) }

    public init(json: Data) throws {
        let f = try JSONDecoder().decode(File.self, from: json)
        guard f.dimension == Self.dimension, f.bones == Bone.allCases.map(\.rawValue) else {
            throw LoadError.format("Knochen oder Dimension passen nicht zu Bone.allCases")
        }
        let n = Self.dimension
        guard f.means.count == f.weights.count, f.precisions.count == f.weights.count,
              f.logdets.count == f.weights.count, f.means.allSatisfy({ $0.count == n }),
              f.precisions.allSatisfy({ $0.count == n * n }) else {
            throw LoadError.format("Groessen der Komponenten passen nicht")
        }
        weights = f.weights
        means = f.means
        precisions = f.precisions.map { flat in (0..<n).map { Array(flat[$0 * n ..< ($0 + 1) * n]) } }
        logdets = f.logdets
        flat = f.precisions
        offsets = zip(f.logdets, f.weights).map { $0 - 2 * log(max($1, 1e-12)) }
    }

    /** Der mitgelieferte Prior (Resources/pose-prior.json), nil wenn er fehlt oder nicht passt. */
    public static let bundled: PosePrior? = {
        guard let url = Bundle.module.url(forResource: "pose-prior", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? PosePrior(json: data)
    }()

    /**
     * Wahrscheinlichste Komponente fuer die Messung z. Nur bekannte Werte zaehlen: unbekannte werden je
     * Komponente durch deren Mittel ersetzt (tragen nichts bei). Gibt die Komponente und das
     * Mahalanobis-Quadrat der Messung zu ihr zurueck.
     */
    public func select(_ z: [Double], known: [Bool]) -> (component: Int, mahalanobis: Double)? {
        let n = Self.dimension
        guard z.count == n, known.count == n else { return nil }
        var best: (Int, Double)?
        var bestCost = Double.infinity
        var d = [Double](repeating: 0, count: n)
        for k in flat.indices {
            let mu = means[k]
            for i in 0..<n { d[i] = known[i] ? z[i] - mu[i] : 0 }
            let q = Self.quad(flat[k], d, n)
            let cost = q + offsets[k]
            if cost < bestCost {
                bestCost = cost
                best = (k, q)
            }
        }
        return best
    }

    /**
     * Wie gut passt jeder Knochen zum Rest, unter Komponente k? Mahalanobis-Quadrat seiner Richtung zur
     * bedingten Verteilung gegeben die anderen bekannten Werte. Mit der Praezisionsmatrix direkt:
     * bedingte Praezision = Block P_bb, bedingtes Mittel = mu_b - P_bb^-1 P_b,rest (z_rest - mu_rest).
     */
    public func conditional(_ z: [Double], known: [Bool], component k: Int) -> [Double] {
        (0 ..< Self.dimension / 3).map { conditional(z, known: known, component: k, bone: $0) }
    }

    /** Wie conditional(_:known:component:), nur fuer Knochen b. */
    public func conditional(_ z: [Double], known: [Bool], component k: Int, bone b: Int) -> Double {
        let n = Self.dimension, mu = means[k]
        return flat[k].withUnsafeBufferPointer { P in
            var M = [Double](repeating: 0, count: 12)
            for ii in 0..<3 {
                let i = b * 3 + ii
                var acc = 0.0
                for j in 0..<n where known[j] && j / 3 != b { acc += P[i * n + j] * (z[j] - mu[j]) }
                for jj in 0..<3 { M[ii * 4 + jj] = P[i * n + b * 3 + jj] }
                M[ii * 4 + 3] = acc
            }
            guard let shift = Self.solve(&M, 3) else { return 0 }
            var e = [0.0, 0.0, 0.0]
            for ii in 0..<3 { e[ii] = z[b * 3 + ii] - (mu[b * 3 + ii] - shift[ii]) }
            var q = 0.0
            for ii in 0..<3 { for jj in 0..<3 { q += e[ii] * P[(b * 3 + ii) * n + b * 3 + jj] * e[jj] } }
            return q
        }
    }

    /** MAP-Schaetzung zur Komponente k: x = (W + P)^-1 (W z + P mu), w = Vertrauen je Wert. */
    public func map(_ z: [Double], trust w: [Double], component k: Int) -> [Double]? {
        let n = Self.dimension
        guard z.count == n, w.count == n, weights.indices.contains(k) else { return nil }
        let P = precisions[k], mu = means[k]
        // Erweiterte Matrix [A | b] flach, Gauss mit Spaltenpivot
        var M = [Double](repeating: 0, count: n * (n + 1))
        for i in 0..<n {
            var pm = 0.0
            for j in 0..<n {
                M[i * (n + 1) + j] = P[i][j]
                pm += P[i][j] * mu[j]
            }
            M[i * (n + 1) + i] += w[i]
            M[i * (n + 1) + n] = w[i] * z[i] + pm
        }
        return Self.solve(&M, n)
    }

    static func solve(_ M: inout [Double], _ n: Int) -> [Double]? {
        let m = n + 1
        for c in 0..<n {
            var p = c
            for r in c + 1 ..< n where abs(M[r * m + c]) > abs(M[p * m + c]) { p = r }
            guard abs(M[p * m + c]) > 1e-12 else { return nil }
            if p != c { for j in 0..<m { M.swapAt(c * m + j, p * m + j) } }
            let piv = M[c * m + c]
            for r in c + 1 ..< n {
                let f = M[r * m + c] / piv
                if f == 0 { continue }
                for j in c..<m { M[r * m + j] -= f * M[c * m + j] }
            }
        }
        var x = [Double](repeating: 0, count: n)
        for i in stride(from: n - 1, through: 0, by: -1) {
            var s = M[i * m + n]
            for j in i + 1 ..< n { s -= M[i * m + j] * x[j] }
            x[i] = s / M[i * m + i]
        }
        return x
    }

    /** d^T P d, P flach n x n */
    static func quad(_ P: [Double], _ d: [Double], _ n: Int) -> Double {
        P.withUnsafeBufferPointer { p in
            d.withUnsafeBufferPointer { v in
                var s = 0.0
                for i in 0..<n where v[i] != 0 {
                    var row = 0.0
                    let base = i * n
                    for j in 0..<n { row += p[base + j] * v[j] }
                    s += v[i] * row
                }
                return s
            }
        }
    }

}

// MARK: - Anwenden auf das Skelett

/**
 * Mahalanobis-Quadrat eines Knochens gegeben den Rest (PosePrior.conditional), ab dem er als falsch
 * gemessen gilt (bei Staerke 0.5). Gemessen mit MediaPipe auf zwei Testvideos: bei 25 greift der Prior
 * bei 6 % der natuerlichen Posen ein und findet 70 % der absichtlich kaputten Glieder (ueberstreckter
 * Ellbogen, Unterschenkel nach vorne oben, Oberschenkel nach hinten oben).
 */
let priorBoneThreshold = 25.0
/**
 * Grobe Fehler: dasselbe Mass, aber zur Komponente, die OHNE diesen Knochen gewaehlt wurde (sonst sucht
 * sich der Prior eine Komponente, die den Fehler halbwegs erklaert). Echte MediaPipe-Posen streuen dabei
 * stark (99.9 % unter etwa 750), darum nur fuer grobe Fehler. Zusammen mit priorBoneThreshold: 7 %
 * Eingriffe bei natuerlichen Posen, 73 % der kaputten Glieder gefunden.
 */
let priorGrossThreshold = 1000.0
/** Vertrauen in ein unsicheres oder falsches Glied (1 / Varianz einer Einheitsrichtung) */
let priorActiveTrust = 10.0
/** Vertrauen in ein sicheres, passendes Glied (praktisch: Messung bleibt) */
let priorPassiveTrust = 1e4
/** Ab dieser visibility gilt ein Glied als sicher gesehen */
let priorKnownVisibility = 0.5

/** Reihenfolge der Knochen beim Zurueckschreiben: erst die am Rumpf, dann die aeusseren. */
private let priorOrder: [Bone] = [.neck, .lUpperArm, .rUpperArm, .lThigh, .rThigh, .lForearm, .rForearm, .lShin, .rShin]

/**
 * Zieht die Pose zum Prior. P: Gelenke relativ zur Huefte (Achsen des Avatars), visibility: Sicherheit
 * der Messung je Gelenk in diesem Bild (0 = nicht gemessen, z.B. eingefroren oder vorhergesagt),
 * strength 0 (aus) bis 1 (stark).
 * - Unsichere oder verdeckte Glieder folgen immer dem Prior, gegeben die sicheren (Leitfaden).
 * - Sichere Glieder bleiben, solange sie zum Rest passen. Passt eines nicht (bedingter Mahalanobis ueber
 *   der Schwelle), wird es wie ein unsicheres behandelt, weich bis zur doppelten Schwelle. Die Staerke
 *   verschiebt die Schwelle.
 * Laengen bleiben, nur Richtungen aendern sich (die Laengen setzt danach constrainBody). Zaehlt in
 * report.prior, wie viele Knochen sich um mehr als 10 Grad gedreht haben.
 */
public func applyPrior(_ points: [Vec3?]?, visibility: [Double], prior: PosePrior, strength: Double,
                       report: inout LimitReport) -> [Vec3?]? {
    guard var P = points, strength > 0, let R = torsoBasis(P) else { return points }
    let bones = Bone.allCases
    let n = PosePrior.dimension
    var z = [Double](repeating: 0, count: n)
    var known = [Bool](repeating: false, count: n)
    var vis = [Double](repeating: 0, count: bones.count)
    var present = [Bool](repeating: false, count: bones.count)
    for (b, bone) in bones.enumerated() {
        guard let (a, c) = bone.ends(P) else { continue }
        let d = R.mulT(c - a)
        let len = d.norm
        guard len > 1e-6 else { continue }
        present[b] = true
        vis[b] = boneVisibility(bone, visibility)
        for k in 0..<3 {
            z[b * 3 + k] = [d.x, d.y, d.z][k] / len
            known[b * 3 + k] = vis[b] >= priorKnownVisibility
        }
    }
    guard present.filter({ $0 }).count >= 5, known.filter({ $0 }).count >= 12 else { return points }
    // Staerke 0.5 -> Schwelle, 1 -> die Haelfte, klein -> viel hoeher
    let threshold = priorBoneThreshold * pow(2, 1 - 2 * min(strength, 1))
    // Falsche Glieder suchen: das schlechteste ueber der Schwelle gilt als unbekannt, dann nochmals
    // (hoechstens zwei), weil ein falsches Glied auch die Wahl der Komponente verfaelscht.
    let gross = priorGrossThreshold * pow(2, 1 - 2 * min(strength, 1))
    var activity = [Double](repeating: 0, count: bones.count)
    var k = 0
    for round in 0..<3 {
        guard let sel = prior.select(z, known: known) else { return points }
        k = sel.component
        if round == 2 { break }
        let c = prior.conditional(z, known: known, component: k)
        // Score je bekanntem Knochen: das Groessere aus bedingtem Mass / Schwelle und Leave-one-out / grob
        var worst = -1, worstScore = 1.0
        for b in bones.indices where known[b * 3] {
            var score = c[b] / threshold
            var without = known
            for i in 0..<3 { without[b * 3 + i] = false }
            if let other = prior.select(z, known: without) {
                score = max(score, prior.conditional(z, known: without, component: other.component, bone: b) / gross)
            }
            if score > worstScore { worst = b; worstScore = score }
        }
        guard worst >= 0 else { break }
        activity[worst] = min(1, worstScore - 0.5)
        for i in 0..<3 { known[worst * 3 + i] = false }
    }
    var w = [Double](repeating: 0, count: n)
    for b in bones.indices {
        let wb: Double
        if vis[b] >= priorKnownVisibility {
            wb = exp(log(priorPassiveTrust) * (1 - activity[b]) + log(priorActiveTrust) * activity[b])
        } else {
            // Unsicher: wenig Vertrauen, etwas aber, damit es beim Wechsel der Komponente nicht springt
            wb = priorActiveTrust * max(vis[b] * vis[b], 0.05)
        }
        for i in 0..<3 { w[b * 3 + i] = present[b] ? wb : 0 }
    }
    guard let x = prior.map(z, trust: w, component: k) else { return points }

    for bone in priorOrder {
        let b = bones.firstIndex(of: bone)!
        guard present[b], let (a, c) = bone.ends(P) else { continue }
        let local = Vec3(x[b * 3], x[b * 3 + 1], x[b * 3 + 2])
        guard local.norm > 1e-6 else { continue }
        let length = (c - a).norm
        let dir = R.mul(local) * (1 / local.norm)
        let old = (c - a) * (1 / length)
        if acos(max(-1, min(1, dir.dot(old)))) > 10 * Double.pi / 180 { report.prior += 1 }
        let shift = (a + dir * length) - c
        guard shift.norm > 1e-9 else { continue }
        if bone != .neck { P[bone.joints.child] = c + shift }
        for i in bone.carried { if let p = P[i] { P[i] = p + shift } }
    }
    return P
}

/** Sicherheit eines Knochens: die kleinere der beiden Enden (Hals: Ohren und Schultern) */
private func boneVisibility(_ bone: Bone, _ vis: [Double]) -> Double {
    func v(_ i: Int) -> Double { i < vis.count ? vis[i] : 0 }
    if bone == .neck {
        return min(max(v(BodyJoint.lEar), v(BodyJoint.rEar)), min(v(BodyJoint.lSh), v(BodyJoint.rSh)))
    }
    let j = bone.joints
    return min(v(j.parent), v(j.child))
}
