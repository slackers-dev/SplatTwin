import Foundation

// Port von pose-hold.ts aus dem Browser-Prototyp (Git-Tag browser-prototyp) (1:1, gleiche Zahlen bei gleichen Eingaben).
// Einfrieren statt Springen: Verliert die Erkennung ein Gelenk (aus dem Bild, verdeckt, zu unsicher),
// bleibt es an seiner letzten Stelle relativ zu seinem Elternglied und zum Rumpf. Dreht sich der
// Koerper, dreht das eingefrorene Glied mit; bewegt sich der Ellbogen, kommt die eingefrorene Hand mit.
// Erst nach `maxHoldS` ohne Messung gilt das Gelenk als verloren (nil), dann uebernimmt die
// Ruhehaltung des Avatars. Kommt es wieder, gilt sofort die Messung.

/** Indizes von MediaPipe Pose, die im Koerper-Code gebraucht werden (wie LM in core/landmarks.ts). */
public enum BodyJoint {
    public static let nose = 0, lEar = 7, rEar = 8
    public static let lSh = 11, rSh = 12, lEl = 13, rEl = 14, lWr = 15, rWr = 16
    public static let lHip = 23, rHip = 24, lKn = 25, rKn = 26, lAn = 27, rAn = 28, lToe = 31, rToe = 32
}

/** Seite einer Hand aus Sicht der Person, Rohwert wie bei MediaPipe ("Left", "Right"). */
public enum HandSide: String, CaseIterable, Codable, Sendable {
    case left = "Left"
    case right = "Right"
}

private let bodyPoseCount = 33
private let centerParent = -1

/** Elternglied je MediaPipe-Gelenk; centerParent = Mitte des Rumpfs. */
private let bodyParent: [Int] = {
    var p = [Int](repeating: centerParent, count: bodyPoseCount)
    // Arme und Haende
    p[BodyJoint.lEl] = BodyJoint.lSh
    p[BodyJoint.rEl] = BodyJoint.rSh
    p[BodyJoint.lWr] = BodyJoint.lEl
    p[BodyJoint.rWr] = BodyJoint.rEl
    for i in [17, 19, 21] { p[i] = BodyJoint.lWr }
    for i in [18, 20, 22] { p[i] = BodyJoint.rWr }
    // Beine und Fuesse
    p[BodyJoint.lKn] = BodyJoint.lHip
    p[BodyJoint.rKn] = BodyJoint.rHip
    p[BodyJoint.lAn] = BodyJoint.lKn
    p[BodyJoint.rAn] = BodyJoint.rKn
    p[29] = BodyJoint.lAn
    p[31] = BodyJoint.lAn
    p[30] = BodyJoint.rAn
    p[32] = BodyJoint.rAn
    return p
}()

private let torsoJoints = [BodyJoint.lSh, BodyJoint.rSh, BodyJoint.lHip, BodyJoint.rHip]

/** Reihenfolge: zuerst Rumpf und Kopf, dann die Glieder von innen nach aussen (stabil wie Array.sort in JS). */
private let bodyOrder: [Int] = {
    func depth(_ i: Int) -> Int { bodyParent[i] == centerParent ? 0 : 1 + depth(bodyParent[i]) }
    return (0..<bodyPoseCount).sorted { a, b in
        let da = depth(a), db = depth(b)
        return da != db ? da < db : a < b
    }
}()

/** Punkt i oder nil, auch wenn die Liste zu kurz ist (wie P[i] ?? null in JS). */
@inline(__always) private func at(_ P: [Vec3?], _ i: Int) -> Vec3? {
    i < P.count ? P[i] : nil
}

private func unit(_ v: Vec3) -> Vec3? {
    let n = VecMath.norm(v)
    return n < 1e-9 ? nil : VecMath.scale(v, 1 / n)
}

private func torsoCenter(_ P: [Vec3?]) -> Vec3? {
    let pts = torsoJoints.compactMap { at(P, $0) }
    if pts.isEmpty { return nil }
    return VecMath.scale(pts.reduce(Vec3(0, 0, 0)) { VecMath.add($0, $1) }, 1 / Double(pts.count))
}

/** Ausrichtung des Rumpfs als Drehmatrix (Spalten: links, oben, vorne), oder nil. */
public func torsoBasis(_ P: [Vec3?]) -> Mat3? {
    let ls = at(P, BodyJoint.lSh), rs = at(P, BodyJoint.rSh)
    let lh = at(P, BodyJoint.lHip), rh = at(P, BodyJoint.rHip)
    var left: Vec3?
    if let ls, let rs { left = VecMath.sub(ls, rs) } else if let lh, let rh { left = VecMath.sub(lh, rh) }
    var top: Vec3?
    if let ls, let rs { top = VecMath.scale(VecMath.add(ls, rs), 0.5) }
    var bottom: Vec3?
    if let lh, let rh { bottom = VecMath.scale(VecMath.add(lh, rh), 0.5) }
    guard let left, let top, let bottom, let x = unit(left) else { return nil }
    let f = VecMath.cross(x, VecMath.sub(top, bottom))
    if VecMath.norm(f) < 1e-6 { return nil }
    let z = unit(f)!
    let y = VecMath.cross(z, x)
    return Mat3([x.x, y.x, z.x, x.y, y.y, z.y, x.z, y.z, z.z])
}

public final class PoseHold {
    public let maxHoldS: Double
    /** Versatz zum Elternglied im Rumpf-Koordinatensystem, beim letzten Sehen. */
    private var offset = [Vec3?](repeating: nil, count: bodyPoseCount)
    private var lost = [Double](repeating: 0, count: bodyPoseCount)
    private var basis: Mat3?
    private var lastCenter: Vec3?
    private var hands: [HandSide: (pts: [Vec3], lost: Double)] = [:]

    public init(maxHoldS: Double = 4) {
        self.maxHoldS = maxHoldS
    }

    public func reset() {
        offset = [Vec3?](repeating: nil, count: bodyPoseCount)
        lost = [Double](repeating: 0, count: bodyPoseCount)
        basis = nil
        lastCenter = nil
        hands = [:]
    }

    /** Fuellt fehlende Gelenke mit der eingefrorenen Haltung. dt in Sekunden. */
    public func step(_ points: [Vec3?]?, dt: Double) -> [Vec3?]? {
        let P = points ?? [Vec3?](repeating: nil, count: bodyPoseCount)
        // Rumpf: aktuelle Ausrichtung, sonst die zuletzt bekannte.
        let R = torsoBasis(P) ?? basis
        var out = [Vec3?](repeating: nil, count: bodyPoseCount)
        var c = torsoCenter(P)
        for i in bodyOrder {
            let parent = bodyParent[i]
            let ref = parent == centerParent ? c : out[parent]
            if let z = at(P, i) {
                lost[i] = 0
                out[i] = z
                if let ref, let R { offset[i] = VecMath.mulMtV(R, VecMath.sub(z, ref)) } else { offset[i] = nil }
                continue
            }
            lost[i] += dt
            // Rumpf ganz verloren: Rumpfgelenke an der letzten Stelle.
            let base = ref ?? (parent == centerParent ? lastCenter : nil)
            if let off = offset[i], let base, let R, lost[i] <= maxHoldS {
                out[i] = VecMath.add(base, VecMath.mulMV(R, off))
            }
        }
        if let R { basis = R }
        c = torsoCenter(out)
        if let c { lastCenter = c }
        if points == nil && out.allSatisfy({ $0 == nil }) { return nil }
        return out
    }

    /**
     * Haende (je 21 Punkte): fehlt eine, bleibt die letzte Handhaltung, verschoben auf das aktuelle
     * Handgelenk des Koerpers. wrist: Handgelenk aus step().
     */
    public func stepHand(_ side: HandSide, hand: [Vec3]?, wrist: Vec3?, dt: Double) -> [Vec3]? {
        if let hand {
            hands[side] = (hand, 0)
            return hand
        }
        guard var held = hands[side], let wrist else { return nil }
        held.lost += dt
        if held.lost > maxHoldS {
            hands[side] = nil
            return nil
        }
        hands[side] = held
        guard let first = held.pts.first else { return [] }
        let shift = VecMath.sub(wrist, first)
        return held.pts.map { VecMath.add($0, shift) }
    }
}
