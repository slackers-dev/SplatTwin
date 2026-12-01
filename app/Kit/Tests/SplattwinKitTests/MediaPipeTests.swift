import XCTest
@testable import SplattwinKit

/// Ausschnitt und Rueckrechnung fuer das MediaPipe-Landmarkenmodell, und ein Vergleich mit Vision auf dem
/// Testvideo (nur wenn Modell und Video da sind).
final class MediaPipeTests: XCTestCase {
    static let model: URL = {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0 ..< 5 { url.deleteLastPathComponent() }
        return url.appendingPathComponent(MediaPipeLandmarker.defaultModelPath)
    }()

    func testROIRotationAndProjection() {
        // Huefte unter den Schultern: aufrecht, keine Drehung
        XCTAssertEqual(PoseROI.rotation(x0: 100, y0: 200, x1: 100, y1: 100), 0, accuracy: 1e-9)
        // Person liegt nach rechts (Schultern rechts der Huefte): Ausschnitt um 90 Grad gedreht
        XCTAssertEqual(PoseROI.rotation(x0: 100, y0: 200, x1: 200, y1: 200), Double.pi / 2, accuracy: 1e-9)
        // Mitte des Eingangs = Mitte des Ausschnitts, Ecke oben links ohne Drehung
        let roi = PoseROI(centerX: 300, centerY: 400, size: 200, rotation: 0)
        let c = roi.toImage(u: 128, v: 128, input: 256)
        XCTAssertEqual(c.x, 300, accuracy: 1e-9)
        XCTAssertEqual(c.y, 400, accuracy: 1e-9)
        let tl = roi.toImage(u: 0, v: 0, input: 256)
        XCTAssertEqual(tl.x, 200, accuracy: 1e-9)
        XCTAssertEqual(tl.y, 300, accuracy: 1e-9)
        // Um 90 Grad gedreht: "oben" im Ausschnitt zeigt im Bild nach rechts
        let turned = PoseROI(centerX: 300, centerY: 400, size: 200, rotation: Double.pi / 2)
        let top = turned.toImage(u: 128, v: 0, input: 256)
        XCTAssertEqual(top.x, 400, accuracy: 1e-9)
        XCTAssertEqual(top.y, 400, accuracy: 1e-9)
    }

    func testROIFromVisionBody() throws {
        var body = [Landmark](repeating: Landmark(x: 0, y: 0, visibility: 0), count: PoseIndex.count)
        body[0] = Landmark(x: 0.5, y: 0.2)
        body[11] = Landmark(x: 0.55, y: 0.3)
        body[12] = Landmark(x: 0.45, y: 0.3)
        body[23] = Landmark(x: 0.53, y: 0.55)
        body[24] = Landmark(x: 0.47, y: 0.55)
        body[27] = Landmark(x: 0.52, y: 0.9)
        body[28] = Landmark(x: 0.48, y: 0.9)
        let roi = try XCTUnwrap(PoseROI.fromBody(body, width: 1000, height: 1000))
        XCTAssertEqual(roi.centerX, 500, accuracy: 1e-6)
        XCTAssertEqual(roi.centerY, 550, accuracy: 1e-6)
        XCTAssertEqual(roi.rotation, 0, accuracy: 1e-6)
        // Weitester Punkt: Knoechel (20 px seitlich, 350 px unter der Huefte) -> Radius * 1.15, Seite 2 r * 1.25
        XCTAssertEqual(roi.size, 2 * hypot(20, 350) * 1.15 * 1.25, accuracy: 1e-6)
    }

    func testDecodeRotatesWorld() {
        var lm = [Double](repeating: 0, count: 39 * 5)
        var world = [Double](repeating: 0, count: 39 * 3)
        for i in 0 ..< 39 {
            lm[i * 5] = 128
            lm[i * 5 + 1] = 128
            lm[i * 5 + 3] = 10
        }
        lm[34 * 5 + 1] = 0 // Hilfspunkt 34 ueber der Mitte
        world[0] = 1 // Punkt 0 bei x = 1 m
        let roi = PoseROI(centerX: 50, centerY: 50, size: 100, rotation: Double.pi / 2)
        let r = MediaPipeLandmarker.decode(landmarks: lm, world: world, score: 0.9, roi: roi, width: 100, height: 100)
        XCTAssertEqual(r.image[0].x, 0.5, accuracy: 1e-9)
        XCTAssertGreaterThan(r.image[0].visibility, 0.99)
        // Drehung um 90 Grad: x = 1 wird zu y = 1
        XCTAssertEqual(r.world[0].x, 0, accuracy: 1e-9)
        XCTAssertEqual(r.world[0].y, 1, accuracy: 1e-9)
        // Naechster Ausschnitt: Seite = 2 * Abstand der Hilfspunkte * 1.25, Richtung bleibt
        XCTAssertEqual(r.next.size, 2 * 50 * 1.25, accuracy: 1e-6)
        XCTAssertEqual(r.next.rotation, Double.pi / 2, accuracy: 1e-6)
    }

    /// Gleiche Pruefungen wie testBodyOrientationOnVideo, dazu der Vergleich mit Vision allein.
    func testMediaPipeOnVideo() throws {
        guard FileManager.default.fileExists(atPath: Self.model.path) else {
            throw XCTSkip("MediaPipe-Modell fehlt: \(Self.model.path) (scripts/mediapipe-coreml)")
        }
        let frames = try DetectionTests.frames(video: "aufnahme_a.mp4", start: 15, count: 60)
        let mp = VisionPoseDetector(label: "mp", options: .init(landmarkerModel: Self.model))
        let vision = VisionPoseDetector(label: "vision", options: .init(bodyPose3D: .off))
        _ = mp.detectNow(jpeg: frames[0], stamp: -1, wantHands: false, wantFace: false) // Modell laden
        XCTAssertNil(mp.landmarkerError)
        var foundMP = 0, foundVision = 0, upright = 0, world = 0, feet = 0
        var visMP: [Double] = [], visVision: [Double] = [], times: [Double] = []
        for (i, jpeg) in frames.enumerated() {
            let a = mp.detectNow(jpeg: jpeg, stamp: Double(i) / 30, wantHands: false, wantFace: false)
            let b = vision.detectNow(jpeg: jpeg, stamp: Double(i) / 30, wantHands: false, wantFace: false)
            times.append(a.duration)
            if let img = b.image {
                foundVision += 1
                visVision.append([13, 14, 15, 16, 25, 26, 27, 28].map { img[$0].visibility }.reduce(0, +) / 8)
            }
            guard let img = a.image else { continue }
            foundMP += 1
            visMP.append([13, 14, 15, 16, 25, 26, 27, 28].map { img[$0].visibility }.reduce(0, +) / 8)
            if img[0].y < min(img[11].y, img[12].y), min(img[11].y, img[12].y) < min(img[23].y, img[24].y) { upright += 1 }
            if img[31].visibility > 0.5 || img[32].visibility > 0.5 { feet += 1 }
            if let w = a.world {
                let hip = (abs(w[23].x + w[24].x) + abs(w[23].y + w[24].y)) / 2
                if hip < 0.05, w[11].y < -0.2, w[27].y > 0.3 { world += 1 }
            }
        }
        func mean(_ v: [Double]) -> Double { v.isEmpty ? 0 : v.reduce(0, +) / Double(v.count) }
        print("MediaPipe: Person in \(foundMP)/\(frames.count), aufrecht \(upright), Welt plausibel \(world), "
            + "Zehen sichtbar \(feet), Arme/Beine visibility \(String(format: "%.2f", mean(visMP))), "
            + "Mittel \(String(format: "%.1f", mean(times) * 1000)) ms. Vision: Person in \(foundVision), "
            + "Arme/Beine visibility \(String(format: "%.2f", mean(visVision)))")
        XCTAssertGreaterThanOrEqual(foundMP, foundVision)
        XCTAssertEqual(upright, foundMP)
        XCTAssertGreaterThanOrEqual(world, foundMP * 9 / 10)
    }

    /// Zittern: mittlerer Sprung der Gelenke von Bild zu Bild (Anteil der Bildhoehe) in einer ruhigen
    /// Stelle des Testvideos. Mit Glaettung muss MediaPipe deutlich ruhiger sein als ohne.
    func testSmoothingReducesJitter() throws {
        guard FileManager.default.fileExists(atPath: Self.model.path) else {
            throw XCTSkip("MediaPipe-Modell fehlt: \(Self.model.path) (scripts/mediapipe-coreml)")
        }
        let frames = try DetectionTests.frames(video: "aufnahme_a.mp4", start: 15, count: 60)
        var raw = VisionPoseDetector.Options(landmarkerModel: Self.model)
        raw.landmarkerSmoothing = false
        let detectors = [
            ("Vision", VisionPoseDetector(label: "v", options: .init(bodyPose3D: .off))),
            ("MediaPipe roh", VisionPoseDetector(label: "raw", options: raw)),
            ("MediaPipe geglaettet", VisionPoseDetector(label: "mp", options: .init(landmarkerModel: Self.model))),
        ]
        var jitter: [String: Double] = [:]
        for (name, detector) in detectors {
            var last: [Landmark]?
            var sum = 0.0, n = 0
            for (i, jpeg) in frames.enumerated() {
                let f = detector.detectNow(jpeg: jpeg, stamp: Double(i) / 30, wantHands: false, wantFace: false)
                guard let img = f.image else { last = nil; continue }
                if let last {
                    for j in [0, 11, 12, 13, 14, 15, 16, 23, 24, 25, 26, 27, 28] {
                        sum += hypot((img[j].x - last[j].x) * Double(f.width) / Double(f.height), img[j].y - last[j].y)
                        n += 1
                    }
                }
                last = img
            }
            jitter[name] = n > 0 ? sum / Double(n) : 0
        }
        print("Zittern (Bildhoehe pro Bild): " + detectors.map { "\($0.0) \(String(format: "%.4f", jitter[$0.0]!))" }.joined(separator: ", "))
        XCTAssertLessThan(jitter["MediaPipe geglaettet"]!, jitter["MediaPipe roh"]! * 0.8)
    }
}
