import Foundation
import simd

// Fingerwinkel aus MANO fuer die Buehne (Entscheidung 0021, Feld handRot in contracts/live-frame).
//
// WiLoR liefert pro Hand global_orient (Handgelenk, Kameraachsen OpenCV) und hand_pose (15 Gelenke lokal)
// als Drehmatrizen, linke Haende schon zurueckgespiegelt (scripts/pod-do/wilor_video.py). Hier entsteht
// daraus pro Gelenk die Drehung in der Welt gegenueber der flachen Hand von SMPL-X, in Avatar-Achsen, wie
// SmplxRotations fuer den Koerper. Die Gelenke von MANO und den Haenden von SMPL-X haben dieselbe
// Reihenfolge (Zeige-, Mittel-, Klein-, Ringfinger, Daumen).

public enum ManoRotations {
    /** Elterngelenk der 16 Gelenke von MANO, -1 = Handgelenk */
    public static let parents = [-1, 0, 1, 2, 0, 4, 5, 0, 7, 8, 0, 10, 11, 0, 13, 14]

    /**
     * Ruhehaltung der Hand von SMPL-X -> Ruhehaltung von MANO (rechte Hand), die Linke ist gespiegelt.
     * Bestimmt aus den Gelenken beider Modelle (Kabsch, MANO_RIGHT.pkl gegen SMPLX_NEUTRAL): 3.6 Grad, der
     * Rest sind andere Proportionen der Hand (hoechstens 1.6 cm).
     */
    public static var restRight = simd_quatd(ix: 0.00763, iy: -0.00294, iz: -0.03046, r: 0.9995).normalized

    /**
     * 16 Drehungen (x, y, z, w) in Avatar-Achsen aus global_orient (9 Werte zeilenweise) und hand_pose
     * (15 x 9 Werte). nil bei falscher Laenge oder ungueltigen Zahlen.
     */
    public static func world(globalOrient: [Double], handPose: [Double], left: Bool) -> [SIMD4<Double>]? {
        guard globalOrient.count == 9, handPose.count == 135, (globalOrient + handPose).allSatisfy(\.isFinite)
        else { return nil }
        let local = [globalOrient] + (0..<15).map { Array(handPose[$0 * 9..<$0 * 9 + 9]) }
        var global = [simd_quatd](repeating: simd_quatd(ix: 0, iy: 0, iz: 0, r: 1), count: 16)
        for (j, m) in local.enumerated() {
            let q = simd_quatd(simd_double3x3(rows: [SIMD3(m[0], m[1], m[2]), SIMD3(m[3], m[4], m[5]), SIMD3(m[6], m[7], m[8])]))
            global[j] = parents[j] < 0 ? q : (global[parents[j]] * q).normalized
        }
        // Gespiegelt fuer links: M q M mit M = diag(-1, 1, 1) heisst (x, -y, -z, w)
        let r = restRight
        let rest = left ? simd_quatd(ix: r.imag.x, iy: -r.imag.y, iz: -r.imag.z, r: r.real) : r
        return global.map { g in
            var q = (SmplxRotations.camToThree * g * rest).normalized
            if q.real < 0 { q = simd_quatd(vector: -q.vector) }
            return q.vector
        }
    }
}
