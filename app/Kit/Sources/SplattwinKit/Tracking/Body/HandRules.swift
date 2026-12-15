import Foundation

// Regeln fuer die Haende, wie BodyConstraints und BodyLimits fuer den Koerper: was eine Hand nicht kann,
// kommt auch nicht im Avatar an.
//
// 1. Tiefe der Finger: Apple Vision liefert die Hand nur in 2D (z = 0, siehe VisionMapping.hand). Ein Finger,
//    der sich zur Kamera hin oder von ihr weg beugt, wird dort nur kuerzer, und der Avatar streckt ihn trotzdem.
//    Jedes Fingerglied hat aber eine feste Laenge (gelernt: die laengste, die es zuletzt hatte). Was ihm im Bild
//    fehlt, zeigt aus der Bildebene heraus, und zwar zur Handflaeche hin: nach hinten kann ein Finger kaum.
//    Die Seite der Handflaeche folgt aus dem Drehsinn Handgelenk, Zeigefinger, kleiner Finger und der
//    Koerperseite. Steht die Handflaeche fast seitlich zur Kamera, ist sie unsicher: dann keine Tiefe.
// 2. Fingergelenke: Grundgelenk beugt hoechstens 90 Grad, Mittelgelenk 110, Endgelenk 80; nach hinten nur
//    wenig; seitlich spreizen nur am Grundgelenk (etwa 20 Grad). Daumen: Grund- und Endgelenk beugen
//    hoechstens 80 Grad. Gilt auch fuer echte 3D-Haende.
// 3. Nur sichere Haende: Ist die Seite der Handflaeche unsicher (Hand fast seitlich zur Kamera, 2D), gibt es
//    keine Finger, und die Buehne zeigt die neutrale Hand (folgt dem Unterarm, Finger locker gekruemmt,
//    retarget.ts). Mit Hysterese, damit es nicht flackert: an nach 3 sicheren Bildern, aus nach 5 unsicheren.
// 4. Durchdringen: Die ganze Hand (alle 21 Punkte, am Handgelenk der Pose angesetzt) bleibt aus Rumpf und
//    Kopf (BodyShape), und die Haende nicht ineinander. Sonst wird das Handgelenk verschoben, wie es
//    BodyLimits fuer das Handgelenk allein schon tut.
//
// Punkte in Avatar-Achsen (x links der Person im Bild rechts, y oben, z zur Kamera), Meter; Koerper relativ
// zur Huefte, Haende relativ zu sich selbst (das Retargeting nimmt von ihnen nur die Richtungen).

/** Grenzen eines Fingergelenks (rad): Beugen zur Handflaeche hin positiv, seitlich in beide Richtungen. */
struct FingerJointLimit {
    let flexMin: Double
    let flexMax: Double
    let side: Double
}

private let deg = Double.pi / 180
/** Grund-, Mittel- und Endgelenk der vier langen Finger */
let fingerJointLimits = [
    FingerJointLimit(flexMin: -15 * deg, flexMax: 90 * deg, side: 20 * deg),
    FingerJointLimit(flexMin: -5 * deg, flexMax: 110 * deg, side: 8 * deg),
    FingerJointLimit(flexMin: -5 * deg, flexMax: 80 * deg, side: 8 * deg),
]
/** Daumen: Grund- und Endgelenk, nur der Betrag der Beugung (die Achse des Daumens ist schraeg) */
let thumbBendMax = 80 * deg
/** Die vier langen Finger: Grundgelenk, Mittelgelenk, Endgelenk, Spitze (MediaPipe-Hand) */
let longFingers = [[5, 6, 7, 8], [9, 10, 11, 12], [13, 14, 15, 16], [17, 18, 19, 20]]
let thumb = [1, 2, 3, 4]

/** Abstand der Finger zu Rumpf und Kopf (Dicke eines Fingers) */
private let handMargin = 0.01 // m
/** So nah duerfen sich die Haende kommen (Finger an Finger) */
private let handGap = 0.015 // m
/** Handflaeche gilt als sicher von vorne oder hinten gesehen ab diesem Anteil (Flaeche des Dreiecks) */
private let palmFacing = 0.35
/** Sichere bzw. unsichere Bilder in Folge, bis die Finger an- bzw. ausgehen */
private let trustOn = 3
private let trustOff = 5
/** So viele Bilder lang wird die Laenge eines Glieds gemerkt */
private let lengthWindow = 120

/** Elternpunkt jedes Handpunkts (Glied = Elternpunkt -> Punkt) */
let handParent = [0, 0, 1, 2, 3, 0, 5, 6, 7, 0, 9, 10, 11, 0, 13, 14, 15, 0, 17, 18, 19]

@inline(__always) private func unit(_ v: Vec3) -> Vec3? {
    let n = v.norm
    return n > 1e-9 ? v * (1 / n) : nil
}

/** Seite der Handflaeche (Einheitsvektor zur Innenseite) aus Handgelenk, Zeigefinger- und Kleinfinger-Knoechel. */
func palmSide(_ H: [Vec3], side: HandSide) -> Vec3? {
    let n = (H[5] - H[0]).cross(H[17] - H[0])
    // Rechte Hand, Handflaeche zur Kamera (+z), Finger nach oben: Zeigefinger links im Bild (-x), kleiner
    // Finger rechts (+x), das Kreuzprodukt zeigt nach -z. Also: rechts -n, links +n.
    return unit(side == .right ? n * -1 : n)
}

/** Laengen der Glieder je Hand: die laengste der letzten Bilder (verkuerzt sind sie nur im Bild). */
final class HandProportions {
    private var samples: [[Double]] = Array(repeating: [], count: 21)

    func observe(_ H: [Vec3]) {
        for i in 1..<21 {
            samples[i].append((H[i] - H[handParent[i]]).norm)
            if samples[i].count > lengthWindow { samples[i].removeFirst() }
        }
    }

    /** 90. Perzentil: robust gegen einzelne zu lange Messungen */
    func length(_ i: Int) -> Double? {
        let s = samples[i]
        guard s.count >= 5 else { return nil }
        return s.sorted()[Int(Double(s.count - 1) * 0.9)]
    }

    func reset() { samples = Array(repeating: [], count: 21) }
}

/** Dreht Punkt i und alle Punkte danach in der Kette um das Gelenk j so, dass Glied j->i die Richtung dir hat. */
private func setDirection(_ H: inout [Vec3], chain: [Int], at k: Int, dir: Vec3) {
    let j = chain[k], i = chain[k + 1]
    let len = (H[i] - H[j]).norm
    let shift = H[j] + dir * len - H[i]
    for c in chain[(k + 1)...] { H[c] = H[c] + shift }
}

/** Haende: Tiefe aus der Laenge, Gelenkgrenzen, kein Durchdringen. Zustand: gelernte Laengen je Hand. */
public final class HandRules {
    private var proportions: [HandSide: HandProportions] = [.left: HandProportions(), .right: HandProportions()]
    /** Finger der Hand gelten als sicher (Hysterese), dazu sichere bzw. unsichere Bilder in Folge */
    private var trusted: [HandSide: Bool] = [.left: false, .right: false]
    private var streak: [HandSide: Int] = [.left: 0, .right: 0]

    public init() {}

    public func reset() {
        proportions.values.forEach { $0.reset() }
        trusted = [.left: false, .right: false]
        streak = [.left: 0, .right: 0]
    }

    /** Zaehlt sichere und unsichere Bilder; gibt zurueck, ob die Finger dieser Hand gezeigt werden. */
    private func trust(_ side: HandSide, sure: Bool) -> Bool {
        let s = streak[side]!
        streak[side] = sure ? max(s, 0) + 1 : min(s, 0) - 1
        if sure, streak[side]! >= trustOn { trusted[side] = true }
        if !sure, -streak[side]! >= trustOff { trusted[side] = false }
        return trusted[side]!
    }

    /** Wendet alle Regeln an: Finger der Haende, dazu die Handgelenke in body (verschoben, wenn die Hand stoert). */
    public func apply(body: inout [Vec3?]?, hands: inout HandPair<[Vec3]>, report: inout LimitReport) {
        for side in HandSide.allCases {
            guard let H = hands[side], H.count == 21 else {
                hands[side] = nil
                _ = trust(side, sure: false)
                continue
            }
            hands[side] = fingers(H, side: side, report: &report)
        }
        if body != nil { pushHands(&body!, hands: hands, report: &report) }
    }

    /** Tiefe (nur fuer 2D-Haende) und Gelenkgrenzen einer Hand; nil, wenn sie nicht sicher ist (neutrale Hand). */
    func fingers(_ input: [Vec3], side: HandSide, report: inout LimitReport) -> [Vec3]? {
        var H = input
        let flat = H.allSatisfy { abs($0.z) < 1e-9 }
        let props = proportions[side]!
        if flat { props.observe(H) }
        let palmar = palmSide(H, side: side)
        // Dreieck der Handflaeche im Verhaeltnis zum Quadrat ihrer Laenge: offen etwa 0.25, seitlich 0
        let palm = (H[9] - H[0]).norm
        let area = (H[5] - H[0]).cross(H[17] - H[0]).norm
        let facing = palm > 1e-6 && area / (palm * palm) > palmFacing * 0.25
        let sure = palmar != nil && (facing || !flat)
        guard trust(side, sure: sure), let palmar else { return nil }
        if flat && facing {
            let toward: Double = palmar.z >= 0 ? 1 : -1 // Handflaeche zur Kamera: Finger beugen zur Kamera
            for chain in longFingers + [thumb] {
                var prev = H[chain[0]]
                let original = chain.map { input[$0] }
                for k in 1..<chain.count {
                    let d = original[k] - original[k - 1]
                    let planar = hypot(d.x, d.y)
                    let len = props.length(chain[k]) ?? planar
                    let dz = (max(len * len - planar * planar, 0)).squareRoot() * toward
                    prev = prev + Vec3(d.x, d.y, dz)
                    H[chain[k]] = prev
                }
            }
        }
        report.fingers += limitJoints(&H, palmar: palmar)
        return H
    }

    /** Begrenzt die Gelenkwinkel, gibt die Zahl der begrenzten Gelenke zurueck. */
    func limitJoints(_ H: inout [Vec3], palmar: Vec3) -> Int {
        var count = 0
        for chain in longFingers {
            guard var f = unit(H[chain[0]] - H[0]) else { continue }
            guard var p = unit(palmar - f * palmar.dot(f)) else { continue }
            var l = f.cross(p)
            for k in 0..<3 {
                guard let b = unit(H[chain[k + 1]] - H[chain[k]]) else { break }
                let lim = fingerJointLimits[k]
                let flex = atan2(b.dot(p), b.dot(f))
                let lat = asin(max(-1, min(1, b.dot(l))))
                var dir = b
                if flex < lim.flexMin || flex > lim.flexMax || abs(lat) > lim.side {
                    // Die Fingergelenke sind (fast) Scharniere: ein Knick zur Seite oder nach hinten ist meist
                    // eine Beugung, die im Bild schraeg erscheint (Handflaeche schraeg zur Kamera, 2D). Darum
                    // nicht wegschneiden, sondern mit gleichem Gesamtwinkel zur Handflaeche hin umlegen.
                    let lat2 = min(max(lat, -lim.side), lim.side)
                    let bend = acos(max(-1, min(1, b.dot(f))))
                    let rest = acos(max(-1, min(1, cos(bend) / cos(lat2))))
                    let flex2 = min(flex >= lim.flexMin ? max(flex, rest) : rest, lim.flexMax)
                    dir = (f * cos(flex2) + p * sin(flex2)) * cos(lat2) + l * sin(lat2)
                    setDirection(&H, chain: chain, at: k, dir: dir)
                    count += 1
                }
                // Naechstes Gelenk: gleiche Scharnierachse l, Vorwaerts entlang des Glieds
                f = dir
                guard let l2 = unit(l - f * l.dot(f)) else { break }
                l = l2
                p = l.cross(f)
            }
        }
        // Daumen: Grund- und Endgelenk
        for k in 1..<3 {
            guard let a = unit(H[thumb[k]] - H[thumb[k - 1]]), let b = unit(H[thumb[k + 1]] - H[thumb[k]]) else { continue }
            let bend = acos(max(-1, min(1, a.dot(b))))
            guard bend > thumbBendMax, let ortho = unit(b - a * a.dot(b)) else { continue }
            setDirection(&H, chain: thumb, at: k, dir: a * cos(thumbBendMax) + ortho * sin(thumbBendMax))
            count += 1
        }
        return count
    }

    /** Haende am Handgelenk der Pose angesetzt: nicht in Rumpf und Kopf, nicht ineinander. */
    func pushHands(_ P: inout [Vec3?], hands: HandPair<[Vec3]>, report: inout LimitReport) {
        let wristIndex: [HandSide: Int] = [.left: BodyJoint.lWr, .right: BodyJoint.rWr]
        let shape = BodyShape(P)
        for side in HandSide.allCases {
            guard let H = hands[side], let wi = wristIndex[side], wi < P.count, var wrist = P[wi] else { continue }
            var moved = false
            for _ in 0..<2 { // tiefster Punkt zuerst, dann noch einmal pruefen
                let offset = wrist - H[0]
                var deepest: Vec3?
                for q in H.dropFirst() {
                    if let d = shape.push(q + offset, margin: handMargin), d.norm > (deepest?.norm ?? 0) { deepest = d }
                }
                guard let deepest else { break }
                wrist = wrist + deepest
                moved = true
            }
            if moved {
                moveWrist(&P, wi, to: wrist)
                report.handsPushed += 1
            }
        }
        // Haende ineinander: beide Handgelenke je um die Haelfte auseinander, bis der Abstand reicht
        guard let L = hands.left, let R = hands.right, BodyJoint.rWr < P.count else { return }
        var pushed = false
        for _ in 0..<6 {
            guard let wl = P[BodyJoint.lWr], let wr = P[BodyJoint.rWr] else { return }
            let pl = L.map { $0 - L[0] + wl }, pr = R.map { $0 - R[0] + wr }
            var best = (d: Double.infinity, a: Vec3.zero, b: Vec3.zero)
            for a in pl { for b in pr { let d = (a - b).norm; if d < best.d { best = (d, a, b) } } }
            guard best.d < handGap * 0.99 else { break }
            let centerL = pl.reduce(Vec3.zero, +) * (1 / 21.0), centerR = pr.reduce(Vec3.zero, +) * (1 / 21.0)
            // Entlang der Verbindung der Handmitten: so wachsen alle Abstaende, nicht nur der kleinste
            guard let dir = unit(centerL - centerR) ?? unit(best.a - best.b) else { break }
            let half = (handGap - best.d) / 2
            moveWrist(&P, BodyJoint.lWr, to: wl + dir * half)
            moveWrist(&P, BodyJoint.rWr, to: wr - dir * half)
            pushed = true
        }
        if pushed { report.handsPushed += 1 }
    }

    /** Handgelenk verschieben, die Punkte der Hand in der Pose (MediaPipe 17 bis 22) mit. */
    private func moveWrist(_ P: inout [Vec3?], _ wi: Int, to wrist: Vec3) {
        guard let old = P[wi] else { return }
        let d = wrist - old
        P[wi] = wrist
        for c in wi == BodyJoint.lWr ? [17, 19, 21] : [18, 20, 22] where c < P.count {
            if let q = P[c] { P[c] = q + d }
        }
    }
}

/** Zaehlt, was die Regeln verbieten (fuer Tests und den Pruefstand): Gelenke ausserhalb der Grenzen
 *  (mit Toleranz), Hand in Rumpf oder Kopf, Haende ineinander. */
public struct HandCheck: Equatable, Sendable {
    public var joints = 0
    public var inside = 0
    public var overlap = 0

    public init() {}

    public mutating func count(body P: [Vec3?]?, hands: HandPair<[Vec3]>) {
        let tolerance = 2 * deg
        for side in HandSide.allCases {
            guard let H = hands[side], H.count == 21, let palmar = palmSide(H, side: side) else { continue }
            // Dieselbe Pruefung wie limitJoints, mit Toleranz: wo es begrenzen wuerde, liegt ein Verstoss vor
            joints += HandCheck.violations(H, palmar: palmar, tolerance: tolerance)
        }
        guard let P else { return }
        let shape = BodyShape(P)
        let wrists: [HandSide: Int] = [.left: BodyJoint.lWr, .right: BodyJoint.rWr]
        var placed: [HandSide: [Vec3]] = [:]
        for side in HandSide.allCases {
            guard let H = hands[side], let wi = wrists[side], wi < P.count, let w = P[wi] else { continue }
            let pts = H.map { $0 - H[0] + w }
            placed[side] = pts
            if pts.dropFirst().contains(where: { shape.push($0, margin: 0) != nil }) { inside += 1 }
        }
        if let a = placed[.left], let b = placed[.right],
           a.contains(where: { p in b.contains { (p - $0).norm < handGap * 0.5 } }) { overlap += 1 }
    }

    static func violations(_ H: [Vec3], palmar: Vec3, tolerance: Double) -> Int {
        var count = 0
        for chain in longFingers {
            guard var f = unit(H[chain[0]] - H[0]), var p = unit(palmar - f * palmar.dot(f)) else { continue }
            var l = f.cross(p)
            for k in 0..<3 {
                guard let b = unit(H[chain[k + 1]] - H[chain[k]]) else { break }
                let lim = fingerJointLimits[k]
                let flex = atan2(b.dot(p), b.dot(f))
                let lat = asin(max(-1, min(1, b.dot(l))))
                if flex < lim.flexMin - tolerance || flex > lim.flexMax + tolerance || abs(lat) > lim.side + tolerance { count += 1 }
                f = b
                guard let l2 = unit(l - f * l.dot(f)) else { break }
                l = l2
                p = l.cross(f)
            }
        }
        for k in 1..<3 {
            guard let a = unit(H[thumb[k]] - H[thumb[k - 1]]), let b = unit(H[thumb[k + 1]] - H[thumb[k]]) else { continue }
            if acos(max(-1, min(1, a.dot(b)))) > thumbBendMax + tolerance { count += 1 }
        }
        return count
    }
}
