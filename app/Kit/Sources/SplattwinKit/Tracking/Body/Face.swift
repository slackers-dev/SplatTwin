import Foundation

// Port von face.ts aus dem Browser-Prototyp (Git-Tag browser-prototyp) (1:1, gleiche Zahlen bei gleichen Eingaben).
// Kopf und Mund aus dem Gesichtsmodell (bei MediaPipe Face Landmarker: 4x4-Matrix vom Standardgesicht in
// die Kamera und Blendshapes, darunter jawOpen = Mund offen, 0..1). Die Kamera des Gesichtsmodells hat
// dieselben Achsen wie der Avatar (x = links der Person, y oben, z zum Betrachter); die Drehung der Matrix
// ist also direkt die Haltung des Kopfes; Blick in die Kamera = keine Drehung.
// Quaternionen als [x, y, z, w] wie FacePose.q in TrackingTypes.swift.

/** Laenge eines Vektors beliebiger Laenge, wie Math.hypot(...) (bei 0 Laenge: 0). */
private func hypotN(_ v: [Double]) -> Double {
    v.reduce(0) { $0 + $1 * $1 }.squareRoot()
}

private func normalizeQuat(_ q: [Double]) -> [Double] {
    let h = hypotN(q)
    let n = h == 0 || h.isNaN ? 1 : h
    return [q[0] / n, q[1] / n, q[2] / n, q[3] / n]
}

/** Drehung (x, y, z, w) aus einer 4x4-Matrix (spaltenweise wie bei MediaPipe), Skalierung herausgerechnet. */
public func quatFromMatrix(_ m: [Double]) -> [Double] {
    // Spalten normieren: die Matrix enthaelt die Groesse des Gesichts.
    func col(_ c: Int) -> [Double] {
        let v = [m[c * 4], m[c * 4 + 1], m[c * 4 + 2]]
        let h = hypotN(v)
        let n = h == 0 || h.isNaN ? 1 : h
        return v.map { $0 / n }
    }
    let cols = [col(0), col(1), col(2)]
    // r(i, j): Zeile i, Spalte j
    func r(_ i: Int, _ j: Int) -> Double { cols[j][i] }
    let tr = r(0, 0) + r(1, 1) + r(2, 2)
    let q: [Double]
    if tr > 0 {
        let s = (tr + 1).squareRoot() * 2
        q = [(r(2, 1) - r(1, 2)) / s, (r(0, 2) - r(2, 0)) / s, (r(1, 0) - r(0, 1)) / s, s / 4]
    } else if r(0, 0) > r(1, 1) && r(0, 0) > r(2, 2) {
        let s = (1 + r(0, 0) - r(1, 1) - r(2, 2)).squareRoot() * 2
        q = [s / 4, (r(0, 1) + r(1, 0)) / s, (r(0, 2) + r(2, 0)) / s, (r(2, 1) - r(1, 2)) / s]
    } else if r(1, 1) > r(2, 2) {
        let s = (1 + r(1, 1) - r(0, 0) - r(2, 2)).squareRoot() * 2
        q = [(r(0, 1) + r(1, 0)) / s, s / 4, (r(1, 2) + r(2, 1)) / s, (r(0, 2) - r(2, 0)) / s]
    } else {
        let s = (1 + r(2, 2) - r(0, 0) - r(1, 1)).squareRoot() * 2
        q = [(r(0, 2) + r(2, 0)) / s, (r(1, 2) + r(2, 1)) / s, s / 4, (r(1, 0) - r(0, 1)) / s]
    }
    return normalizeQuat(q)
}

/** Zwischen zwei Drehungen (k = 0: a, 1: b), auf dem kuerzeren Weg. */
public func mixQuat(_ a: [Double], _ b: [Double], _ k: Double) -> [Double] {
    let d = a[0] * b[0] + a[1] * b[1] + a[2] * b[2] + a[3] * b[3]
    let s: Double = d < 0 ? -1 : 1
    return normalizeQuat([
        a[0] + (s * b[0] - a[0]) * k, a[1] + (s * b[1] - a[1]) * k,
        a[2] + (s * b[2] - a[2]) * k, a[3] + (s * b[3] - a[3]) * k,
    ])
}

/** Zwischen zwei Kopfhaltungen; fehlt eine, gilt die neuere (b). */
public func mixFace(_ a: FacePose?, _ b: FacePose?, _ k: Double) -> FacePose? {
    guard let a, let b else { return b }
    return FacePose(q: mixQuat(a.q, b.q, k), jaw: a.jaw + (b.jaw - a.jaw) * k)
}

/** Quadratischer Ausschnitt in Pixeln (links oben x, y und Kantenlaenge). */
public struct HeadCrop: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var size: Double

    public init(x: Double, y: Double, size: Double) {
        self.x = x
        self.y = y
        self.size = size
    }
}

/**
 * Ausschnitt um den Kopf (Bildpunkte, quadratisch) aus den Koerperpunkten: Mitte aus Nase und Ohren,
 * Groesse etwas mehr als die Schulterbreite. Im ganzen Bild ist das Gesicht ab etwa 2 m zu klein fuer
 * das Gesichtsmodell; vergroessert findet es das Gesicht wieder. nil, wenn der Kopf nicht sicher im Bild ist.
 */
public func headCrop(_ img: [Landmark], width: Double, height: Double) -> HeadCrop? {
    guard img.count > BodyJoint.rEar else { return nil }
    let head = [img[BodyJoint.nose], img[BodyJoint.lEar], img[BodyJoint.rEar]]
    if head.contains(where: { $0.visibility < 0.5 }) { return nil }
    let cx = ((head[0].x + head[1].x + head[2].x) / 3) * width
    let cy = ((head[0].y + head[1].y + head[2].y) / 3) * height
    let ears = hypot((head[1].x - head[2].x) * width, (head[1].y - head[2].y) * height)
    var shoulders = 0.0
    if img.count > BodyJoint.rSh {
        let l = img[BodyJoint.lSh], r = img[BodyJoint.rSh]
        shoulders = hypot((l.x - r.x) * width, (l.y - r.y) * height)
    }
    let size = max(48, 1.1 * shoulders, 2.6 * ears)
    if cx < 0 || cy < 0 || cx > width || cy > height { return nil }
    return HeadCrop(x: cx - size / 2, y: cy - size / 2, size: size)
}
