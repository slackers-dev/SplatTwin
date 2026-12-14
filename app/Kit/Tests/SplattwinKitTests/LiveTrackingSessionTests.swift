import XCTest
@testable import SplattwinKit

// Tests des Live-Trackings der App: Erkennung -> LiveTrackingSession -> Livebilder, und die Ablage.
// Die Videotests brauchen die Testaufnahmen (siehe DetectionTests) und werden sonst uebersprungen.
final class LiveTrackingSessionTests: XCTestCase {
    // MARK: Ablage

    func testSavedStereoMatches() {
        let k = LensIntrinsics(fx: 0.8, fy: 1.4, cx: 0.5, cy: 0.5, width: 1920, height: 1080, source: "device")
        var k2 = k
        k2.fx *= 1.01 // Geraet misst pro Bild leicht anders
        let calib = StereoCalibration(R: .identity, T: Vec3(1, 0, 0), rms: 0.01, baseline: 1, pairs: 100, frames: 50)
        let saved = SavedStereo(calib, cameraA: "a", cameraB: "b", intrinsicsA: k, intrinsicsB: nil)
        XCTAssertTrue(saved.matches(cameraA: "a", cameraB: "b", intrinsicsA: k2, intrinsicsB: nil))
        XCTAssertFalse(saved.matches(cameraA: "b", cameraB: "a", intrinsicsA: k, intrinsicsB: nil))
        XCTAssertFalse(saved.matches(cameraA: "a", cameraB: "b", intrinsicsA: nil, intrinsicsB: nil))
        var wide = k
        wide.fx = 0.5 // andere Linse
        XCTAssertFalse(saved.matches(cameraA: "a", cameraB: "b", intrinsicsA: wide, intrinsicsB: nil))
        var portrait = k
        portrait.width = 1080
        portrait.height = 1920
        XCTAssertFalse(saved.matches(cameraA: "a", cameraB: "b", intrinsicsA: portrait, intrinsicsB: nil))
    }

    func testStoreRoundTrip() throws {
        let suite = "splattwin.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = TrackingStore(defaults: defaults)
        XCTAssertNil(store.stereo)
        let calib = StereoCalibration(R: Mat3([0, -1, 0, 1, 0, 0, 0, 0, 1]), T: Vec3(0.9, 0.1, -0.2), rms: 0.02, baseline: 0.93, pairs: 80, frames: 40)
        let saved = SavedStereo(calib, cameraA: "x", cameraB: "y", intrinsicsA: nil, intrinsicsB: nil)
        store.stereo = saved
        XCTAssertEqual(store.stereo, saved)
        var settings = LiveTrackingSettings()
        settings.track.smoothing = 0.8
        settings.output.mirror = true
        store.settings = settings
        XCTAssertEqual(store.settings, settings)
        let k = LensIntrinsics(fx: 0.7, fy: 1.2, cx: 0.5, cy: 0.49, dist: [0.1, -0.2, 0, 0, 0.05], width: 1280, height: 720, views: 20, source: "chessboard")
        store.setChessboard(k, for: "x")
        XCTAssertEqual(store.chessboard(for: "x"), k)
        XCTAssertNil(store.chessboard(for: "y"))
        store.stereo = nil
        XCTAssertNil(store.stereo)
    }

    // MARK: Sitzung

    func testSendsOneFramePerCameraA() {
        let clock = FakeClock()
        let sink = Sink()
        let session = LiveTrackingSession(sink: sink, clock: clock.read)
        session.update(meta: StageMeta(name: "Test", run: ""))
        for i in 0..<20 {
            clock.set(Double(i) / 30)
            session.pushA(PoseFrame(stamp: Double(i) / 30 - 0.02, width: 1920, height: 1080, image: nil, world: nil, duration: 0.01))
            session.flush()
        }
        session.flush()
        XCTAssertEqual(sink.frames.count, 20)
        XCTAssertEqual(sink.metas.first??.name, "Test")
        // Zeit beim Sender in ms, steigend
        XCTAssertEqual(sink.frames.last?.t ?? 0, 19.0 / 30 * 1000, accuracy: 1e-6)
        session.setSending(false)
        session.pushA(PoseFrame(stamp: 1, width: 1920, height: 1080, image: nil, world: nil))
        session.flush()
        XCTAssertEqual(sink.frames.count, 20)
    }

    func testSnapshotStatistics() {
        let clock = FakeClock()
        let session = LiveTrackingSession(sink: nil, clock: clock.read)
        let last = Box<LiveTrackingSnapshot>()
        session.onSnapshot = { last.value = $0 }
        for i in 0..<60 {
            let t = Double(i) / 30
            clock.set(t)
            session.pushB(PoseFrame(stamp: t - 0.05, width: 1280, height: 720, image: nil, world: nil, duration: 0.02))
            session.pushA(PoseFrame(stamp: t - 0.03, width: 1920, height: 1080, image: nil, world: nil, duration: 0.01))
            session.flush() // die Attrappe der Uhr gilt erst, wenn die Sitzung das Bild bearbeitet
        }
        session.flush()
        let s = try! XCTUnwrap(last.value)
        XCTAssertEqual(s.fpsA, 30, accuracy: 0.5)
        XCTAssertEqual(s.fpsB, 30, accuracy: 0.5)
        XCTAssertEqual(s.msA, 10, accuracy: 0.1)
        XCTAssertEqual(s.msB, 20, accuracy: 0.1)
        XCTAssertEqual(s.latencyMs, 30, accuracy: 0.1)
        XCTAssertEqual(s.mode, .mono)
        XCTAssertFalse(s.personSeen)
    }

    /** Nach einem Stau (Bilder gehaeuft verarbeitet) zaehlen die Aufnahmezeiten, nicht die Verarbeitung. */
    func testRateFollowsCaptureTimeAfterBacklog() {
        let clock = FakeClock()
        let session = LiveTrackingSession(sink: nil, clock: clock.read)
        let last = Box<LiveTrackingSnapshot>()
        session.onSnapshot = { last.value = $0 }
        clock.set(10)
        for i in 0..<60 {
            // alle Bilder kommen im selben Moment an, aufgenommen mit 30 Bilder/s
            session.pushA(PoseFrame(stamp: 8 + Double(i) / 30, width: 1920, height: 1080, image: nil, world: nil, duration: 0.01))
        }
        session.flush()
        XCTAssertEqual(last.value?.fpsA ?? 0, 30, accuracy: 0.5)
    }

    /** Ein Wert mit Geraetezeit (vor dem Uhrabgleich) verfaelscht die Verzoegerung nicht. */
    func testLatencyIgnoresImplausibleStamps() {
        let clock = FakeClock()
        let session = LiveTrackingSession(sink: nil, clock: clock.read)
        let last = Box<LiveTrackingSnapshot>()
        session.onSnapshot = { last.value = $0 }
        for i in 0..<10 {
            let t = 100 + Double(i) / 30
            clock.set(t)
            session.pushA(PoseFrame(stamp: i == 5 ? t - 3600 : t - 0.03, width: 1920, height: 1080, image: nil, world: nil))
            session.flush()
        }
        XCTAssertEqual(last.value?.latencyMs ?? 0, 30, accuracy: 0.1)
    }

    /** Faellt Kamera A aus, kommen die Werte von B trotzdem an die Oberflaeche. */
    func testSnapshotsFromBWithoutA() {
        let clock = FakeClock()
        let session = LiveTrackingSession(sink: nil, clock: clock.read)
        let last = Box<LiveTrackingSnapshot>()
        session.onSnapshot = { last.value = $0 }
        for i in 0..<30 {
            let t = 50 + Double(i) / 30
            clock.set(t)
            session.pushB(PoseFrame(stamp: t - 0.03, width: 1280, height: 720, image: nil, world: nil))
            session.flush()
        }
        let s = try! XCTUnwrap(last.value)
        XCTAssertEqual(s.fpsB, 30, accuracy: 0.5)
        XCTAssertGreaterThan(s.lastB, 0)
    }

    /** Eine Rechnung der Kalibrierung, die nach Abbruch oder Neustart fertig wird, verfaellt. */
    func testLateCalibrationResultIsDropped() {
        let tracker = LiveTracker()
        tracker.deferSolve = true
        tracker.startCalibration()
        let empty = PoseFrame(stamp: 0, width: 1280, height: 720, image: nil, world: nil)
        var f = empty
        for i in 0...13 {
            f.stamp = Double(i)
            _ = tracker.stepA(f, settings: TrackSettings())
        }
        let job = tracker.takePendingCalibration()
        XCTAssertNotNil(job, "nach 12 s Aufnahmezeit liegt die Rechnung bereit")
        XCTAssertNil(tracker.takePendingCalibration(), "nur einmal")
        let calib = StereoCalibration(R: .identity, T: Vec3(1, 0, 0), rms: 0.01, baseline: 1, pairs: 100, frames: 50)
        tracker.startCalibration() // neu gestartet, bevor die alte Rechnung fertig ist
        XCTAssertNil(tracker.finishCalibration(run: job!.run, result: .success(calib)))
        XCTAssertNil(tracker.stereo)
        tracker.cancelCalibration()
        XCTAssertNil(tracker.finishCalibration(run: job!.run, result: .success(calib)))
        // passende Nummer: wird uebernommen
        tracker.startCalibration()
        for i in 20...33 {
            f.stamp = Double(i)
            _ = tracker.stepA(f, settings: TrackSettings())
        }
        let job2 = try! XCTUnwrap(tracker.takePendingCalibration())
        XCTAssertEqual(tracker.finishCalibration(run: job2.run, result: .success(calib)), .done(calib))
        XCTAssertNotNil(tracker.stereo)
    }

    /** Echte Erkennung auf beiden Testvideos: eine Kamera, dann Stereo-Kalibrierung aus Gelenken, dann Stereo. */
    func testVideoMonoCalibrateStereo() throws {
        let step = 1.0 / 10
        let start = 12.0
        let count = 150 // 15 s: Kalibrierung dauert 12 s
        let a = try DetectionTests.frames(video: "aufnahme_a.mp4", start: start, count: count, step: step)
        let b = try DetectionTests.frames(video: "aufnahme_b.mp4", start: start, count: count, step: step)
        let detA = try DetectionTests.detector("testA")
        let detB = try DetectionTests.detector("testB")

        let clock = FakeClock()
        let sink = Sink()
        let session = LiveTrackingSession(sink: sink, clock: clock.read)
        let last = Box<LiveTrackingSnapshot>()
        let calibrated = Box<StereoCalibration>()
        session.onSnapshot = { last.value = $0 }
        session.onCalibrated = { calibrated.value = $0 }
        session.setBaseline(1.2)

        var modes: [TrackMode] = []
        for i in 0..<count {
            let t = 100 + Double(i) * step
            let fb = detB.detectNow(jpeg: b[i], stamp: t, wantHands: false, wantFace: false)
            let fa = detA.detectNow(jpeg: a[i], stamp: t, wantHands: true, wantFace: true)
            clock.set(t + 0.03)
            if i == 10 { session.startCalibration() }
            session.pushB(fb)
            session.pushA(fa)
            session.flush()
            modes.append(last.value?.mode ?? .mono)
        }
        XCTAssertEqual(sink.frames.count, count)
        XCTAssertTrue(last.value?.personSeen ?? false)
        XCTAssertEqual(modes[5], .mono)
        // Rumpf, Arme und Beine muessen da sein
        let pts = sink.frames.last!.pts
        for i in [11, 12, 13, 14, 23, 24] { XCTAssertNotNil(pts[i], "Gelenk \(i)") }
        let c = try XCTUnwrap(calibrated.value, "Kalibrierung: \(String(describing: last.value?.calibration))")
        XCTAssertEqual(c.baseline, 1.2, accuracy: 1e-9) // auf den gemessenen Abstand skaliert
        XCTAssertEqual(modes.last, .stereo)
        XCTAssertGreaterThan(last.value?.nTri ?? 0, 0)
    }
}

// MARK: - Attrappen

// MARK: GVHMR (Entscheidung 0017)

final class GvhmrTests: XCTestCase {
    private func world(_ v: Double) -> [Landmark] {
        (0..<Landmarks.poseCount).map { _ in Landmark(x: v, y: v, z: v, visibility: 0.5) }
    }

    private func pose(t: Double, _ v: Double) -> GvhmrClient.Pose {
        GvhmrClient.Pose(t: t, pts: Array(repeating: Vec3(v, v, v), count: 17), ms: 20)
    }

    func testBoxLikeGvhmr() throws {
        // Person 200 x 800 px in einem Bild 1000 x 1000: Hoehe bestimmt, oben 8 % Platz, mal 1.2
        let image = [Landmark(x: 0.4, y: 0.1, z: 0, visibility: 1), Landmark(x: 0.6, y: 0.1, z: 0, visibility: 1),
                     Landmark(x: 0.4, y: 0.9, z: 0, visibility: 1), Landmark(x: 0.6, y: 0.9, z: 0, visibility: 1),
                     Landmark(x: 0.0, y: 0.0, z: 0, visibility: 0.1)] // unsicher: zaehlt nicht
        let box = try XCTUnwrap(GvhmrClient.box(image, width: 1000, height: 1000))
        XCTAssertEqual(box[0], 500, accuracy: 1e-6)
        XCTAssertEqual(box[1], (36 + 900) / 2, accuracy: 1e-6)
        XCTAssertEqual(box[2], 864 * 1.2, accuracy: 1e-6)
        XCTAssertNil(GvhmrClient.box(Array(image.prefix(3)), width: 1000, height: 1000))
    }

    func testRequestAndParse() throws {
        let data = GvhmrClient.request(t: 12.5, box: [1, 2, 3], focal: nil, width: 1080, height: 1920, jpeg: Data([0xFF, 0xD8]))
        let n = Int(data.prefix(4).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).littleEndian })
        let header = try XCTUnwrap(JSONSerialization.jsonObject(with: data.subdata(in: 4..<(4 + n))) as? [String: Any])
        XCTAssertEqual(header["t"] as? Double, 12.5)
        XCTAssertTrue(header["f"] is NSNull)
        XCTAssertEqual(data.suffix(2), Data([0xFF, 0xD8]))

        // Beispiel aus dem Vertrag
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../../contracts/examples/gvhmr-stream.json").standardized
        let example = try String(contentsOf: url, encoding: .utf8)
        guard case let .pose(p) = try XCTUnwrap(GvhmrClient.parse(example)) else { return XCTFail("keine Pose") }
        XCTAssertEqual(p.pts.count, 17)
        XCTAssertEqual(GvhmrClient.parse(#"{"type":"status","state":"ready","delay":10}"#), .status(state: "ready", message: nil))
        XCTAssertNil(GvhmrClient.parse(#"{"type":"pose","t":1,"pts":[[0,0,0]]}"#))
    }

    func testMergeKeepsHandsAndFace() throws {
        let merged = try XCTUnwrap(LiveTrackingSession.withGvhmrBody(world(0), pose(t: 0, 1)))
        for i in GvhmrClient.bodyIndices { XCTAssertEqual(merged[i].x, 1) }
        XCTAssertEqual(merged[1].x, 0) // Auge innen: bleibt von MediaPipe
        XCTAssertEqual(merged[19].x, 0) // Zeigefinger links: bleibt
    }

    func testPreviewLiveAndGvhmrImageAndNoB() {
        let clock = FakeClock()
        let session = LiveTrackingSession(sink: Sink(), clock: clock.read)
        let last = SnapBox()
        session.onSnapshot = { last.value = $0 }
        session.setGvhmr(true)
        let img = (0..<Landmarks.poseCount).map { _ in Landmark(x: 0.3, y: 0.4, z: 0, visibility: 1) }
        clock.set(0)
        session.pushGvhmr(GvhmrClient.Pose(t: -1000, pts: Array(repeating: Vec3(0, 0, 0), count: 17), ms: 20)) // kein Bild: ignoriert
        for i in 0..<5 {
            clock.set(Double(i) / 30)
            session.pushA(PoseFrame(stamp: Double(i) / 30, width: 100, height: 100, image: img, world: world(0)))
        }
        // Antwort fuer Bild 0 mit Bildpunkten
        let gimg = Array(repeating: (x: 0.6, y: 0.7), count: 17)
        session.pushGvhmr(GvhmrClient.Pose(t: 0, pts: Array(repeating: Vec3(1, 1, 1), count: 17), ms: 20, img: gimg))
        // Neues Bild 5 wartet: Vorschau zeigt trotzdem seine Punkte sofort
        clock.set(5.0 / 30)
        var img5 = img
        img5[0].x = 0.9
        session.pushA(PoseFrame(stamp: 5.0 / 30, width: 100, height: 100, image: img5, world: world(0)))
        // B mit GVHMR: Vorschau ja, Tracking nein
        session.pushB(PoseFrame(stamp: 5.0 / 30, width: 100, height: 100, image: img, world: world(0)))
        // Bildpunkte von B kommen mit dem naechsten Snapshot von A
        clock.set(6.0 / 30)
        session.pushA(PoseFrame(stamp: 6.0 / 30, width: 100, height: 100, image: img5, world: world(0)))
        session.flush()
        let snap = last.value
        XCTAssertEqual(snap?.imageA?[0].x, 0.9)
        XCTAssertEqual(snap?.gvhmrActive, true)
        XCTAssertEqual(snap?.gvhmrImage?[11].x, 0.6)
        XCTAssertEqual(snap?.gvhmrImage?[1].visibility, 0) // Auge innen: nicht von GVHMR
        XCTAssertEqual(snap?.imageB?[0].x, 0.3)
        XCTAssertEqual(snap?.mode, .mono)

        guard case let .pose(p) = GvhmrClient.parse(#"{"type":"pose","t":1,"ms":2,"pts":\#(Array(repeating: [0, 0, 0], count: 17)),"img":\#(Array(repeating: [0.5, 0.25], count: 17))}"#) else {
            return XCTFail("keine Pose")
        }
        XCTAssertEqual(p.img?.first?.y, 0.25)
    }

    func testWaitsForGvhmrAndFallsBack() {
        let clock = FakeClock()
        let sink = Sink()
        let session = LiveTrackingSession(sink: sink, clock: clock.read)
        session.setGvhmr(true)
        func push(_ i: Int) {
            clock.set(Double(i) / 30)
            session.pushA(PoseFrame(stamp: Double(i) / 30, width: 1080, height: 1920, image: nil, world: world(0)))
        }
        // Einlauf: ohne Antwort sofort mit MediaPipe
        for i in 0..<5 { push(i) }
        session.flush()
        XCTAssertEqual(sink.frames.count, 5)
        // Erste Antwort (fuer Bild 3): ab jetzt warten die Bilder auf GVHMR
        session.pushGvhmr(pose(t: 3.0 / 30 * 1000, 1))
        session.flush()
        XCTAssertEqual(sink.frames.count, 6)
        for i in 5..<10 { push(i) }
        session.flush()
        XCTAssertEqual(sink.frames.count, 6) // warten
        session.pushGvhmr(pose(t: 6.0 / 30 * 1000, 1)) // Bild 4 und 5 bekommen keine Antwort mehr
        session.flush()
        XCTAssertEqual(sink.frames.count, 7)
        // Ueber 1 s nichts: wieder MediaPipe ohne Verzoegerung
        for i in 10..<50 { push(i) }
        session.flush()
        XCTAssertGreaterThan(sink.frames.count, 7 + 5)
        session.setGvhmr(false)
        push(50)
        session.flush()
    }
}

private final class SnapBox: @unchecked Sendable {
    private let lock = NSLock()
    private var v: LiveTrackingSnapshot?
    var value: LiveTrackingSnapshot? {
        get { lock.withLock { v } }
        set { lock.withLock { v = newValue } }
    }
}

private final class FakeClock: @unchecked Sendable {
    private let lock = NSLock()
    private var t = 0.0
    func set(_ v: Double) { lock.withLock { t = v } }
    var read: @Sendable () -> Double { { [self] in lock.withLock { t } } }
}

private final class Box<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var v: T?
    var value: T? {
        get { lock.withLock { v } }
        set { lock.withLock { v = newValue } }
    }
}

private final class Sink: LiveFrameSink, @unchecked Sendable {
    private let lock = NSLock()
    private var _frames: [LiveFrameInput] = []
    private var _metas: [StageMeta?] = []
    var frames: [LiveFrameInput] { lock.withLock { _frames } }
    var metas: [StageMeta?] { lock.withLock { _metas } }
    func send(_ frame: LiveFrameInput, meta: StageMeta?) -> Bool {
        lock.withLock {
            _frames.append(frame)
            _metas.append(meta)
        }
        return true
    }
}
