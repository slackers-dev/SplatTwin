import CoreGraphics
import Foundation
import simd
import Vision

// Umrechnung der Ergebnisse von Apple Vision ins Format von MediaPipe: die Person fuer den Ausschnitt des
// Landmarkenmodells (2D-Koerper), Haende und Gesicht.
//
// Achsen (haeufigste Fehlerquelle, darum hier gesammelt):
// - Vision-Bildpunkte: normiert 0..1, Ursprung UNTEN links. MediaPipe: Ursprung OBEN links -> y = 1 - y.
//   Das gilt auch fuer die Rahmen der Gesichter (auch mit regionOfInterest sind die Rahmen im ganzen Bild
//   normiert, mit dem Testvideo geprueft).
// - Vision "left"/"right" bei Koerper und Haenden ist aus Sicht der Person (mit dem Testvideo geprueft:
//   bei frontaler Ansicht liegt leftShoulder im Bild rechts). Das ist auch die Konvention von
//   MediaPipe Pose (11 = linke Schulter der Person).
// - Sicherheit: Vision meldet fuer gut sichtbare Gelenke deutlich kleinere Werte als MediaPipe
//   (Huefte im Median 0.65, Knie und Knoechel bis 0.4), darum wird sie umskaliert (siehe visibility(_:)).
enum VisionMapping {
    typealias J = VNHumanBodyPoseObservation.JointName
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

    /** Rumpfpunkte fuer Massstab und Zuordnung von Personen */
    static let core = [11, 12, 23, 24]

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

    // MARK: Sicherheit

    /** Vision-Sicherheit, die auf visibility 0.5 abgebildet wird (Schwelle der portierten Logik) */
    static let confidenceAtHalf = 0.3

    /**
     * Vision-Sicherheit -> MediaPipe-aehnliche visibility: linear, confidenceAtHalf -> 0.5, ab dem
     * doppelten Wert 1. Gemessen (Testvideo, Person ganz sichtbar): Huefte Vision 0.39..0.9, Median 0.65
     * -> visibility 0.65..1. Nicht erkannt (0) bleibt 0.
     */
    static func visibility(_ confidence: Float) -> Double {
        min(1, max(0, Double(confidence) * 0.5 / confidenceAtHalf))
    }

    // MARK: Koerper

    static func area(_ obs: VNHumanBodyPoseObservation) -> CGFloat {
        guard let points = try? obs.recognizedPoints(.all).values.filter({ $0.confidence > 0.1 }),
              points.count >= 2
        else { return 0 }
        let xs = points.map(\.location.x), ys = points.map(\.location.y)
        return (xs.max()! - xs.min()!) * (ys.max()! - ys.min()!)
    }

    /** Alle brauchbaren Personen als 33 Bildpunkte, die groesste zuerst */
    static func bodyImages(_ observations: [VNHumanBodyPoseObservation]) -> [[Landmark]] {
        observations
            .map { ($0, area($0)) }
            .sorted { $0.1 > $1.1 }
            .compactMap { bodyImage($0.0) }
    }

    /** 33 Bildpunkte (Ursprung oben links) oder nil, wenn zu wenig erkannt wurde */
    static func bodyImage(_ obs: VNHumanBodyPoseObservation) -> [Landmark]? {
        guard let points = try? obs.recognizedPoints(.all) else { return nil }
        var out = [Landmark](repeating: Landmark(x: 0, y: 0, z: 0, visibility: 0), count: PoseIndex.count)
        var found = 0
        for (index, joint) in pose2D {
            guard let p = points[joint], p.confidence > 0 else { continue }
            out[index] = Landmark(x: Double(p.location.x), y: 1 - Double(p.location.y), z: 0,
                                  visibility: visibility(p.confidence))
            found += 1
        }
        // Ohne Schultern oder Huefte ist die Pose fuer das Tracking nicht brauchbar
        let coreFound = core.filter { out[$0].visibility > 0 }.count
        guard found >= 4, coreFound >= 2 else { return nil }
        for (index, source) in fallback {
            out[index] = Landmark(x: out[source].x, y: out[source].y, z: 0, visibility: 0)
        }
        return out
    }

    /**
     * Mittlerer Abstand der Rumpfpunkte, die in beiden Posen erkannt sind, in Bildhoehen (x mit dem
     * Seitenverhaeltnis umgerechnet). Weniger als zwei gemeinsame Punkte: unendlich.
     */
    static func coreDistance(_ a: [Landmark], _ b: [Landmark], aspect: Double) -> Double {
        var sum = 0.0, n = 0
        for i in core where a[i].visibility > 0 && b[i].visibility > 0 {
            sum += hypot((a[i].x - b[i].x) * aspect, a[i].y - b[i].y)
            n += 1
        }
        return n >= 2 ? sum / Double(n) : .infinity
    }

    /** Person aus `candidates`, deren Rumpf am naechsten bei `reference` liegt, oder nil, wenn keine
     *  naeher als `maxDistance` (Bildhoehen) ist */
    static func nearestBody(to reference: [Landmark], in candidates: [[Landmark]], aspect: Double,
                            maxDistance: Double) -> [Landmark]? {
        candidates
            .map { ($0, coreDistance($0, reference, aspect: aspect)) }
            .filter { $0.1 <= maxDistance }
            .min { $0.1 < $1.1 }?.0
    }

    // MARK: Haende

    /** Handpunkte unter dieser Sicherheit gelten als nicht erkannt (Vision legt sie aufs Handgelenk) */
    static let handMissingConfidence = 0.1
    /** Hoechstens so viele nicht erkannte Handpunkte, sonst wird die Hand verworfen */
    static let handMaxMissing = 6
    /** Laenge eines geschaetzten Fingerglieds relativ zum vorherigen */
    static let fingerTaper = 0.8

    /**
     * Hand im Format von MediaPipe. handedness aus Vision chirality, das ist die Hand aus Sicht der Person
     * (Vision schaut das ungespiegelte Bild an). Vision liefert keine 3D-Hand: world ist eine Schaetzung
     * aus den 2D-Punkten, flach (z = 0), in Metern um den Mittelpunkt der Hand, skaliert so, dass die
     * Hand (Handgelenk bis Spitze Mittelfinger, bzw. Handflaeche / 0.45 bei gebeugten Fingern) 18 cm lang
     * ist. Achsen wie MediaPipe-Welt (x rechts im Bild, y unten).
     *
     * Nicht erkannte Punkte (Sicherheit unter handMissingConfidence oder genau auf dem Handgelenk, so
     * meldet Vision verdeckte Punkte) werden aus den beiden vorherigen Gliedern desselben Fingers gerade
     * verlaengert, damit der Finger nicht ins Handgelenk knickt; ihre visibility bleibt klein. Fehlen
     * Handgelenk, eine Fingerwurzel oder zu viele Punkte, ist die Hand nil.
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
        guard let filled = fillMissingHandPoints(image) else { return nil }
        image = filled.points
        let w = Double(width), h = Double(height)
        let px = image.map { SIMD2($0.x * w, $0.y * h) }
        let palm = simd_length(px[9] - px[0]) / 0.45
        let full = simd_length(px[12] - px[0])
        let lengthPx = max(palm, full)
        let scale = lengthPx > 1 ? handLength / lengthPx : 0
        // Mittelpunkt nur aus erkannten Punkten
        let measured = px.indices.filter { !filled.missing.contains($0) }.map { px[$0] }
        let center = measured.reduce(SIMD2<Double>(0, 0), +) / Double(measured.count)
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

    /** Ersetzt nicht erkannte Handpunkte (siehe hand). Rueckgabe: Punkte und Indizes der ersetzten,
     *  oder nil, wenn die Hand nicht brauchbar ist. */
    static func fillMissingHandPoints(_ input: [Landmark]) -> (points: [Landmark], missing: Set<Int>)? {
        guard input.count == 21 else { return nil }
        let wrist = input[0]
        func isMissing(_ i: Int) -> Bool {
            let p = input[i]
            if p.visibility < handMissingConfidence { return true }
            return i > 0 && abs(p.x - wrist.x) < 1e-6 && abs(p.y - wrist.y) < 1e-6
        }
        let missing = Set((0 ..< 21).filter(isMissing))
        // Handgelenk und Fingerwurzeln (1, 5, 9, 13, 17) muessen erkannt sein
        guard missing.count <= handMaxMissing, !missing.contains(0),
              ![1, 5, 9, 13, 17].contains(where: missing.contains)
        else { return nil }
        var out = input
        for root in [1, 5, 9, 13, 17] {
            for k in 1 ... 3 where missing.contains(root + k) {
                let prev = out[root + k - 1]
                let before = k == 1 ? out[0] : out[root + k - 2]
                out[root + k].x = prev.x + (prev.x - before.x) * fingerTaper
                out[root + k].y = prev.y + (prev.y - before.y) * fingerTaper
            }
        }
        return (out, missing)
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

    /**
     * Gesicht der getrackten Person: der Kopf im Bild (Nase, sonst Mitte der sicheren Augen und Ohren)
     * muss im Gesichtsrahmen liegen, der um je eine halbe Rahmengroesse vergroessert ist. Unter mehreren
     * das naechste. nil ohne sicheren Kopfpunkt (Person von hinten) oder ohne passendes Gesicht.
     */
    static func faceOfBody(_ faces: [VNFaceObservation], image: [Landmark]) -> VNFaceObservation? {
        let minVisibility = 0.5
        let head: SIMD2<Double>
        if image[0].visibility >= minVisibility {
            head = SIMD2(image[0].x, image[0].y)
        } else {
            let sure = [2, 5, 7, 8].filter { image[$0].visibility >= minVisibility }
            guard !sure.isEmpty else { return nil }
            head = sure.map { SIMD2(image[$0].x, image[$0].y) }.reduce(SIMD2<Double>(0, 0), +) / Double(sure.count)
        }
        return faces
            .compactMap { face -> (VNFaceObservation, Double)? in
                let b = face.boundingBox
                // Rahmen in Bildachsen mit Ursprung oben links
                let cx = Double(b.midX), cy = 1 - Double(b.midY)
                let dx = abs(head.x - cx), dy = abs(head.y - cy)
                guard dx <= Double(b.width), dy <= Double(b.height) else { return nil }
                return (face, hypot(dx, dy))
            }
            .min { $0.1 < $1.1 }?.0
    }

    /**
     * Quadratischer Kopfausschnitt (Pixel, Ursprung oben links) fuer die zweite Gesichtssuche. Wie
     * core/face headCrop, aber etwa doppelt so gross und schon mit Nase oder einem Ohr: Der
     * Gesichtsdetektor von Vision braucht mehr Umgebung als das Gesichtsmodell im Web (mit dem Testvideo
     * geprueft: im Ausschnitt von headCrop findet er das Gesicht am Bildrand nicht, im doppelt so grossen
     * schon). nil ohne sicheren Kopfpunkt.
     */
    static func headRegion(_ img: [Landmark], width: Int, height: Int) -> HeadCrop? {
        let w = Double(width), h = Double(height)
        let sure = [0, 2, 5, 7, 8].filter { img[$0].visibility >= 0.5 && Measure.inFrame(img[$0]) }
        guard sure.contains(0) || sure.contains(7) || sure.contains(8) else { return nil }
        let cx = sure.map { img[$0].x }.reduce(0, +) / Double(sure.count) * w
        let cy = sure.map { img[$0].y }.reduce(0, +) / Double(sure.count) * h
        func px(_ a: Int, _ b: Int, min: Double) -> Double {
            img[a].visibility >= min && img[b].visibility >= min ? hypot((img[a].x - img[b].x) * w, (img[a].y - img[b].y) * h) : 0
        }
        let size = max(96, 2.2 * px(11, 12, min: 0.01), 5.2 * px(7, 8, min: 0.5))
        return HeadCrop(x: cx - size / 2, y: cy - size / 2, size: size)
    }

    /** Kopfausschnitt (Pixel, Ursprung oben links) als regionOfInterest fuer Vision (normiert, Ursprung
     *  unten links), auf das Bild begrenzt; nil, wenn nichts davon im Bild liegt */
    static func regionOfInterest(_ crop: HeadCrop, width: Int, height: Int) -> CGRect? {
        let w = Double(width), h = Double(height)
        guard w > 0, h > 0 else { return nil }
        let rect = CGRect(x: crop.x / w, y: 1 - (crop.y + crop.size) / h, width: crop.size / w, height: crop.size / h)
            .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        return rect.isNull || rect.width < 0.01 || rect.height < 0.01 ? nil : rect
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
