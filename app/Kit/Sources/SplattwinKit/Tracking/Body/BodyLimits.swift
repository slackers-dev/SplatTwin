import Foundation

// Port von body-limits.ts aus dem Browser-Prototyp (Git-Tag browser-prototyp) (1:1, gleiche Zahlen bei gleichen Eingaben).
// Was ein Koerper nicht kann, kommt auch nicht im Avatar an:
// - Haende und Ellbogen dringen nicht in Rumpf und Kopf ein. Liegt ein gemessener Punkt darin
//   (Hand auf dem Bauch, Hand am Kopf, Rauschen), wird er an die Oberflaeche geschoben.
// - Knie knicken nicht nach vorne durch (hoechstens ein paar Grad Ueberstreckung).
// Rumpf als elliptischer Zylinder zwischen Huefte und Schultern, Kopf als Kugel um die Ohren.
// Masse aus den gemessenen Gelenken der Person, nicht fest.

/** Halbachsen des Rumpfs als Anteil der Schulterbreite (Abstand der Schultergelenke). */
private let torsoHalfWidth = 0.4
private let torsoHalfDepth = 0.33
/** Kopfradius als Anteil des Ohrabstands, plus Haare. */
private let headRadius = 0.5
private let headExtra = 0.02 // m
/** Dicke der Hand bzw. des Arms: so weit bleibt der Punkt von der Oberflaeche weg. */
private let limitMargin = 0.03 // m
private let kneeHyperextension = (8 * Double.pi) / 180

private let limitArms: [(joint: Int, children: [Int])] = [
    (BodyJoint.lWr, [17, 19, 21]),
    (BodyJoint.rWr, [18, 20, 22]),
    (BodyJoint.lEl, []),
    (BodyJoint.rEl, []),
]
private let limitLegs: [(hip: Int, knee: Int, ankle: Int, children: [Int])] = [
    (BodyJoint.lHip, BodyJoint.lKn, BodyJoint.lAn, [29, 31]),
    (BodyJoint.rHip, BodyJoint.rKn, BodyJoint.rAn, [30, 32]),
]

public struct LimitReport: Equatable, Sendable {
    /** Punkte, die aus Rumpf oder Kopf geschoben wurden */
    public var pushed: Int
    /** Knie, deren Ueberstreckung begrenzt wurde */
    public var knees: Int
    /** Knochen, deren gemessene Laenge um mehr als 10 % abwich (BodyConstraints) */
    public var lengths: Int
    /** Gelenkwinkel und Kopfdrehungen, die begrenzt wurden */
    public var angles: Int
    /** Gelenke, deren Messung als Sprung verworfen wurde */
    public var jumps: Int
    /** Arme oder Beine, deren Seiten zurueckgetauscht wurden */
    public var swaps: Int
    /** Knochen, die der Posen-Prior um mehr als 10 Grad gedreht hat */
    public var prior: Int
    /** Fingergelenke, deren Winkel begrenzt wurde (HandRules) */
    public var fingers: Int
    /** Haende, die aus Rumpf, Kopf oder der anderen Hand geschoben wurden (HandRules) */
    public var handsPushed: Int

    public init(pushed: Int = 0, knees: Int = 0, lengths: Int = 0, angles: Int = 0, jumps: Int = 0, swaps: Int = 0,
                prior: Int = 0, fingers: Int = 0, handsPushed: Int = 0) {
        self.pushed = pushed
        self.knees = knees
        self.lengths = lengths
        self.angles = angles
        self.jumps = jumps
        self.swaps = swaps
        self.prior = prior
        self.fingers = fingers
        self.handsPushed = handsPushed
    }
}

@inline(__always) private func pt(_ P: [Vec3?], _ i: Int) -> Vec3? {
    i < P.count ? P[i] : nil
}

/** Verschiebt Punkt i und seine Kinder um d. */
private func move(_ P: inout [Vec3?], _ i: Int, _ children: [Int], _ d: Vec3) {
    P[i] = VecMath.add(P[i]!, d)
    for c in children where c < P.count { if let q = P[c] { P[c] = VecMath.add(q, d) } }
}

/** Wendet die Grenzen an. Gibt eine neue Liste zurueck; die Eingabe bleibt unveraendert. */
public func limitBody(_ points: [Vec3?]?) -> [Vec3?]? {
    var report = LimitReport()
    return limitBody(points, report: &report)
}

/** Wie limitBody(_:), zaehlt die Eingriffe zusaetzlich in report hoch. */
public func limitBody(_ points: [Vec3?]?, report: inout LimitReport) -> [Vec3?]? {
    guard var P = points else { return nil }
    guard let R = torsoBasis(P) else { return P }
    let lSh = P[BodyJoint.lSh]!, rSh = P[BodyJoint.rSh]!
    let lHip = P[BodyJoint.lHip]!, rHip = P[BodyJoint.rHip]!
    let width = VecMath.norm(VecMath.sub(lSh, rSh))
    let bottom = VecMath.scale(VecMath.add(lHip, rHip), 0.5)
    let top = VecMath.scale(VecMath.add(lSh, rSh), 0.5)
    let height = VecMath.dot(VecMath.sub(top, bottom), Vec3(R[1], R[4], R[7]))

    for (joint, children) in limitArms {
        guard let p = pt(P, joint) else { continue }
        if let d = pushOutOfTorso(R, bottom, height, width, p, margin: limitMargin) ?? pushOutOfHead(P, p, margin: limitMargin) {
            move(&P, joint, children, d)
            report.pushed += 1
        }
    }

    let left = Vec3(R[0], R[3], R[6])
    for leg in limitLegs {
        guard let H = pt(P, leg.hip), let K = pt(P, leg.knee), let A = pt(P, leg.ankle) else { continue }
        if let A2 = limitKnee(H, K, A, left: left) {
            move(&P, leg.ankle, leg.children, VecMath.sub(A2, A))
            report.knees += 1
        }
    }
    return P
}

/** Rumpf und Kopf einer Pose, fuer Punkte, die nicht hinein sollen (Haende, HandRules). */
struct BodyShape {
    let P: [Vec3?]
    let torso: (R: Mat3, bottom: Vec3, height: Double, width: Double)?

    init(_ P: [Vec3?]) {
        self.P = P
        if let R = torsoBasis(P) {
            let lSh = P[BodyJoint.lSh]!, rSh = P[BodyJoint.rSh]!
            let lHip = P[BodyJoint.lHip]!, rHip = P[BodyJoint.rHip]!
            let bottom = VecMath.scale(VecMath.add(lHip, rHip), 0.5)
            let top = VecMath.scale(VecMath.add(lSh, rSh), 0.5)
            torso = (R, bottom, VecMath.dot(VecMath.sub(top, bottom), Vec3(R[1], R[4], R[7])), VecMath.norm(VecMath.sub(lSh, rSh)))
        } else {
            torso = nil
        }
    }

    /** Verschiebung, die p (mit Abstand margin) aus Rumpf oder Kopf holt, oder nil. */
    func push(_ p: Vec3, margin: Double) -> Vec3? {
        if let t = torso, let d = pushOutOfTorso(t.R, t.bottom, t.height, t.width, p, margin: margin) { return d }
        return pushOutOfHead(P, p, margin: margin)
    }
}

/** Verschiebung, die p aus dem Rumpf holt, oder nil. */
private func pushOutOfTorso(_ R: Mat3, _ bottom: Vec3, _ height: Double, _ width: Double, _ p: Vec3, margin: Double) -> Vec3? {
    let local = VecMath.mulMtV(R, VecMath.sub(p, bottom)) // x links, y oben, z vorne
    if local.y < -0.05 || local.y > height { return nil }
    let a = torsoHalfWidth * width + margin
    let b = torsoHalfDepth * width + margin
    let r = hypot(local.x / a, local.z / b)
    if r >= 1 { return nil }
    // Mitten im Rumpf (Richtung unklar): nach vorne.
    let (x, z) = r < 1e-6 ? (0.0, b) : (local.x / r, local.z / r)
    return VecMath.mulMV(R, Vec3(x - local.x, 0, z - local.z))
}

/** Verschiebung, die p aus dem Kopf holt, oder nil. */
private func pushOutOfHead(_ P: [Vec3?], _ p: Vec3, margin: Double) -> Vec3? {
    guard let lEar = pt(P, BodyJoint.lEar), let rEar = pt(P, BodyJoint.rEar) else { return nil }
    let c = VecMath.scale(VecMath.add(lEar, rEar), 0.5)
    let radius = headRadius * VecMath.norm(VecMath.sub(lEar, rEar)) + headExtra + margin
    let v = VecMath.sub(p, c)
    let n = VecMath.norm(v)
    if n >= radius { return nil }
    let dir = n < 1e-6 ? Vec3(0, 0, 1) : VecMath.scale(v, 1 / n)
    return VecMath.scale(dir, radius - n)
}

/**
 * Neuer Knoechel, wenn das Knie nach vorne durchknickt, sonst nil. left: Links-Achse des Rumpfs,
 * ungefaehr die Scharnierachse beider Knie. Beugen dreht den Unterschenkel positiv um diese Achse.
 */
public func limitKnee(_ H: Vec3, _ K: Vec3, _ A: Vec3, left: Vec3) -> Vec3? {
    let t = VecMath.sub(K, H), s = VecMath.sub(A, K)
    let tl = VecMath.norm(t), sl = VecMath.norm(s)
    if tl < 1e-6 || sl < 1e-6 { return nil }
    let tu = VecMath.scale(t, 1 / tl)
    let perp = VecMath.sub(s, VecMath.scale(tu, VecMath.dot(s, tu)))
    let angle = atan2(VecMath.norm(perp), VecMath.dot(s, tu))
    if angle <= kneeHyperextension { return nil }
    let axis = VecMath.cross(tu, VecMath.scale(s, 1 / sl))
    // Nur wenn die Beugung klar in die falsche Richtung geht (bei stark gedrehtem Bein ist die Achse unsicher).
    if VecMath.dot(axis, left) / VecMath.norm(axis) > -0.5 { return nil }
    let pu = VecMath.scale(perp, 1 / VecMath.norm(perp))
    let dir = VecMath.add(VecMath.scale(tu, cos(kneeHyperextension)), VecMath.scale(pu, sin(kneeHyperextension)))
    return VecMath.add(K, VecMath.scale(dir, sl))
}
