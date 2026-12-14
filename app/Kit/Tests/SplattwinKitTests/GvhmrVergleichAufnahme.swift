import Foundation
import XCTest
@testable import SplattwinKit

// Aufnahme fuer das Vergleichsvideo Roboter mit MediaPipe gegen Roboter mit GVHMR (scripts/gvhmr-stream).
// Video als Kamera A, eine Erkennung, zwei Sitzungen: eine mit dem Koerper von MediaPipe, eine mit dem von
// GVHMR (Pod). Haende, Gesicht und Position kommen in beiden aus derselben Erkennung. Gespeichert werden
// die Livebilder, wie sie an die Buehne gingen (LiveProtocol.encode), mit der Zeit seit dem Start, dazu
// die Bildpunkte beider Koerper fuer das Kamerabild. Nur auf Wunsch:
//
//   SPLATTWIN_GVHMR_AUFNAHME=1 swift test --filter GvhmrVergleichAufnahme
//
// Vorher Server und Tunnel. Video: SPLATTWIN_GVHMR_VIDEO, Standard data/exavatar/beni/video.mp4;
// Laenge: SPLATTWIN_GVHMR_SEKUNDEN (Standard 30). Ergebnis: data/gvhmr/vergleich/aufnahme.json
final class GvhmrVergleichAufnahme: XCTestCase {
    func testAufnahme() throws {
        let env = ProcessInfo.processInfo.environment
        guard env["SPLATTWIN_GVHMR_AUFNAHME"] == "1" else {
            throw XCTSkip("Nur mit SPLATTWIN_GVHMR_AUFNAHME=1 (braucht den GVHMR-Server auf dem Pod)")
        }
        let root = GvhmrLiveTests.root
        let video = env["SPLATTWIN_GVHMR_VIDEO"].map { URL(fileURLWithPath: $0) }
            ?? root.appendingPathComponent("data/exavatar/beni/video.mp4")
        let model = root.appendingPathComponent(MediaPipeLandmarker.defaultModelPath)
        guard FileManager.default.fileExists(atPath: video.path) else { throw XCTSkip("Video fehlt: \(video.path)") }
        let seconds = Double(env["SPLATTWIN_GVHMR_SEKUNDEN"] ?? "") ?? 30
        let fps = 30.0
        let frames = try GvhmrLiveTests.jpegs(video, count: Int(fps * seconds), fps: fps)

        let detector = CameraPoseDetector(label: "a", options: .init(landmarkerModel: model))
        let start = Date()
        let since = { -start.timeIntervalSinceNow }
        let sinkMP = Recorder(since), sinkGV = Recorder(since)
        let sessionMP = LiveTrackingSession(sink: sinkMP)
        let sessionGV = LiveTrackingSession(sink: sinkGV)
        for s in [sessionMP, sessionGV] { s.update(meta: StageMeta(name: "Vergleich", run: "")) }
        let client = GvhmrClient()
        let poses = Recorder(since)
        client.onPose = { p in
            if let img = p.img { poses.addPose(t: p.t, img: img) }
            sessionGV.pushGvhmr(p)
        }
        let connected = Flag()
        client.onStatus = { if $0 == "verbunden" { connected.set() } }
        sessionGV.setGvhmr(true)
        client.start(base: "", delay: Int(env["SPLATTWIN_GVHMR_DELAY"] ?? "") ?? 10)
        let deadline = Date().addingTimeInterval(10)
        while !connected.value, Date() < deadline { Thread.sleep(forTimeInterval: 0.1) }
        XCTAssertTrue(connected.value, "keine Verbindung zum GVHMR-Server")

        var mpImage: [[[Double]]?] = []
        var stamps: [Double] = []
        var frameTimes: [Double] = []
        let t0 = Date()
        for (i, jpeg) in frames.enumerated() {
            let stamp = Clock.now
            let f = detector.detectNow(jpeg: jpeg, stamp: stamp, wantHands: true, wantFace: true)
            stamps.append(stamp * 1000)
            mpImage.append(f.image.map { img in GvhmrClient.bodyIndices.map { [img[$0].x, img[$0].y, img[$0].visibility] } })
            client.submit(jpeg: jpeg, frame: f)
            sessionMP.pushA(f)
            sessionGV.pushA(f)
            frameTimes.append(since())
            let wait = t0.addingTimeInterval(Double(i + 1) / fps).timeIntervalSinceNow
            if wait > 0 { Thread.sleep(forTimeInterval: wait) }
        }
        Thread.sleep(forTimeInterval: 1.5)
        sessionMP.flush()
        sessionGV.flush()
        client.stop()

        // frameTimes: wann Bild i wirklich dran war (die Erkennung kann langsamer sein als 30 fps);
        // so ordnet das Rendern Livebilder und Kamerabild zu
        let took = frameTimes.last.map { $0 - frameTimes[0] } ?? 0
        print("GVHMR-Aufnahme: \(String(format: "%.1f", Double(frames.count) / max(took, 0.001))) Bilder pro Sekunde verarbeitet")
        let stampIndex = Dictionary(stamps.enumerated().map { ($0.element.rounded(), $0.offset) }, uniquingKeysWith: { a, _ in a })
        let out: [String: Any] = [
            "fps": fps,
            "frame_times": frameTimes,
            "mediapipe": sinkMP.frames,
            "gvhmr": sinkGV.frames,
            "mediapipe_image": mpImage.map { $0 as Any? ?? NSNull() },
            "gvhmr_image": poses.poses.compactMap { p -> [String: Any]? in
                guard let i = stampIndex[p.t.rounded()] else { return nil }
                return ["frame": i, "time": p.time, "img": p.img]
            },
        ]
        let dir = root.appendingPathComponent("data/gvhmr/vergleich")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("aufnahme.json")
        try JSONSerialization.data(withJSONObject: out).write(to: url)
        print("GVHMR-Aufnahme: \(frames.count) Bilder, Livebilder MediaPipe \(sinkMP.frames.count), "
            + "GVHMR \(sinkGV.frames.count), Posen \(poses.poses.count) -> \(url.path)")
        XCTAssertGreaterThan(sinkGV.frames.count, frames.count / 2)
    }
}

/** Livebilder (base64) mit Zeit seit dem Start, und Posen von GVHMR. */
private final class Recorder: LiveFrameSink, @unchecked Sendable {
    private let lock = NSLock()
    private let since: @Sendable () -> Double
    private var _frames: [[String: Any]] = []
    private var _poses: [(t: Double, time: Double, img: [[Double]])] = []
    init(_ since: @escaping @Sendable () -> Double) { self.since = since }
    var frames: [[String: Any]] { lock.withLock { _frames } }
    var poses: [(t: Double, time: Double, img: [[Double]])] { lock.withLock { _poses } }
    func send(_ frame: LiveFrameInput, meta: StageMeta?) -> Bool {
        let entry: [String: Any] = ["time": since(), "b64": LiveProtocol.encode(frame).base64EncodedString()]
        lock.withLock { _frames.append(entry) }
        return true
    }
    func addPose(t: Double, img: [(x: Double, y: Double)]) {
        let time = since()
        lock.withLock { _poses.append((t, time, img.map { [$0.x, $0.y] })) }
    }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var v = false
    var value: Bool { lock.withLock { v } }
    func set() { lock.withLock { v = true } }
}
