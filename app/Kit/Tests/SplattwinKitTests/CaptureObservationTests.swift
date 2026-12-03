import AVFoundation
import XCTest
@testable import SplattwinKit

/// Die Beobachtung fuer die gefuehrte Aufnahme aus der nativen Erkennung (Entscheidung 0016): Pruefungen
/// auf gestellten Punkten, und der gezaehlte Drehwinkel auf alten Aufnahmen (nur wenn Modell und Video da sind).
final class CaptureObservationTests: XCTestCase {
    /// Person frontal, ganz im Bild: Bildpunkte 0..1, Welt in Metern (x rechts im Bild, y unten, z von der Kamera weg).
    private func standing() -> PoseFrame {
        var img = [Landmark](repeating: Landmark(x: 0.5, y: 0.5), count: PoseIndex.count)
        var world = [Landmark](repeating: Landmark(x: 0, y: 0, z: 0), count: PoseIndex.count)
        img[LM.nose] = Landmark(x: 0.5, y: 0.2)
        img[LM.lSh] = Landmark(x: 0.58, y: 0.3); img[LM.rSh] = Landmark(x: 0.42, y: 0.3)
        img[LM.lWr] = Landmark(x: 0.62, y: 0.55); img[LM.rWr] = Landmark(x: 0.38, y: 0.55)
        img[LM.lHip] = Landmark(x: 0.55, y: 0.55); img[LM.rHip] = Landmark(x: 0.45, y: 0.55)
        img[LM.lAn] = Landmark(x: 0.55, y: 0.9); img[LM.rAn] = Landmark(x: 0.45, y: 0.9)
        world[LM.lSh] = Landmark(x: 0.2, y: -0.5, z: 0); world[LM.rSh] = Landmark(x: -0.2, y: -0.5, z: 0)
        world[LM.lHip] = Landmark(x: 0.1, y: 0, z: 0); world[LM.rHip] = Landmark(x: -0.1, y: 0, z: 0)
        world[LM.lWr] = Landmark(x: 0.3, y: 0, z: 0); world[LM.rWr] = Landmark(x: -0.3, y: 0, z: 0)
        return PoseFrame(stamp: 12.5, width: 720, height: 1280, image: img, world: world)
    }

    func testStandingPerson() {
        let o = PoseObservation(frame: standing())
        XCTAssertTrue(o.present)
        XCTAssertEqual(o.time, 12.5)
        XCTAssertEqual(o.hintBody, "")
        XCTAssertEqual(o.yaw ?? 99, 0, accuracy: 1e-9)
        XCTAssertEqual(o.center?[0] ?? 0, 0.5, accuracy: 1e-9)
        XCTAssertEqual(o.center?[1] ?? 0, 0.3, accuracy: 1e-9)
        // Fuesse bei 0.9, Scheitel = Nase (0.2) minus Kopfgroesse (0.1)
        XCTAssertEqual(o.size ?? 0, 0.8, accuracy: 1e-9)
        // Arm 0.1 m seitlich und 0.5 m nach unten gegen den Rumpf (0.1 m nach innen, 0.5 m nach unten)
        let expected = (atan2(0.1, 0.5) + atan2(0.1, 0.5)) * 180 / Double.pi
        XCTAssertEqual(o.arms?[0] ?? 0, expected, accuracy: 1e-6)
        XCTAssertEqual(o.arms?[1] ?? 0, expected, accuracy: 1e-6)
        XCTAssertEqual(o.points?.count, PoseIndex.count)
        XCTAssertNil(o.headYaw)
        // Fuer den Gesichtsscan ist der Kopf so zu klein
        XCTAssertEqual(o.hintFace, "Näher kommen")
    }

    func testEmptyAndHints() {
        XCTAssertFalse(PoseObservation(frame: PoseFrame(stamp: 1, width: 10, height: 10, image: nil, world: nil)).present)
        var frame = standing()
        frame.image![LM.lAn].y = 1.05
        XCTAssertEqual(PoseObservation(frame: frame).hintBody, "Füsse nicht im Bild")
        frame = standing()
        frame.image![LM.lWr].visibility = 0.1; frame.image![LM.rWr].visibility = 0.1
        XCTAssertEqual(PoseObservation(frame: frame).hintBody, "Hände nicht im Bild")
        frame = standing()
        frame.image![LM.nose].visibility = 0.2
        XCTAssertEqual(PoseObservation(frame: frame).hintBody, "Kopf nicht im Bild")
        // Nur ein sicherer Rumpfpunkt: niemand da
        frame = standing()
        for i in [LM.nose, LM.lSh, LM.rSh, LM.lHip] { frame.image![i].visibility = 0.2 }
        XCTAssertFalse(PoseObservation(frame: frame).present)
    }

    func testYawFollowsShoulders() {
        var frame = standing()
        // Linke Schulter von der Kamera weg (z groesser): Person dreht sich
        frame.world![LM.lSh] = Landmark(x: 0, y: -0.5, z: 0.2); frame.world![LM.rSh] = Landmark(x: 0, y: -0.5, z: -0.2)
        XCTAssertEqual(PoseObservation(frame: frame).yaw ?? 0, 90, accuracy: 1e-9)
    }

    func testHeadYawFromFace() {
        var frame = standing()
        let q = VisionMapping.quat(yaw: 30 * Double.pi / 180, pitch: 0, roll: 0)
        frame.face = FacePose(q: [q.imag.x, q.imag.y, q.imag.z, q.real], jaw: 0)
        XCTAssertEqual(PoseObservation(frame: frame).headYaw ?? 0, 30, accuracy: 1e-6)
        frame.face = FacePose(q: [0, 0, 0, 1], jaw: 0)
        XCTAssertEqual(PoseObservation(frame: frame).headYaw ?? 99, 0, accuracy: 1e-9)
    }

    // MARK: Alte Aufnahmen

    /// Livebilder wie in der App: laengere Seite 640 Pixel.
    private func liveFrames(video: String, from: Double, to: Double, fps: Double) throws -> [(time: Double, jpeg: Data)] {
        let url = DetectionTests.captures.appendingPathComponent(video)
        guard FileManager.default.fileExists(atPath: url.path) else { throw XCTSkip("Testvideo fehlt: \(url.path)") }
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 640, height: 640)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.02, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.02, preferredTimescale: 600)
        var out: [(Double, Data)] = []
        var t = from
        let last = min(to, CMTimeGetSeconds(asset.duration) - 0.2)
        while t < last {
            let cg = try generator.copyCGImage(at: CMTime(seconds: t, preferredTimescale: 600), actualTime: nil)
            out.append((t, try DetectionTests.jpeg(cg)))
            t += 1 / fps
        }
        return out
    }

    /// Der Ablauf zaehlt auf der alten Aufnahme dieselbe Drehung wie damals die Erkennung im Browser.
    private func checkTurn(video: String, start: Double, end: Double, recorded: Double, file: StaticString = #filePath, line: UInt = #line) throws {
        guard FileManager.default.fileExists(atPath: MediaPipeTests.model.path) else {
            throw XCTSkip("MediaPipe-Modell fehlt: \(MediaPipeTests.model.path) (scripts/mediapipe-coreml)")
        }
        // Ab kurz vor dem Start (Pose bestaetigen), bis der Ablauf die Drehung selbst beendet.
        let frames = try liveFrames(video: video, from: start - 2.5, to: end + 3, fps: 15)
        let detector = CameraPoseDetector(label: "aufnahme", options: .init(landmarkerModel: MediaPipeTests.model))
        var options = FlowOptions()
        options.background = false
        options.motion = false
        options.face = false
        let flow = FlowEngine(options: options)
        flow.start(now: frames[0].time)
        var seen = 0
        for frame in frames where flow.isRunning {
            let o = PoseObservation(frame: detector.detectNow(jpeg: frame.jpeg, stamp: frame.time, wantHands: false, wantFace: false))
            if o.present { seen += 1 }
            flow.update(now: frame.time, main: o)
        }
        // Endet das Video mit der Drehung (Aufnahme aus dem Browser), laeuft der Ablauf noch: dann zaehlt der Fortschritt.
        let finished = flow.degrees["turnedDegrees"].map(Double.init)
        let turned = finished ?? flow.progress * 360
        print("\(video): gezählt \(Int(turned))° (damals \(Int(recorded))°), Person in \(seen)/\(frames.count), Hinweise \(flow.notes), zuletzt «\(flow.title)»")
        XCTAssertEqual(abs(turned), abs(recorded), accuracy: 12, "Drehwinkel", file: file, line: line)
        if let finished {
            XCTAssertEqual(finished.sign, recorded.sign, "Drehrichtung", file: file, line: line)
            XCTAssertEqual(flow.marks["turnEnd"] ?? -1, end, accuracy: 2.5, "Ende der Drehung", file: file, line: line)
        }
    }

    func testTurnCountOnBrowserCapture() throws {
        try checkTurn(video: "aufnahme_a.mp4", start: 15.74, end: 43.64, recorded: 355)
    }

    func testTurnCountOnAppCapture() throws {
        // Geprueft auch mit scan-1222_a.mov (77 s, andere Richtung): -356 Grad wie damals. Hier nicht dabei, dauert 60 s.
        // scan-2101_a.mp4 taugt nicht als Test: die Kamera wechselt bei 26,5 s mitten in der Drehung die Linse.
        try checkTurn(video: "scan-1232_a.mov", start: 9.64, end: 32.59, recorded: 355)
    }
}
