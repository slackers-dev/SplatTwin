import Foundation

// Koerperregeln, die ueber BodyLimits (Rumpf, Kopf, Knie) hinausgehen (Entscheidung 0014):
//
// Auf der Messung, vor dem Filter (MeasurementGate):
// - Vertauschte Glieder: Liegt der linke Arm (oder das linke Bein) dort, wo eben noch der rechte war, und
//   umgekehrt, hat die Erkennung die Seiten vertauscht (MediaPipe bei Seitenansicht). Dann zurueck tauschen.
// - Sprungsperre: Ein Gelenk kann sich nicht schneller bewegen als eine Hand (etwa 8 m/s). Springt es
//   weiter, gilt die Messung als Fehler und faellt fuer dieses Bild weg; der Filter sagt voraus. Die Sperre
//   waechst mit der Zeit seit der letzten guten Messung, eine echte schnelle Bewegung kommt also nach
//   wenigen Bildern durch.
//
// Auf dem Skelett, nach der Glaettung (constrainBody):
// - Knochenlaengen: Oberarm, Unterarm, Oberschenkel, Unterschenkel und Hals behalten ihre Laenge, nur
//   ihre Richtung kommt aus der Messung. Die Laengen kommen aus dem Avatar (rig.json des Laufs), im
//   Massstab der Messung (Verhaeltnis der Rumpfhoehen); ohne Avatar aus der Person selbst (Median der
//   letzten Bilder, siehe BodyProportions).
// - Gelenkwinkel: Ellbogen und Knie beugen sich nicht weiter, als sie koennen; Oberschenkel und Oberarm
//   bleiben in ihrem Bewegungsbereich (nicht weit hinter den Koerper, nicht quer ueber die Mitte nach
//   hinten); der Hals kippt nicht beliebig weit.
// - Kopf (Gesichtsmodell): Drehen, Nicken und Neigen begrenzt (limitFace).
//
// Alle Punkte relativ zur Huefte, Achsen des Avatars; Rumpfachsen wie torsoBasis (x links der Person,
// y oben, z vorne).

// MARK: - Knochen

/** Knochen mit fester Laenge, in der Reihenfolge, in der sie angepasst werden (von innen nach aussen). */
public enum Bone: String, CaseIterable, Codable, Sendable {
    case neck
    case lUpperArm, rUpperArm, lForearm, rForearm
    case lThigh, rThigh, lShin, rShin

    /** Gelenk am Rumpf und Gelenk am Ende; der Hals geht von der Schultermitte zur Ohrmitte. */
    var joints: (parent: Int, child: Int) {
        switch self {
        case .neck: return (-1, -1)
        case .lUpperArm: return (BodyJoint.lSh, BodyJoint.lEl)
        case .rUpperArm: return (BodyJoint.rSh, BodyJoint.rEl)
        case .lForearm: return (BodyJoint.lEl, BodyJoint.lWr)
        case .rForearm: return (BodyJoint.rEl, BodyJoint.rWr)
        case .lThigh: return (BodyJoint.lHip, BodyJoint.lKn)
        case .rThigh: return (BodyJoint.rHip, BodyJoint.rKn)
        case .lShin: return (BodyJoint.lKn, BodyJoint.lAn)
        case .rShin: return (BodyJoint.rKn, BodyJoint.rAn)
        }
    }

    /** Punkte, die mit dem Ende mitwandern */
    var carried: [Int] {
        switch self {
        case .neck: return Array(0...10)
        case .lUpperArm: return [BodyJoint.lWr, 17, 19, 21]
        case .rUpperArm: return [BodyJoint.rWr, 18, 20, 22]
        case .lForearm: return [17, 19, 21]
        case .rForearm: return [18, 20, 22]
        case .lThigh: return [BodyJoint.lAn, 29, 31]
        case .rThigh: return [BodyJoint.rAn, 30, 32]
        case .lShin: return [29, 31]
        case .rShin: return [30, 32]
        }
    }

    /** Der gleiche Knochen auf der anderen Seite (Laengen werden gemittelt) */
    var mirror: Bone {
        switch self {
        case .neck: return .neck
        case .lUpperArm: return .rUpperArm
        case .rUpperArm: return .lUpperArm
        case .lForearm: return .rForearm
        case .rForearm: return .lForearm
        case .lThigh: return .rThigh
        case .rThigh: return .lThigh
        case .lShin: return .rShin
        case .rShin: return .lShin
        }
    }

    /** Anfang und Ende in einer Punktliste (MediaPipe-Reihenfolge) */
    func ends(_ P: [Vec3?]) -> (Vec3, Vec3)? {
        if self == .neck {
            guard let ls = at(P, BodyJoint.lSh), let rs = at(P, BodyJoint.rSh),
                  let le = at(P, BodyJoint.lEar), let re = at(P, BodyJoint.rEar) else { return nil }
            return ((ls + rs) * 0.5, (le + re) * 0.5)
        }
        let j = joints
        guard let a = at(P, j.parent), let b = at(P, j.child) else { return nil }
        return (a, b)
    }
}

@inline(__always) private func at(_ P: [Vec3?], _ i: Int) -> Vec3? {
    i >= 0 && i < P.count ? P[i] : nil
}

/** Rumpfhoehe: Mitte der Huefte bis Mitte der Schultern (Bezug fuer den Massstab) */
func torsoHeight(_ P: [Vec3?]) -> Double? {
    guard let ls = at(P, BodyJoint.lSh), let rs = at(P, BodyJoint.rSh),
          let lh = at(P, BodyJoint.lHip), let rh = at(P, BodyJoint.rHip) else { return nil }
    return ((ls + rs) * 0.5 - (lh + rh) * 0.5).norm
}

// MARK: - Proportionen

/**
 * Knochenlaengen fuer constrainBody. Mit Avatar (rig.json): dessen Laengen als Anteil seiner Rumpfhoehe,
 * mal die gemessene Rumpfhoehe der Person (so passen die Glieder zum Avatar, der Massstab zur Messung).
 * Ohne Avatar: Median der gemessenen Laengen der letzten `window` Bilder. Die Rumpfhoehe ist immer der
 * Median der Messung.
 */
public final class BodyProportions {
    /** Laenge je Knochen als Anteil der Rumpfhoehe, aus dem Avatar; nil = aus der Messung lernen */
    public private(set) var model: [Bone: Double]?
    /** Mindestens so viele Messungen, bevor eine gelernte Laenge gilt */
    static let minSamples = 15
    static let window = 150

    private var samples: [Bone: [Double]] = [:]
    private var torso: [Double] = []

    public init(model: [Bone: Double]? = nil) {
        self.model = model
    }

    public func setModel(_ model: [Bone: Double]?) {
        self.model = model
    }

    public func reset() {
        samples = [:]
        torso = []
    }

    /**
     * Anteile aus den Gelenken eines Avatars (rig.json, Namen wie in contracts/run-rig.schema.json).
     * Links und rechts gemittelt. nil, wenn Rumpf oder ein Glied fehlt.
     */
    public static func ratios(rig joints: [String: [Double]]) -> [Bone: Double]? {
        let names: [Int: String] = [
            BodyJoint.lEar: "lEar", BodyJoint.rEar: "rEar",
            BodyJoint.lSh: "lSh", BodyJoint.rSh: "rSh", BodyJoint.lEl: "lEl", BodyJoint.rEl: "rEl",
            BodyJoint.lWr: "lWr", BodyJoint.rWr: "rWr", BodyJoint.lHip: "lHip", BodyJoint.rHip: "rHip",
            BodyJoint.lKn: "lKn", BodyJoint.rKn: "rKn", BodyJoint.lAn: "lAn", BodyJoint.rAn: "rAn",
        ]
        var P = [Vec3?](repeating: nil, count: PoseIndex.count)
        for (i, name) in names {
            if let v = joints[name], v.count == 3 { P[i] = Vec3(v[0], v[1], v[2]) }
        }
        guard let torso = torsoHeight(P), torso > 0.1 else { return nil }
        var out: [Bone: Double] = [:]
        for bone in Bone.allCases {
            let lengths = [bone, bone.mirror].compactMap { $0.ends(P).map { ($0.1 - $0.0).norm } }
            guard !lengths.isEmpty else { return nil }
            out[bone] = lengths.reduce(0, +) / Double(lengths.count) / torso
        }
        return out
    }

    /** Nimmt die Laengen eines Bildes auf (nur Knochen, deren Enden beide da sind). */
    public func observe(_ P: [Vec3?]) {
        if let t = torsoHeight(P) { Self.push(&torso, t) }
        guard model == nil else { return }
        for bone in Bone.allCases {
            if let (a, b) = bone.ends(P) { Self.push(&samples[bone, default: []], (b - a).norm) }
        }
    }

    /** Laenge eines Knochens in m, oder nil, solange noch zu wenig gemessen ist. */
    public func length(_ bone: Bone) -> Double? {
        if let model {
            guard torso.count >= Self.minSamples, let r = model[bone] else { return nil }
            return r * VecMath.median(torso)
        }
        // Links und rechts gemeinsam: ein Glied, das oft verdeckt ist, bekommt die Laenge der anderen Seite
        let both = (samples[bone] ?? []) + (bone.mirror == bone ? [] : samples[bone.mirror] ?? [])
        guard both.count >= Self.minSamples else { return nil }
        return VecMath.median(both)
    }

    private static func push(_ list: inout [Double], _ v: Double) {
        guard v.isFinite, v > 0.01 else { return }
        list.append(v)
        if list.count > window { list.removeFirst(list.count - window) }
    }
}

// MARK: - Skelett

/** Gelenkwinkel (Grad), durch Ausprobieren und Anatomie-Tabellen gewaehlt, eher grosszuegig */
enum JointRange {
    /** Ellbogen: so weit beugt er hoechstens (Winkel zwischen Oberarm- und Unterarmrichtung) */
    static let elbowFlexion = 150.0
    /** Knie: so weit beugt es hoechstens */
    static let kneeFlexion = 155.0
    /** Oberschenkel nach hinten (Streckung der Huefte) */
    static let hipExtension = 35.0
    /** Oberschenkel quer ueber die Mitte (Adduktion) */
    static let hipAdduction = 35.0
    /** Oberarm nach hinten (Streckung der Schulter) */
    static let shoulderExtension = 60.0
    /** Hals: so weit kippt der Kopf gegenueber dem Rumpf */
    static let neckTilt = 50.0
}

/** Wendet Knochenlaengen und Gelenkwinkel an. Gibt eine neue Liste zurueck. */
public func constrainBody(_ points: [Vec3?]?, proportions: BodyProportions, report: inout LimitReport) -> [Vec3?]? {
    guard var P = points else { return nil }
    guard let R = torsoBasis(P) else { return P }
    let left = Vec3(R[0], R[3], R[6]), up = Vec3(R[1], R[4], R[7]), forward = Vec3(R[2], R[5], R[8])

    // 1) Hals: Richtung begrenzen, dann Laenge
    if let (a, b) = Bone.neck.ends(P) {
        var d = b - a
        if let limited = limitCone(d, axis: up, maxDegrees: JointRange.neckTilt) {
            d = limited
            report.angles += 1
        }
        if let L = proportions.length(.neck), d.norm > 1e-6 { d = d * (L / d.norm) }
        let shift = (a + d) - b
        if shift.norm > 1e-9 { for i in Bone.neck.carried { if let p = at(P, i) { P[i] = p + shift } } }
    }

    // 2) Oberarme und Oberschenkel: Bewegungsbereich am Rumpf, dann Laenge
    for (bone, side) in [(Bone.lUpperArm, 1.0), (.rUpperArm, -1.0), (.lThigh, 1.0), (.rThigh, -1.0)] {
        guard let (a, b) = bone.ends(P) else { continue }
        var d = b - a
        let isLeg = bone == .lThigh || bone == .rThigh
        if let limited = isLeg
            ? limitHip(d, left: left * side, up: up, forward: forward)
            : limitShoulder(d, left: left * side, up: up, forward: forward) {
            d = limited
            report.angles += 1
        }
        setBone(&P, bone, from: a, direction: d, proportions: proportions, report: &report)
    }

    // 3) Unterarme und Unterschenkel: Beugung begrenzen, dann Laenge
    for (bone, upper, maxFlex) in [(Bone.lForearm, Bone.lUpperArm, JointRange.elbowFlexion),
                                   (.rForearm, .rUpperArm, JointRange.elbowFlexion),
                                   (.lShin, .lThigh, JointRange.kneeFlexion),
                                   (.rShin, .rThigh, JointRange.kneeFlexion)] {
        guard let (a, b) = bone.ends(P) else { continue }
        var d = b - a
        if let (ua, ub) = upper.ends(P), let limited = limitCone(d, axis: ub - ua, maxDegrees: maxFlex) {
            d = limited
            report.angles += 1
        }
        setBone(&P, bone, from: a, direction: d, proportions: proportions, report: &report)
    }
    return P
}

/** Setzt das Ende eines Knochens auf a + Richtung * Laenge und nimmt die mitwandernden Punkte mit. */
private func setBone(_ P: inout [Vec3?], _ bone: Bone, from a: Vec3, direction d: Vec3,
                     proportions: BodyProportions, report: inout LimitReport) {
    let n = d.norm
    guard n > 1e-6 else { return }
    let child = bone.joints.child
    guard let old = at(P, child) else { return }
    var length = n
    if let L = proportions.length(bone) {
        if abs(n - L) > 0.1 * L { report.lengths += 1 }
        length = L
    }
    let shift = (a + d * (length / n)) - old
    guard shift.norm > 1e-9 else { return }
    P[child] = old + shift
    for i in bone.carried { if let p = at(P, i) { P[i] = p + shift } }
}

/**
 * Dreht d in Richtung axis, bis der Winkel zwischen beiden hoechstens maxDegrees betraegt (Laenge
 * bleibt). nil, wenn d schon im Kegel liegt.
 */
func limitCone(_ d: Vec3, axis: Vec3, maxDegrees: Double) -> Vec3? {
    let n = d.norm, an = axis.norm
    guard n > 1e-6, an > 1e-6 else { return nil }
    let u = axis * (1 / an)
    let along = d.dot(u)
    let perp = d - u * along
    let pn = perp.norm
    let angle = atan2(pn, along)
    let maxA = maxDegrees * Double.pi / 180
    guard angle > maxA else { return nil }
    // Genau entgegen der Achse: Richtung unklar, nichts tun
    guard pn > 1e-9 else { return nil }
    return (u * cos(maxA) + perp * (sin(maxA) / pn)) * n
}

/**
 * Oberschenkel: nicht weiter als hipExtension hinter die Senkrechte, nicht weiter als hipAdduction quer
 * ueber die Mitte. outward: Richtung nach aussen (links fuer das linke Bein). nil = nichts zu tun.
 */
func limitHip(_ d: Vec3, left outward: Vec3, up: Vec3, forward: Vec3) -> Vec3? {
    var x = d.dot(outward), y = d.dot(up), z = d.dot(forward)
    let n = d.norm
    guard n > 1e-6 else { return nil }
    var changed = false
    let down = -y
    if down > 0 {
        let maxBack = tan(JointRange.hipExtension * Double.pi / 180) * down
        if z < -maxBack { z = -maxBack; changed = true }
        let maxIn = tan(JointRange.hipAdduction * Double.pi / 180) * down
        if x < -maxIn { x = -maxIn; changed = true }
    } else if z < 0 {
        // Oberschenkel ueber der Waagrechten geht nur nach vorne (Beugung) oder zur Seite
        y = 0
        changed = true
    }
    guard changed else { return nil }
    let v = outward * x + up * y + forward * z
    return v.norm > 1e-6 ? v * (n / v.norm) : nil
}

/** Oberarm: nicht weiter als shoulderExtension hinter die Senkrechte nach unten, nicht hinter dem Ruecken
 *  quer ueber die Mitte. nil = nichts zu tun. */
func limitShoulder(_ d: Vec3, left outward: Vec3, up: Vec3, forward: Vec3) -> Vec3? {
    var x = d.dot(outward)
    let y = d.dot(up)
    var z = d.dot(forward)
    let n = d.norm
    guard n > 1e-6 else { return nil }
    var changed = false
    let down = -y
    if down > 0 {
        let maxBack = tan(JointRange.shoulderExtension * Double.pi / 180) * down
        if z < -maxBack { z = -maxBack; changed = true }
    }
    // Hinter dem Koerper quer zur anderen Seite: geht nicht weit
    if z < 0, x < 0 {
        x = 0
        changed = true
    }
    guard changed else { return nil }
    let v = outward * x + up * y + forward * z
    return v.norm > 1e-6 ? v * (n / v.norm) : nil
}

// MARK: - Kopf

/** Grenzen fuer den Kopf (Grad): Drehen, Nicken, Neigen */
enum HeadRange {
    static let yaw = 80.0
    static let pitch = 55.0
    static let roll = 45.0
}

/**
 * Begrenzt die Kopfdrehung des Gesichtsmodells. q in Avatar-Achsen (x links der Person, y oben, z zum
 * Betrachter), zerlegt als Drehen (um y), Nicken (um x), Neigen (um z): R = Ry * Rx * Rz.
 */
public func limitFace(_ face: FacePose?, report: inout LimitReport) -> FacePose? {
    guard var f = face, f.q.count == 4 else { return face }
    let x = f.q[0], y = f.q[1], z = f.q[2], w = f.q[3]
    // Drehmatrix aus dem Quaternion (nur die benoetigten Eintraege)
    let r02 = 2 * (x * z + w * y), r22 = 1 - 2 * (x * x + y * y)
    let r12 = 2 * (y * z - w * x)
    let r10 = 2 * (x * y + w * z), r11 = 1 - 2 * (x * x + z * z)
    let yaw = atan2(r02, r22), pitch = asin(max(-1, min(1, -r12))), roll = atan2(r10, r11)
    func clamp(_ a: Double, _ deg: Double) -> Double { max(-deg * Double.pi / 180, min(deg * Double.pi / 180, a)) }
    let cy = clamp(yaw, HeadRange.yaw), cp = clamp(pitch, HeadRange.pitch), cr = clamp(roll, HeadRange.roll)
    guard cy != yaw || cp != pitch || cr != roll else { return face }
    report.angles += 1
    // q = qy * qx * qz
    func mul(_ a: [Double], _ b: [Double]) -> [Double] {
        [a[3] * b[0] + a[0] * b[3] + a[1] * b[2] - a[2] * b[1],
         a[3] * b[1] - a[0] * b[2] + a[1] * b[3] + a[2] * b[0],
         a[3] * b[2] + a[0] * b[1] - a[1] * b[0] + a[2] * b[3],
         a[3] * b[3] - a[0] * b[0] - a[1] * b[1] - a[2] * b[2]]
    }
    let qy = [0, sin(cy / 2), 0, cos(cy / 2)], qx = [sin(cp / 2), 0, 0, cos(cp / 2)], qz = [0, 0, sin(cr / 2), cos(cr / 2)]
    f.q = mul(mul(qy, qx), qz)
    return f
}

// MARK: - Messung

/**
 * Sprungsperre und vertauschte Glieder auf der Messung (vor dem Filter, nur mit einer Kamera; bei zwei
 * Kameras verwirft der EKF unpassende Messungen selbst). Zeit in Sekunden.
 */
public final class MeasurementGate {
    /** Hoechste Geschwindigkeit je Gelenk in m/s (relativ zur Huefte) */
    static func maxSpeed(_ i: Int) -> Double {
        switch i {
        case 15, 16, 17...22: return 8 // Haende
        case 13, 14: return 5 // Ellbogen
        case 27...32: return 6 // Fuesse
        case 25, 26: return 4 // Knie
        default: return 3 // Kopf und Rumpf
        }
    }

    /** Zuschlag fuer Messrauschen (m) */
    static let margin = 0.08
    /** Nach so langer Sperre gilt die Messung wieder (neu einrasten, z.B. nach Verdeckung) */
    static let resyncSeconds = 0.4
    /** Aelter darf die letzte Messung fuer den Seitentest nicht sein */
    static let swapSeconds = 0.3

    static let armPairs = [(13, 14), (15, 16), (17, 18), (19, 20), (21, 22)]
    static let legPairs = [(25, 26), (27, 28), (29, 30), (31, 32)]

    private var last = [Vec3?](repeating: nil, count: PoseIndex.count)
    private var lastTime = [Double](repeating: -.infinity, count: PoseIndex.count)

    public init() {}

    public func reset() {
        last = [Vec3?](repeating: nil, count: PoseIndex.count)
        lastTime = [Double](repeating: -.infinity, count: PoseIndex.count)
    }

    /** Prueft eine Messung. pts und vis werden angepasst (verworfene Gelenke: nil, visibility 0). */
    public func step(_ pts: inout [Vec3?], _ vis: inout [Double], time: Double, report: inout LimitReport) {
        guard pts.count >= PoseIndex.count else { return }
        for pairs in [Self.armPairs, Self.legPairs] where shouldSwap(pts, pairs, time: time) {
            for (l, r) in pairs {
                pts.swapAt(l, r)
                if vis.count > max(l, r) { vis.swapAt(l, r) }
            }
            report.swaps += 1
        }
        for i in 0..<PoseIndex.count {
            guard let p = pts[i] else { continue }
            if let q = last[i] {
                let elapsed = time - lastTime[i]
                if elapsed < Self.resyncSeconds, (p - q).norm > Self.maxSpeed(i) * max(elapsed, 0) + Self.margin {
                    pts[i] = nil
                    if i < vis.count { vis[i] = 0 }
                    report.jumps += 1
                    continue
                }
            }
            last[i] = p
            lastTime[i] = time
        }
    }

    /** Passt die Messung gekreuzt (links auf rechts) deutlich besser zur letzten als gerade? */
    private func shouldSwap(_ pts: [Vec3?], _ pairs: [(Int, Int)], time: Double) -> Bool {
        var straight = 0.0, crossed = 0.0, n = 0
        for (l, r) in pairs {
            guard let pl = pts[l], let pr = pts[r], let ql = last[l], let qr = last[r],
                  time - lastTime[l] < Self.swapSeconds, time - lastTime[r] < Self.swapSeconds else { continue }
            straight += (pl - ql).norm + (pr - qr).norm
            crossed += (pl - qr).norm + (pr - ql).norm
            n += 1
        }
        // Mindestens zwei Paare (z.B. Knie und Knoechel), deutlich besser und ein echter Sprung
        return n >= 2 && crossed < 0.5 * straight && straight > 0.15 * Double(n)
    }
}
