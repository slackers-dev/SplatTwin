import Foundation
import simd

// Was die gefuehrte Aufnahme aus einem erkannten Bild braucht (M-5): ist jemand da, steht die Person gut
// im Bild, wohin schaut sie. Die Pruefungen sind dieselben wie frueher in pose.html und capture.html
// (Entscheidung 0016), gerechnet aus dem PoseFrame der nativen Erkennung.

extension PoseObservation {
    /// Beobachtung aus einem Bild der Erkennung. `frame.face` (nur mit wantFace) liefert die Kopfdrehung.
    public init(frame: PoseFrame) {
        self.init()
        time = frame.stamp
        guard let img = frame.image, img.count >= PoseIndex.count else { return }
        let sure = [LM.nose, LM.lSh, LM.rSh, LM.lHip, LM.rHip].filter { img[$0].visibility > 0.5 }
        guard sure.count >= 2 else { return }
        present = true

        func seen(_ i: Int, _ min: Double = 0.5) -> Bool {
            img[i].visibility >= min && img[i].x > 0.01 && img[i].x < 0.99 && img[i].y > 0.01 && img[i].y < 0.99
        }
        // Kopfgroesse im Bild: Abstand Nase bis Schulterlinie, als Anteil der Bildhoehe.
        let shoulderY = (img[LM.lSh].y + img[LM.rSh].y) / 2
        let head = shoulderY - img[LM.nose].y
        hintFace = !seen(LM.nose) ? "Kopf nicht im Bild"
            : img[LM.nose].y - 0.9 * head < 0.02 ? "Kopf oben abgeschnitten, etwas zurück"
            : head < 0.16 ? "Näher kommen" : ""
        hintBody = !seen(LM.nose) ? "Kopf nicht im Bild"
            : !(seen(LM.lAn, 0.3) && seen(LM.rAn, 0.3)) ? "Füsse nicht im Bild"
            : !(seen(LM.lWr, 0.3) || seen(LM.rWr, 0.3)) ? "Hände nicht im Bild" : ""
        center = [(img[LM.lSh].x + img[LM.rSh].x) / 2, shoulderY] // Schultermitte, auch in der Nahaufnahme sichtbar
        size = max(img[LM.lAn].y, img[LM.rAn].y) - (img[LM.nose].y - head)
        points = img.map { [Self.round3($0.x), Self.round3($0.y), Self.round3($0.visibility)] }

        if let world = frame.world, world.count >= PoseIndex.count {
            yaw = shoulderYaw(world)
            arms = [Self.armAngle(world, LM.lSh, LM.lWr, LM.lHip), Self.armAngle(world, LM.rSh, LM.rWr, LM.rHip)]
        }
        if let q = frame.face?.q, q.count == 4 {
            // Wohin das Gesicht zeigt (x seitlich, z zur Kamera): 0 Grad = schaut in die Kamera.
            let forward = simd_quatd(ix: q[0], iy: q[1], iz: q[2], r: q[3]).act(SIMD3(0, 0, 1))
            headYaw = atan2(forward.x, forward.z) * 180 / .pi
        }
    }

    /// Winkel zwischen Oberkoerper und Arm in Grad: aendert er sich in der Drehung, haben sich die Arme bewegt.
    private static func armAngle(_ world: [Landmark], _ shoulder: Int, _ wrist: Int, _ hip: Int) -> Double? {
        guard world[shoulder].visibility >= 0.6, world[wrist].visibility >= 0.6, world[hip].visibility >= 0.6 else { return nil }
        let a = world[wrist].vec - world[shoulder].vec, b = world[hip].vec - world[shoulder].vec
        let cosine = a.dot(b) / (a.norm * b.norm + 1e-9)
        return acos(max(-1, min(1, cosine))) * 180 / .pi
    }

    private static func round3(_ value: Double) -> Double { (value * 1000).rounded() / 1000 }
}
