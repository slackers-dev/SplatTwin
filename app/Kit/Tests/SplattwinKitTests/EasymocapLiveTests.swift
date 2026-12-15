import XCTest
@testable import SplattwinKit

// Ganzer Weg der App zum EasyMocap-Server (Entscheidung 0019): Erkennung beider Kameras -> LiveTrackingSession
// (B auf die Zeit von A, Anfrage) -> EasymocapClient -> Server -> Koerper zurueck in die Sitzung -> Livebilder.
// Mit synthetischer Erkennung (scripts/easymocap-live/fixture.py), weil es keine Stereo-Aufnahme gibt. Prueft
// auch die Achsen: Die Punkte vom Server, ins Bild von A projiziert, muessen auf den Bildpunkten liegen.
// Nur auf Wunsch:
//
//   make easymocap                                   (Server, eigenes Terminal)
//   data/tools/easymocap/.venv/bin/python scripts/easymocap-live/fixture.py
//   SPLATTWIN_EASYMOCAP_TEST=1 swift test --filter EasymocapLiveTests
final class EasymocapLiveTests: XCTestCase {
    static let root: URL = {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0 ..< 5 { url.deleteLastPathComponent() }
        return url
    }()

    private struct Fixture: Decodable {
        struct Detection: Decodable {
            var image: [[Double]]
            var world: [[Double]]
            var t: Double?
        }

        struct Frame: Decodable {
            var t: Double
            var a: Detection
            var b: Detection
        }

        var focal: Double
        var aspect: Double
        var R: [Double]
        var T: [Double]
        var truth: [[[Double]]]
        var frames: [Frame]
    }

    private func poseFrame(_ d: Fixture.Detection, stamp: Double) -> PoseFrame {
        PoseFrame(stamp: stamp, width: 1920, height: 1080,
                  image: d.image.map { Landmark(x: $0[0], y: $0[1], z: 0, visibility: $0[2]) },
                  world: d.world.map { Landmark(x: $0[0], y: $0[1], z: $0[2], visibility: $0[3]) })
    }

    func testSyntheticStereoThroughServer() throws {
        guard ProcessInfo.processInfo.environment["SPLATTWIN_EASYMOCAP_TEST"] == "1" else {
            throw XCTSkip("Nur mit SPLATTWIN_EASYMOCAP_TEST=1 (braucht den EasyMocap-Server, make easymocap)")
        }
        let url = Self.root.appendingPathComponent("data/easymocap/synth-stereo.json")
        guard let data = try? Data(contentsOf: url) else { throw XCTSkip("Erst fixture.py: \(url.path)") }
        let fx = try JSONDecoder().decode(Fixture.self, from: data)

        let sink = CountingSink()
        let session = LiveTrackingSession(sink: sink)
        let k = LensIntrinsics(fx: fx.focal / fx.aspect, fy: fx.focal, cx: 0.5, cy: 0.5, width: 1920, height: 1080, source: "device")
        session.setIntrinsics(.a, k)
        session.setIntrinsics(.b, k)
        session.setStereo(StereoPose(R: Mat3(fx.R), T: Vec3(fx.T[0], fx.T[1], fx.T[2])))
        session.setBodySource(.easymocap)

        let client = EasymocapClient()
        let status = Log(), poses = PoseLog()
        client.onStatus = { status.add($0) }
        client.onPose = { p in
            poses.add(p)
            session.pushRemote(p)
        }
        session.onEasymocapRequest = { client.submit($0) }
        let snaps = SnapLog()
        session.onSnapshot = { snaps.add($0) }
        client.start(base: "", delay: 3)
        let deadline = Date().addingTimeInterval(10)
        while !status.lines.contains("verbunden"), Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        XCTAssertTrue(status.lines.contains("verbunden"), "keine Verbindung: \(status.lines)")

        // Im Takt der Kameras, B jeweils kurz vor A (Mac-Uhr der Sitzung: Clock.now)
        let start = Clock.now
        for (i, f) in fx.frames.enumerated() {
            let due = start + Double(i) / 30
            if due > Clock.now { Thread.sleep(forTimeInterval: due - Clock.now) }
            session.pushB(poseFrame(f.b, stamp: start + (f.b.t ?? f.t)))
            session.pushA(poseFrame(f.a, stamp: start + f.t))
        }
        Thread.sleep(forTimeInterval: 0.5)
        session.flush()
        client.stop()

        let n = fx.frames.count
        let got = poses.all
        print("EasyMocap: \(n) Bilder, \(got.count) Posen, \(sink.count) Livebilder, Status \(status.lines.suffix(3))")
        XCTAssertGreaterThan(got.count, n * 9 / 10, "zu wenige Antworten")
        let all = snaps.all
        let active = all.filter(\.remoteActive)
        XCTAssertGreaterThan(active.count, n * 8 / 10, "Koerper kam selten vom Server")
        XCTAssertNil(all.last?.remoteBlocked)
        XCTAssertGreaterThan(all.last?.remoteServerMs ?? 0, 0)

        // Achsen: Schultern und Hueften vom Server (abs, System von Kamera A), ins Bild von A projiziert, liegen
        // auf den Bildpunkten von A desselben Bildes (bis auf Rauschen und den Unterschied MediaPipe zu SMPL)
        var dist: [Double] = []
        for p in got {
            guard let abs = p.abs else { continue }
            let i = Int(((p.t / 1000 - start) * 30).rounded())
            guard fx.frames.indices.contains(i) else { continue }
            let img = fx.frames[i].a.image
            for (j, m) in [(3, 11), (4, 12), (9, 23), (10, 24)] {
                let x = k.fx * abs[j].x / abs[j].z + k.cx, y = k.fy * abs[j].y / abs[j].z + k.cy
                dist.append(hypot((x - img[m][0]) * fx.aspect, y - img[m][1]))
            }
        }
        dist.sort()
        let median = dist.isEmpty ? 1 : dist[dist.count / 2], p95 = dist.isEmpty ? 1 : dist[dist.count * 95 / 100]
        print(String(format: "Abstand Server zu Bild A (Schultern, Hueften): Median %.4f, p95 %.4f Bildhoehen", median, p95))
        XCTAssertLessThan(median, 0.01)
        XCTAssertLessThan(p95, 0.03)
        // Vorschau: Koerper vom Server ins Bild von A projiziert
        XCTAssertNotNil(active.last?.remoteImage)
        XCTAssertGreaterThan(sink.count, n * 9 / 10)
    }
}

private final class CountingSink: LiveFrameSink, @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    var count: Int { lock.withLock { n } }
    func send(_ frame: LiveFrameInput, meta: StageMeta?) -> Bool {
        lock.withLock { n += 1 }
        return true
    }
}

private final class Log: @unchecked Sendable {
    private let lock = NSLock()
    private var l: [String] = []
    var lines: [String] { lock.withLock { l } }
    func add(_ s: String) { lock.withLock { l.append(s) } }
}

private final class PoseLog: @unchecked Sendable {
    private let lock = NSLock()
    private var l: [RemoteBodyPose] = []
    var all: [RemoteBodyPose] { lock.withLock { l } }
    func add(_ p: RemoteBodyPose) { lock.withLock { l.append(p) } }
}

private final class SnapLog: @unchecked Sendable {
    private let lock = NSLock()
    private var l: [LiveTrackingSnapshot] = []
    var all: [LiveTrackingSnapshot] { lock.withLock { l } }
    func add(_ s: LiveTrackingSnapshot) { lock.withLock { l.append(s) } }
}
