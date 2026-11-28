import CoreGraphics
import Foundation
import simd
import Vision

// Umrechnung der Vision-Ergebnisse ins Format von MediaPipe.
//
// Achsen (haeufigste Fehlerquelle, darum hier gesammelt):
// - Vision-Bildpunkte: normiert 0..1, Ursprung UNTEN links. MediaPipe: Ursprung OBEN links -> y = 1 - y.
// - Vision "left"/"right" bei Koerper und Haenden ist aus Sicht der Person (mit dem Testvideo geprueft:
//   bei frontaler Ansicht liegt leftShoulder im Bild rechts). Das ist auch die Konvention von
//   MediaPipe Pose (11 = linke Schulter der Person).
// - Vision 3D: recognizedPoint(..).position ist im Koerpersystem der Person (Wurzel = Mitte der Huefte,
//   y oben, linke Schulter immer bei +x, egal wie die Person steht; mit dem Testvideo geprueft).
//   cameraOriginMatrix fuehrt dieses System in Kameraachsen ueber (x rechts im Bild, y oben, z zum
//   Betrachter, Blick entlang -z): Drehung = Ausrichtung der Person, Verschiebung = Lage der Wurzel vor
//   der Kamera (geprueft: dreht sich die Person um, kippt die Drehung um 180 Grad, die Verschiebung
//   bleibt). Also p_kamera = M * p_koerper (nicht die Inverse!), dann Wurzel abziehen und y, z
//   umdrehen fuer MediaPipe-Weltachsen (x rechts im Bild, y unten, z von der Kamera weg).
enum VisionMapping {
    typealias J = VNHumanBodyPoseObservation.JointName
    typealias J3 = VNHumanBodyPose3DObservation.JointName
    typealias H = VNHumanHandPoseObservation.JointName

    /** MediaPipe-Index -> Vision-Gelenk (2D). Mehrere Indizes duerfen dasselbe Gelenk nehmen
     *  (Augen innen/aussen = Auge). */
    static let pose2D: [Int: J] = [
        0: .nose,
        1: .leftEye, 2: .leftEye, 3: .leftEye,
        4: .rightEye, 5: .rightEye, 6: .rightEye,
        7: .leftEar, 8: .rightEar,
        11: .leftShoulder, 12: .rightShoulder,
        13: .leftElbow, 14: .rightElbow,
        15: .leftWrist, 16: .rightWrist,
        23: .leftHip, 24: .rightHip,
        25: .leftKnee, 26: .rightKnee,
        27: .leftAnkle, 28: .rightAnkle,
    ]

    /** Ersatzpunkt fuer Indizes ohne Messung (visibility 0), damit die Position nicht bei (0, 0) liegt */
    static let fallback: [Int: Int] = [
        9: 0, 10: 0,
        17: 15, 19: 15, 21: 15, 18: 16, 20: 16, 22: 16,
        29: 27, 31: 27, 30: 28, 32: 28,
    ]

    /** MediaPipe-Index -> Vision-Gelenk (3D). Kopf: Vision hat nur Kopfmitte und Scheitel. */
    static let pose3D: [Int: J3] = [
        0: .centerHead,
        11: .leftShoulder, 12: .rightShoulder,
        13: .leftElbow, 14: .rightElbow,
        15: .leftWrist, 16: .rightWrist,
        23: .leftHip, 24: .rightHip,
        25: .leftKnee, 26: .rightKnee,
        27: .leftAnkle, 28: .rightAnkle,
    ]

    /** Handpunkte in der Reihenfolge von MediaPipe Hands (0 Handgelenk, dann Daumen bis kleiner Finger,
     *  je Wurzel bis Spitze). Vision benennt die Daumengelenke CMC, MP, IP, Tip = MediaPipe CMC, MCP, IP, TIP. */
    static let hand: [H] = [
        .wrist,
        .thumbCMC, .thumbMP, .thumbIP, .thumbTip,
        .indexMCP, .indexPIP, .indexDIP, .indexTip,
        .middleMCP, .middlePIP, .middleDIP, .middleTip,
        .ringMCP, .ringPIP, .ringDIP, .ringTip,
        .littleMCP, .littlePIP, .littleDIP, .littleTip,
    ]

    /** Angenommene Handlaenge (Handgelenk bis Spitze Mittelfinger) fuer die geschaetzte 3D-Hand */
    static let handLength = 0.18
    /** Abstand Handgelenk (Hand) zu Handgelenk (Koerper) im Bild, wie MAX_DISTANCE in core/hands.ts */
    static let handWristDistance = 0.15

    // MARK: Koerper

    /** Groesste Person (Flaeche der sicheren Punkte im Bild) */
    static func largestBody(_ observations: [VNHumanBodyPoseObservation]) -> VNHumanBodyPoseObservation? {
        observations.max { area($0) < area($1) }
    }

    private static func area(_ obs: VNHumanBodyPoseObservation) -> CGFloat {
        guard let points = try? obs.recognizedPoints(.all).values.filter({ $0.confidence > 0.1 }),
              points.count >= 2
        else { return 0 }
        let xs = points.map(\.location.x), ys = points.map(\.location.y)
        return (xs.max()! - xs.min()!) * (ys.max()! - ys.min()!)
    }

    /** 33 Bildpunkte (Ursprung oben links) oder nil, wenn zu wenig erkannt wurde */
    static func bodyImage(_ obs: VNHumanBodyPoseObservation) -> [Landmark]? {
        guard let points = try? obs.recognizedPoints(.all) else { return nil }
        var out = [Landmark](repeating: Landmark(x: 0, y: 0, z: 0, visibility: 0), count: PoseIndex.count)
        var found = 0
        for (index, joint) in pose2D {
            guard let p = points[joint], p.confidence > 0 else { continue }
            out[index] = Landmark(x: Double(p.location.x), y: 1 - Double(p.location.y), z: 0,
                                  visibility: Double(p.confidence))
            found += 1
        }
        // Ohne Schultern oder Huefte ist die Pose fuer das Tracking nicht brauchbar
        let core = [11, 12, 23, 24].filter { out[$0].visibility > 0 }.count
        guard found >= 4, core >= 2 else { return nil }
        for (index, source) in fallback {
            out[index] = Landmark(x: out[source].x, y: out[source].y, z: 0, visibility: 0)
        }
        return out
    }

    /** 33 Weltpunkte in Metern aus der 3D-Pose. visibility aus der 2D-Messung desselben Gelenks
     *  (Vision gibt in 3D keine Sicherheit an); Gelenke ohne 3D-Gegenstueck: visibility 0. */
    static func bodyWorld(_ obs: VNHumanBodyPose3DObservation, image: [Landmark]) -> [Landmark]? {
        guard let points = try? obs.recognizedPoints(.all) else { return nil }
        let toCamera = obs.cameraOriginMatrix
        func camera(_ joint: J3) -> SIMD3<Double>? {
            guard let p = points[joint] else { return nil }
            let v = toCamera * p.position.columns.3
            return SIMD3(Double(v.x), Double(v.y), Double(v.z))
        }
        guard let root = camera(.root) else { return nil }
        var out = [Landmark](repeating: Landmark(x: 0, y: 0, z: 0, visibility: 0), count: PoseIndex.count)
        for (index, joint) in pose3D {
            guard let c = camera(joint) else { continue }
            let d = c - root
            // Kameraachsen (y oben, z zur Kamera) -> MediaPipe-Welt (y unten, z von der Kamera weg)
            out[index] = Landmark(x: d.x, y: -d.y, z: -d.z, visibility: image[index].visibility)
        }
        // Ohne Gegenstueck in 3D: an einen nahen Punkt legen, visibility 0
        let head = out[0]
        for index in [1, 2, 3, 4, 5, 6, 7, 8, 9, 10] {
            out[index] = Landmark(x: head.x, y: head.y, z: head.z, visibility: 0)
        }
        for (index, source) in fallback where index >= 17 {
            out[index] = Landmark(x: out[source].x, y: out[source].y, z: out[source].z, visibility: 0)
        }
        return out
    }

    /**
     * Weltpunkte fuer ein Bild ohne 3D-Messung: letzte 3D-Pose, jedes Gelenk um seine Bewegung im Bild
     * verschoben (Massstab Meter pro Bildeinheit aus der letzten Pose), Tiefe z unveraendert, danach
     * wieder um die Mitte der Huefte zentriert. Nur fuer wenige Bilder zwischen zwei 3D-Messungen gedacht.
     */
    static func carryWorld(last: [Landmark], lastImage: [Landmark], image: [Landmark], aspect: Double) -> [Landmark] {
        // Massstab ueber die Rumpflaenge (Mitte Schultern bis Mitte Huefte), x in Bildhoehen umgerechnet
        func mid(_ a: Landmark, _ b: Landmark) -> SIMD2<Double> { SIMD2((a.x + b.x) / 2, (a.y + b.y) / 2) }
        let worldTorso = simd_length(mid(last[11], last[12]) - mid(last[23], last[24]))
        let i0 = mid(lastImage[11], lastImage[12]), i1 = mid(lastImage[23], lastImage[24])
        let imageTorso = simd_length(SIMD2((i0.x - i1.x) * aspect, i0.y - i1.y))
        let scale = imageTorso > 1e-4 ? worldTorso / imageTorso : 0
        var out = last
        for i in 0 ..< out.count {
            out[i].x += (image[i].x - lastImage[i].x) * aspect * scale
            out[i].y += (image[i].y - lastImage[i].y) * scale
            out[i].visibility = min(last[i].visibility == 0 ? 0 : 1, image[i].visibility)
        }
        let hip = mid(out[23], out[24])
        let hipZ = (out[23].z + out[24].z) / 2
        for i in 0 ..< out.count {
            out[i].x -= hip.x
            out[i].y -= hip.y
            out[i].z -= hipZ
        }
        return out
    }

    // MARK: Haende

    /**
     * Hand im Format von MediaPipe. handedness aus Vision chirality, das ist die Hand aus Sicht der Person
     * (Vision schaut das ungespiegelte Bild an). Vision liefert keine 3D-Hand: world ist eine Schaetzung
     * aus den 2D-Punkten, flach (z = 0), in Metern um den Mittelpunkt der Hand, skaliert so, dass die
     * Hand (Handgelenk bis Spitze Mittelfinger, bzw. Handflaeche / 0.45 bei gebeugten Fingern) 18 cm lang
     * ist. Achsen wie MediaPipe-Welt (x rechts im Bild, y unten).
     */
    static func hand(_ obs: VNHumanHandPoseObservation, width: Int, height: Int) -> HandDetection? {
        guard let points = try? obs.recognizedPoints(.all) else { return nil }
        var image: [Landmark] = []
        image.reserveCapacity(hand.count)
        for joint in hand {
            guard let p = points[joint] else { return nil }
            image.append(Landmark(x: Double(p.location.x), y: 1 - Double(p.location.y), z: 0,
                                  visibility: Double(p.confidence)))
        }
        guard image.contains(where: { $0.visibility > 0 }) else { return nil }
        let w = Double(width), h = Double(height)
        let px = image.map { SIMD2($0.x * w, $0.y * h) }
        let palm = simd_length(px[9] - px[0]) / 0.45
        let full = simd_length(px[12] - px[0])
        let lengthPx = max(palm, full)
        let scale = lengthPx > 1 ? handLength / lengthPx : 0
        let center = px.reduce(SIMD2<Double>(0, 0), +) / Double(px.count)
        let world = zip(px, image).map { p, l in
            Landmark(x: (p.x - center.x) * scale, y: (p.y - center.y) * scale, z: 0, visibility: l.visibility)
        }
        let side: String
        switch obs.chirality {
        case .left: side = "Left"
        case .right: side = "Right"
        default: side = image[0].x > 0.5 ? "Left" : "Right"
        }
        return HandDetection(handedness: side, score: Double(obs.confidence), image: image, world: world)
    }

    /** Pose-Punkte 17..22 (kleiner Finger, Zeigefinger, Daumen) aus erkannten Haenden fuellen. Zuordnung
     *  zur Koerperseite ueber die Naehe zum Handgelenk der Pose, wie assignHands in core/hands.ts. */
    static func fillHandPoints(_ body: inout [Landmark], hands: [HandDetection]) {
        var candidates: [(hand: Int, wrist: Int, d: Double)] = []
        for (i, h) in hands.enumerated() {
            for wrist in [15, 16] where body[wrist].visibility > 0 {
                candidates.append((i, wrist, hypot(h.image[0].x - body[wrist].x, h.image[0].y - body[wrist].y)))
            }
        }
        candidates.sort { $0.d < $1.d }
        var usedHands = Set<Int>(), usedWrists = Set<Int>()
        for c in candidates where c.d <= handWristDistance && !usedHands.contains(c.hand) && !usedWrists.contains(c.wrist) {
            usedHands.insert(c.hand)
            usedWrists.insert(c.wrist)
            let h = hands[c.hand].image
            let left = c.wrist == 15
            // MediaPipe Pose: 17/18 kleiner Finger, 19/20 Zeigefinger, 21/22 Daumen (links/rechts)
            body[left ? 17 : 18] = h[17]
            body[left ? 19 : 20] = h[5]
            body[left ? 21 : 22] = h[3]
        }
    }

    // MARK: Gesicht

    /**
     * Kopf aus yaw/pitch/roll des Gesichts (VNDetectFaceRectanglesRequest Revision 3; die Landmarken-
     * Anfrage allein liefert keine stufenlosen Winkel) und Mund aus den Lippen (Landmarken).
     * Vision, mit dem Testvideo geprueft:
     * - yaw > 0 = Kopf dreht sich zur linken Seite der Person (Nase im Bild nach rechts, linkes Ohr
     *   verschwindet).
     * - roll > 0 = Kopf im Bild gegen den Uhrzeigersinn geneigt (linkes Ohr hoeher), wie ein Winkel in
     *   den Vision-Bildachsen mit y oben.
     * - pitch > 0 = Kopf nickt nach unten. Nur schwach geprueft: im Testvideo filmt die Kamera von unten,
     *   die Nase liegt im Bild ueber der Ohrlinie und pitch ist durchgehend leicht negativ (Kopf wirkt
     *   angehoben). Fuer eine Korrelation schwankt pitch im Video zu wenig.
     * Avatar-Achsen wie core/face.ts: x links der Person (= rechts im Bild bei frontaler Ansicht), y oben,
     * z zum Betrachter; Blick in die Kamera = Identitaet. Drehung um +y dreht die Nase nach +x (Kopf zur
     * linken Seite der Person); Drehung um +x senkt die Nase; Drehung um +z dreht, vom Betrachter aus
     * gesehen, gegen den Uhrzeigersinn. Daher alle Vorzeichen +1.
     */
    static func facePose(_ face: VNFaceObservation, lips: VNFaceObservation?) -> FacePose? {
        guard let yaw = face.yaw?.doubleValue, let roll = face.roll?.doubleValue else { return nil }
        let pitch = face.pitch?.doubleValue ?? 0
        let q = quat(yaw: yawSign * yaw, pitch: pitchSign * pitch, roll: rollSign * roll)
        return FacePose(q: [q.imag.x, q.imag.y, q.imag.z, q.real], jaw: jaw(lips ?? face))
    }

    // Vorzeichen Vision -> Avatar (siehe facePose)
    static let yawSign = 1.0
    static let pitchSign = 1.0
    static let rollSign = 1.0

    static func quat(yaw: Double, pitch: Double, roll: Double) -> simd_quatd {
        let qy = simd_quatd(angle: yaw, axis: SIMD3(0, 1, 0))
        let qx = simd_quatd(angle: pitch, axis: SIMD3(1, 0, 0))
        let qz = simd_quatd(angle: roll, axis: SIMD3(0, 0, 1))
        return (qy * qx * qz).normalized
    }

    static func area(_ r: CGRect) -> CGFloat { r.width * r.height }

    /** Gesicht aus `candidates`, das `face` am meisten ueberlappt (Landmarken- und Rahmen-Anfrage
     *  liefern je eigene Beobachtungen) */
    static func matchingFace(_ face: VNFaceObservation, in candidates: [VNFaceObservation]) -> VNFaceObservation? {
        candidates
            .map { ($0, area($0.boundingBox.intersection(face.boundingBox))) }
            .filter { $0.1 > 0.3 * area(face.boundingBox) }
            .max { $0.1 < $1.1 }?.0
    }

    /** Mund offen 0..1: senkrechte Oeffnung der inneren Lippen relativ zur Hoehe des Gesichtsrahmens.
     *  Geschlossen etwa 0.02, weit offen etwa 0.2 (Vision-Gesichtsrahmen reicht von Stirn bis Kinn). */
    static func jaw(_ face: VNFaceObservation) -> Double {
        guard let lips = face.landmarks?.innerLips, lips.pointCount >= 3 else { return 0 }
        let ys = lips.normalizedPoints.map { Double($0.y) }
        return mouthOpen(ys.max()! - ys.min()!)
    }

    static let jawClosed = 0.03
    static let jawWide = 0.18

    static func mouthOpen(_ gap: Double) -> Double {
        min(1, max(0, (gap - jawClosed) / (jawWide - jawClosed)))
    }
}
