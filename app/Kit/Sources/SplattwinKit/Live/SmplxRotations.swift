import Foundation
import simd

// Gelenkwinkel von SMPL-X fuer die Buehne (Entscheidung 0020, Feld rot in contracts/live-frame).
//
// GVHMR liefert pro Bild global_orient (Becken) und body_pose (21 Gelenke) als Achse-Winkel, lokal zum
// Elterngelenk und in Kameraachsen (OpenCV: x rechts, y unten, z in die Szene). Hier entsteht daraus pro
// Gelenk die Drehung in der Welt gegenueber der Ruhehaltung von SMPL-X, in Avatar-Achsen (three.js:
// x links der Person, y oben, z zur Kamera). Kamera -> Avatar ist dieselbe Spiegelung von y und z wie bei
// den Punkten (Landmarks.camToThree), als Drehung 180 Grad um x.

public enum SmplxRotations {
    /** Elterngelenk der ersten 22 Gelenke von SMPL-X (kintree_table), -1 = Wurzel */
    public static let parents = [-1, 0, 0, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 9, 9, 12, 13, 14, 16, 17, 18, 19]

    /** Kamera -> Avatar: 180 Grad um x */
    static let camToThree = simd_quatd(ix: 1, iy: 0, iz: 0, r: 0)

    /**
     * 22 Drehungen (x, y, z, w) in Avatar-Achsen aus global_orient (3 Werte) und body_pose (63 Werte).
     * nil bei falscher Laenge oder ungueltigen Zahlen.
     */
    public static func world(globalOrient: [Double], bodyPose: [Double]) -> [SIMD4<Double>]? {
        guard globalOrient.count == 3, bodyPose.count == 63,
              (globalOrient + bodyPose).allSatisfy(\.isFinite)
        else { return nil }
        let local = [globalOrient] + (0..<21).map { Array(bodyPose[$0 * 3..<$0 * 3 + 3]) }
        var global = [simd_quatd](repeating: simd_quatd(ix: 0, iy: 0, iz: 0, r: 1), count: parents.count)
        for (j, aa) in local.enumerated() {
            let q = axisAngle(SIMD3(aa[0], aa[1], aa[2]))
            global[j] = parents[j] < 0 ? q : (global[parents[j]] * q).normalized
        }
        return global.map { g in
            var q = (camToThree * g).normalized
            if q.real < 0 { q = simd_quatd(vector: -q.vector) } // eindeutig: w >= 0
            return q.vector
        }
    }

    static func axisAngle(_ v: SIMD3<Double>) -> simd_quatd {
        let angle = simd_length(v)
        return angle < 1e-12 ? simd_quatd(ix: 0, iy: 0, iz: 0, r: 1) : simd_quatd(angle: angle, axis: v / angle)
    }
}
