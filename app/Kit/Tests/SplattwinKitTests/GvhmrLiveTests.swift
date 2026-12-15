import AVFoundation
import XCTest
@testable import SplattwinKit

// Ganzer Weg der Mac-App zum GVHMR-Server (Entscheidung 0017): Video als Kamera A -> Erkennung der App ->
// GvhmrClient (Ausschnitt) -> Server auf dem Pod -> LiveTrackingSession -> Livebilder. Nur auf Wunsch:
//
//   SPLATTWIN_GVHMR_TEST=1 swift test --filter GvhmrLiveTests
//
// Mit SPLATTWIN_GVHMR_HANDS=1 muss der Server auch Finger liefern (WiLoR, Entscheidung 0021), mit
// SPLATTWIN_GVHMR_HANDS=0 schickt der Client keine Hand-Ausschnitte (zum Vergleich).
//
// Vorher Server und Tunnel (scripts/pod-do/README.md, Abschnitt GVHMR live). Video ueberschreibbar mit
// SPLATTWIN_GVHMR_VIDEO, Standard data/exavatar/beni/video.mp4. Die ersten Ausschnitte landen zum Ansehen
// in data/gvhmr/swift-crops.
final class GvhmrLiveTests: XCTestCase {
    static let root: URL = {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0 ..< 5 { url.deleteLastPathComponent() }
        return url
    }()

    func testVideoThroughPod() throws {
        guard ProcessInfo.processInfo.environment["SPLATTWIN_GVHMR_TEST"] == "1" else {
            throw XCTSkip("Nur mit SPLATTWIN_GVHMR_TEST=1 (braucht den GVHMR-Server auf dem Pod)")
        }
        let env = ProcessInfo.processInfo.environment
        let video = env["SPLATTWIN_GVHMR_VIDEO"].map { URL(fileURLWithPath: $0) }
            ?? Self.root.appendingPathComponent("data/exavatar/beni/video.mp4")
        let model = Self.root.appendingPathComponent(MediaPipeLandmarker.defaultModelPath)
        guard FileManager.default.fileExists(atPath: video.path) else { throw XCTSkip("Video fehlt: \(video.path)") }
        guard FileManager.default.fileExists(atPath: model.path) else { throw XCTSkip("Modell fehlt: \(model.path)") }

        let fps = 30.0, seconds = 20.0
        let frames = try Self.jpegs(video, count: Int(fps * seconds), fps: fps)
        let detector = CameraPoseDetector(label: "a", options: .init(landmarkerModel: model))
        let sink = CountingSink()
        let session = LiveTrackingSession(sink: sink)
        let client = GvhmrClient()
        client.hands = env["SPLATTWIN_GVHMR_HANDS"] != "0"
        let poses = Counter(), status = Log()
        let withImage = Counter(), imageOff = Log(), withHands = Counter(), serverMs = Log(), latency = Log()
        client.onPose = { p in
            poses.add()
            serverMs.add(String(p.ms))
            latency.add(String(Clock.now * 1000 - p.t))
            if p.handRot != nil { withHands.add() }
            if let img = p.img {
                withImage.add()
                // Schultern von GVHMR im Bild gegen die Mitte: grob plausibel (0..1)
                let s = img[3]
                if !(0 ... 1).contains(s.x) || !(0 ... 1).contains(s.y) { imageOff.add("\(s)") }
            }
            session.pushGvhmr(p)
        }
        client.onStatus = { status.add($0) }
        let viaGvhmr = Counter(), viaMediaPipe = Counter()
        session.onSnapshot = { $0.remoteActive ? viaGvhmr.add() : viaMediaPipe.add() }
        session.setGvhmr(true)
        client.start(base: "", delay: 10)

        // Verbindung abwarten
        let deadline = Date().addingTimeInterval(10)
        while !status.lines.contains("verbunden"), Date() < deadline { Thread.sleep(forTimeInterval: 0.1) }
        XCTAssertTrue(status.lines.contains("verbunden"), "keine Verbindung: \(status.lines)")

        // Ausschnitte zum Ansehen
        let crops = Self.root.appendingPathComponent("data/gvhmr/swift-crops")
        try? FileManager.default.createDirectory(at: crops, withIntermediateDirectories: true)

        var sentFrames = 0
        let start = Date()
        for (i, jpeg) in frames.enumerated() {
            let stamp = Clock.now
            let f = detector.detectNow(jpeg: jpeg, stamp: stamp, wantHands: true, wantFace: true)
            if f.image != nil { sentFrames += 1 }
            client.submit(jpeg: jpeg, frame: f)
            session.pushA(f)
            if i % 60 == 30, let image = f.image, let box = GvhmrClient.box(image, width: f.width, height: f.height),
               let crop = client.crop(jpeg: jpeg, box: box) {
                try? crop.write(to: crops.appendingPathComponent(String(format: "crop_%04d.jpg", i)))
                for h in GvhmrClient.handBoxes(image, width: f.width, height: f.height) {
                    let b = [h.box[0], h.box[1], 2 * h.box[2]]
                    try? client.crop(jpeg: jpeg, box: b, quality: GvhmrClient.handQuality)?.write(
                        to: crops.appendingPathComponent(String(format: "hand_%04d_%@.jpg", i, h.right ? "r" : "l")))
                }
            }
            let wait = start.addingTimeInterval(Double(i + 1) / fps).timeIntervalSinceNow
            if wait > 0 { Thread.sleep(forTimeInterval: wait) }
        }
        Thread.sleep(forTimeInterval: 1.5)
        session.flush()
        client.stop()

        let answered = Double(poses.value) / Double(max(sentFrames, 1))
        print("GVHMR-Swift: \(frames.count) Bilder, \(sentFrames) mit Person, \(poses.value) Antworten "
            + "(\(Int(answered * 100)) %), \(sink.count) Livebilder: Snapshots \(viaGvhmr.value) mit GVHMR, \(viaMediaPipe.value) mit MediaPipe, "
            + String(format: "%.1f Bilder/s. ", Double(frames.count) / -start.timeIntervalSinceNow)
            + "Status: \(status.lines.suffix(3))")
        print("GVHMR-Swift: Bildpunkte in \(withImage.value) Antworten, ausserhalb des Bildes: \(imageOff.lines.count)")
        let ms = serverMs.lines.compactMap(Double.init).sorted()
        if !ms.isEmpty { print(String(format: "GVHMR-Swift: Rechenzeit Server Median %.1f ms, p90 %.1f ms", ms[ms.count / 2], ms[ms.count * 9 / 10])) }
        let lat = latency.lines.compactMap(Double.init).sorted()
        if !lat.isEmpty { print(String(format: "GVHMR-Swift: Bild bis Antwort (mit Verzoegerung von 10 Bildern) Median %.0f ms, p90 %.0f ms", lat[lat.count / 2], lat[lat.count * 9 / 10])) }
        print("GVHMR-Swift: Finger (WiLoR) in \(withHands.value) Antworten, Livebilder mit Fingerwinkeln: \(sink.withHands)")
        // Haende jedes zweite Bild (handEvery), bei Stau keine
        if env["SPLATTWIN_GVHMR_HANDS"] == "1" { XCTAssertGreaterThan(withHands.value, poses.value / 3) }
        XCTAssertGreaterThan(answered, 0.7)
        XCTAssertEqual(withImage.value, poses.value)
        XCTAssertLessThan(imageOff.lines.count, poses.value / 20)
        XCTAssertGreaterThan(viaGvhmr.value, viaMediaPipe.value)
        XCTAssertGreaterThan(sink.count, frames.count / 2)
    }

    static func jpegs(_ url: URL, count: Int, fps: Double) throws -> [Data] {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        return try (0 ..< count).map { i in
            let cg = try generator.copyCGImage(at: CMTime(seconds: Double(i) / fps, preferredTimescale: 600), actualTime: nil)
            return try DetectionTests.jpeg(cg)
        }
    }
}

private final class CountingSink: LiveFrameSink, @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0, h = 0
    var count: Int { lock.withLock { n } }
    var withHands: Int { lock.withLock { h } }
    func send(_ frame: LiveFrameInput, meta: StageMeta?) -> Bool {
        lock.withLock {
            n += 1
            if frame.handRot != nil { h += 1 }
        }
        return true
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    var value: Int { lock.withLock { n } }
    func add() { lock.withLock { n += 1 } }
}

private final class Log: @unchecked Sendable {
    private let lock = NSLock()
    private var l: [String] = []
    var lines: [String] { lock.withLock { l } }
    func add(_ s: String) { lock.withLock { l.append(s) } }
}
