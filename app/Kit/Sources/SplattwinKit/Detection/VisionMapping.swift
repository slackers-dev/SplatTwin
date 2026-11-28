import CoreGraphics
import Foundation
import simd
import Vision

// Umrechnung der Vision-Ergebnisse ins Format von MediaPipe.
//
// Achsen (haeufigste Fehlerquelle, darum hier gesammelt):
// - Vision-Bildpunkte: normiert 0..1, Ursprung UNTEN links. MediaPipe: Ursprung OBEN links -> y = 1 - y.
//   Das gilt auch fuer pointInImage der 3D-Pose und die Rahmen der Gesichter (auch mit regionOfInterest
//   sind die Rahmen im ganzen Bild normiert, mit dem Testvideo geprueft).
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
// - Sicherheit: Vision meldet fuer gut sichtbare Gelenke deutlich kleinere Werte als MediaPipe
//   (Huefte im Median 0.65, Knie und Knoechel bis 0.4). Die portierte Logik prueft visibility >= 0.5
//   wie bei MediaPipe, darum wird die Vision-Sicherheit umskaliert (siehe visibility(_:)).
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

    /** MediaPipe-Index -> Vision-Gelenk (3D) ohne Kopf. Der Kopf (0..10) wird aus Kopfmitte, Scheitel
     *  und Schulterachse gebaut (siehe headWorld), weil Vision in 3D weder Nase noch Ohren kennt. */
    static let pose3D: [Int: J3] = [
        11: .leftShoulder, 12: .rightShoulder,
        13: .leftElbow, 14: .rightElbow,
        15: .leftWrist, 16: .rightWrist,
        23: .leftHip, 24: .rightHip,
        25: .leftKnee, 26: .rightKnee,
        27: .leftAnkle, 28: .rightAnkle,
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
    /** Abstand Handgelenk (Hand) zu Handgelenk (Koerper) im Bild, wie MAX_DISTANCE in core/hands.ts */
    static let handWristDistance = 0.15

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

    /** Groesste Person (Flaeche der sicheren Punkte im Bild) */
    static func largestBody(_ observations: [VNHumanBodyPoseObservation]) -> VNHumanBodyPoseObservation? {
        observations.max { area($0) < area($1) }
    }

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
     * Rumpfpunkte der 3D-Person im Bild (Ursprung oben links), fuer die Zuordnung zur 2D-Person. Punkte,
     * die die 3D-Pose ausserhalb des Bildes vermutet, zaehlen nicht (2D legt sie an den Rand).
     */
    static func imageReference(_ obs: VNHumanBodyPose3DObservation) -> [Landmark]? {
        var out = [Landmark](repeating: Landmark(x: 0, y: 0, z: 0, visibility: 0), count: PoseIndex.count)
        var found = 0
        for index in core {
            guard let joint = pose3D[index], let p = try? obs.pointInImage(joint) else { continue }
            let l = Landmark(x: Double(p.x), y: 1 - Double(p.y), z: 0, visibility: 1)
            guard Measure.inFrame(l) else { continue }
            out[index] = l
            found += 1
        }
        return found >= 2 ? out : nil
    }

    /**
     * Mittlerer Abstand der Rumpfpunkte, die in beiden Posen erkannt sind, in Bildhoehen (x mit dem
     * Seitenverhaeltnis umgerechnet). Weniger als zwei gemeinsame Punkte: unendlich. allowSwap: auch mit
     * vertauschten Seiten von `a` vergleichen und den kleineren Abstand nehmen (die 3D-Pose verwechselt
     * bei schraeger Ansicht manchmal links und rechts, es ist trotzdem dieselbe Person).
     */
    static func coreDistance(_ a: [Landmark], _ b: [Landmark], aspect: Double, allowSwap: Bool = false) -> Double {
        func distance(_ pairs: [(Int, Int)]) -> Double {
            var sum = 0.0, n = 0
            for (i, j) in pairs where a[i].visibility > 0 && b[j].visibility > 0 {
                sum += hypot((a[i].x - b[j].x) * aspect, a[i].y - b[j].y)
                n += 1
            }
            return n >= 2 ? sum / Double(n) : .infinity
        }
        let direct = distance([(11, 11), (12, 12), (23, 23), (24, 24)])
        return allowSwap ? min(direct, distance([(11, 12), (12, 11), (23, 24), (24, 23)])) : direct
    }

    /** Person aus `candidates`, deren Rumpf am naechsten bei `reference` liegt, oder nil, wenn keine
     *  naeher als `maxDistance` (Bildhoehen) ist */
    static func nearestBody(to reference: [Landmark], in candidates: [[Landmark]], aspect: Double,
                            maxDistance: Double, allowSwap: Bool = false) -> [Landmark]? {
        candidates
            .map { ($0, coreDistance($0, reference, aspect: aspect, allowSwap: allowSwap)) }
            .filter { $0.1 <= maxDistance }
            .min { $0.1 < $1.1 }?.0
    }

    // Kopf in 3D (Meter), relativ zur Kopfmitte von Vision, in Richtung vorne (Blick), oben, links der
    // Person. Grobe Durchschnittsmasse eines Erwachsenenkopfs; die Kopfmitte von Vision liegt etwa
    // 8-10 cm hinter und etwas ueber der Nase.
    static let headNose = SIMD3(0.09, -0.02, 0.0)
    static let headEyeInner = SIMD3(0.08, 0.02, 0.018)
    static let headEye = SIMD3(0.075, 0.02, 0.032)
    static let headEyeOuter = SIMD3(0.065, 0.02, 0.046)
    static let headEar = SIMD3(-0.01, 0.0, 0.075)
    static let headMouth = SIMD3(0.08, -0.06, 0.025)

    /**
     * Kopfpunkte 0..10 in MediaPipe-Weltachsen aus Kopfmitte, Scheitel und Schulterachse. Die Richtung
     * des Kopfs folgt den Schultern (Vision 3D kennt keine Kopfdrehung); im Bild bleiben Nase, Augen und
     * Ohren echte Messungen. Seiten wie MediaPipe: ungerade Indizes 1..9 links der Person.
     */
    static func headWorld(center c: SIMD3<Double>, top: SIMD3<Double>?, lSh: SIMD3<Double>, rSh: SIMD3<Double>) -> [SIMD3<Double>] {
        func unit(_ v: SIMD3<Double>) -> SIMD3<Double>? {
            let n = simd_length(v)
            return n > 1e-6 ? v / n : nil
        }
        // MediaPipe-Welt: y unten, also oben = -y
        let up = unit((top ?? c) - c) ?? unit(c - (lSh + rSh) / 2) ?? SIMD3(0, -1, 0)
        let across = lSh - rSh
        let left = unit(across - simd_dot(across, up) * up) ?? SIMD3(1, 0, 0)
        // Vorne = links x oben (frontal: (1,0,0) x (0,-1,0) = (0,0,-1), zur Kamera)
        let forward = simd_cross(left, up)
        func at(_ o: SIMD3<Double>, side: Double) -> SIMD3<Double> {
            c + o.x * forward + o.y * up + side * o.z * left
        }
        return [
            at(headNose, side: 0),
            at(headEyeInner, side: 1), at(headEye, side: 1), at(headEyeOuter, side: 1),
            at(headEyeInner, side: -1), at(headEye, side: -1), at(headEyeOuter, side: -1),
            at(headEar, side: 1), at(headEar, side: -1),
            at(headMouth, side: 1), at(headMouth, side: -1),
        ]
    }

    /** 33 Weltpunkte in Metern aus der 3D-Pose. visibility aus der 2D-Messung desselben Gelenks
     *  (Vision gibt in 3D keine Sicherheit an). Kopf siehe headWorld; Mund und Finger: visibility 0. */
    static func bodyWorld(_ obs: VNHumanBodyPose3DObservation, image: [Landmark]) -> [Landmark]? {
        guard let points = try? obs.recognizedPoints(.all) else { return nil }
        let toCamera = obs.cameraOriginMatrix
        guard let rootPoint = points[.root] else { return nil }
        let rootCamera = toCamera * rootPoint.position.columns.3
        // Kameraachsen (y oben, z zur Kamera), relativ zur Wurzel -> MediaPipe-Welt (y unten, z von der Kamera weg)
        func world(_ joint: J3) -> SIMD3<Double>? {
            guard let p = points[joint] else { return nil }
            let d = toCamera * p.position.columns.3 - rootCamera
            return SIMD3(Double(d.x), -Double(d.y), -Double(d.z))
        }
        var out = [Landmark](repeating: Landmark(x: 0, y: 0, z: 0, visibility: 0), count: PoseIndex.count)
        for (index, joint) in pose3D {
            guard let w = world(joint) else { continue }
            out[index] = Landmark(x: w.x, y: w.y, z: w.z, visibility: image[index].visibility)
        }
        guard let lSh = world(.leftShoulder), let rSh = world(.rightShoulder) else { return nil }
        let center = world(.centerHead) ?? world(.topHead) ?? (lSh + rSh) / 2 + SIMD3(0, -0.25, 0)
        for (index, p) in headWorld(center: center, top: world(.topHead), lSh: lSh, rSh: rSh).enumerated() {
            // Mund (9, 10) misst Vision auch in 2D nicht
            out[index] = Landmark(x: p.x, y: p.y, z: p.z, visibility: index >= 9 ? 0 : image[index].visibility)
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
     *
     * Ein Gelenk folgt nur dann seiner eigenen Bewegung, wenn es in beiden Bildern erkannt ist; sonst
     * (Platzhalter bei (0, 0)) folgt es der mittleren Bewegung des Rumpfs. Massstab nur aus Rumpfstrecken,
     * die in beiden Messungen gueltig sind. nil, wenn sich kein Massstab oder keine Rumpfbewegung
     * bestimmen laesst.
     */
    static func carryWorld(last: [Landmark], lastImage: [Landmark], image: [Landmark], aspect: Double) -> [Landmark]? {
        func seen(_ i: Int) -> Bool { lastImage[i].visibility > 0 && last[i].visibility > 0 }
        func moved(_ i: Int) -> Bool { seen(i) && image[i].visibility > 0 }
        // Massstab: Summe der Rumpfstrecken in der Welt (x, y) durch dieselben im Bild (x in Bildhoehen)
        let pairs = [(11, 12), (23, 24), (11, 23), (12, 24), (11, 24), (12, 23)]
        var metric = 0.0, pixels = 0.0
        for (i, j) in pairs where seen(i) && seen(j) {
            metric += hypot(last[i].x - last[j].x, last[i].y - last[j].y)
            pixels += hypot((lastImage[i].x - lastImage[j].x) * aspect, lastImage[i].y - lastImage[j].y)
        }
        guard pixels > 1e-4 else { return nil }
        let scale = metric / pixels
        func shift(_ i: Int) -> SIMD2<Double> {
            SIMD2((image[i].x - lastImage[i].x) * aspect * scale, (image[i].y - lastImage[i].y) * scale)
        }
        // Mittlere Bewegung des Rumpfs fuer Gelenke ohne eigene Messung
        let coreMoved = core.filter(moved)
        guard !coreMoved.isEmpty else { return nil }
        let body = coreMoved.map(shift).reduce(SIMD2<Double>(0, 0), +) / Double(coreMoved.count)
        var out = last
        for i in 0 ..< out.count {
            let d = moved(i) ? shift(i) : body
            out[i].x += d.x
            out[i].y += d.y
            out[i].visibility = min(last[i].visibility == 0 ? 0 : 1, image[i].visibility)
        }
        // Finger der Pose haengen am Handgelenk (wie in bodyWorld)
        for (index, source) in fallback where index >= 17 {
            out[index] = Landmark(x: out[source].x, y: out[source].y, z: out[source].z, visibility: 0)
        }
        let hipX = (out[23].x + out[24].x) / 2
        let hipY = (out[23].y + out[24].y) / 2
        let hipZ = (out[23].z + out[24].z) / 2
        for i in 0 ..< out.count {
            out[i].x -= hipX
            out[i].y -= hipY
            out[i].z -= hipZ
        }
        return out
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
