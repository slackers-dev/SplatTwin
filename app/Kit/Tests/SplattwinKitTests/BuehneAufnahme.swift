import AVFoundation
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import SplattwinKit

// Aufnahme fuer das Buehnenvideo (scripts/buehne-video): ein Handyvideo laeuft als Kamera A im Takt von
// 30 Bildern pro Sekunde durch denselben Weg wie live in der App (CameraPoseDetector, LiveTrackingSession,
// mit SPLATTWIN_BUEHNE_GVHMR=1 auch GvhmrClient mit Haenden). Gespeichert werden die Livebilder genau so,
// wie sie an die Buehne gingen (LiveProtocol.encode, base64), mit der Zeit seit dem Start, dazu die
// Aufnahmezeit jedes Kamerabilds. Nur auf Wunsch, am einfachsten ueber das Skript:
//
//   uv run python scripts/buehne-video/buehne_video.py aufnehmen <person> [--gvhmr]
//
// Umgebung:
//   SPLATTWIN_BUEHNE_VIDEO     Video (Pflicht)
//   SPLATTWIN_BUEHNE_OUT       Ordner fuer aufnahme-mediapipe.json (und aufnahme-gvhmr.json)
//   SPLATTWIN_BUEHNE_RUN       Lauf des Avatars: Knochenlaengen aus rig.json wie in der App (optional)
//   SPLATTWIN_BUEHNE_SETTINGS  LiveTrackingSettings als JSON wie in der App gespeichert (optional)
//   SPLATTWIN_BUEHNE_PRIOR     Staerke des Posen-Priors (Standard 0.5 wie die App)
//   SPLATTWIN_BUEHNE_GVHMR     1 = zusaetzlich mit GVHMR und WiLoR auf dem Pod (Server und Tunnel vorher)
//   SPLATTWIN_BUEHNE_DELAY     Verzoegerung von GVHMR in Bildern (Standard 10)
//   SPLATTWIN_BUEHNE_SEKUNDEN  nur so viele Sekunden (Standard: ganzes Video)
//   SPLATTWIN_BUEHNE_ZURUECKSETZEN  Sekunden im Video, durch Komma getrennt, zu denen der Presenter wie in der
//                              App «Position zurücksetzen» drueckt (neuer Bezug fuer Position und Hoehe)
//   SPLATTWIN_BUEHNE_SEITE     laengere Seite des Kamerabilds in px (Standard 960 wie das Livebild einer
//                              Kamera im Tracking, AppModel+Cameras), JPEG-Qualitaet 0.6 wie streamQuality
final class BuehneAufnahme: XCTestCase {
    func testAufnahme() throws {
        let env = ProcessInfo.processInfo.environment
        guard let videoPath = env["SPLATTWIN_BUEHNE_VIDEO"] else {
            throw XCTSkip("Nur mit SPLATTWIN_BUEHNE_VIDEO (siehe scripts/buehne-video)")
        }
        let root = GvhmrLiveTests.root
        let video = URL(fileURLWithPath: videoPath)
        guard FileManager.default.fileExists(atPath: video.path) else { throw XCTSkip("Video fehlt: \(video.path)") }
        let outDir = env["SPLATTWIN_BUEHNE_OUT"].map { URL(fileURLWithPath: $0) } ?? video.deletingLastPathComponent()
        let model = root.appendingPathComponent(MediaPipeLandmarker.defaultModelPath)
        let useGvhmr = env["SPLATTWIN_BUEHNE_GVHMR"] == "1"
        let fps = 30.0

        // Einstellungen wie in der App (TrackingModel): gespeicherte Regler, Prior, Knochenlaengen des Avatars
        var settings = LiveTrackingSettings()
        if let json = env["SPLATTWIN_BUEHNE_SETTINGS"], let data = json.data(using: .utf8) {
            settings = try JSONDecoder().decode(LiveTrackingSettings.self, from: data)
        }
        var effective = settings
        if !effective.output.useFilter { effective.track.smoothing = 0 }
        let prior = Double(env["SPLATTWIN_BUEHNE_PRIOR"] ?? "") ?? 0.5
        let run = env["SPLATTWIN_BUEHNE_RUN"] ?? ""
        let ratios = Self.bodyModel(root: root, run: run)

        let duration = try Self.duration(video)
        let seconds = min(Double(env["SPLATTWIN_BUEHNE_SEKUNDEN"] ?? "") ?? duration, duration)
        let count = Int((seconds * fps).rounded(.down))
        let maxSide = Double(env["SPLATTWIN_BUEHNE_SEITE"] ?? "") ?? 960
        let frames = try Self.jpegs(video, count: count, fps: fps, maxSide: maxSide)

        let detector = CameraPoseDetector(label: "a", options: .init(landmarkerModel: model))
        let start = Date()
        let since: @Sendable () -> Double = { -start.timeIntervalSinceNow }
        let sinkMP = Recorder(since), sinkGV = Recorder(since)
        let sessionMP = LiveTrackingSession(sink: sinkMP, label: "mediapipe")
        let sessionGV = LiveTrackingSession(sink: sinkGV, label: "gvhmr")
        let sessions = useGvhmr ? [sessionMP, sessionGV] : [sessionMP]
        for s in sessions {
            s.update(settings: effective)
            s.setPriorStrength(prior)
            s.update(meta: StageMeta(name: "", run: run))
            s.setBodyModel(ratios)
        }
        let client = GvhmrClient()
        if useGvhmr {
            client.onPose = { p in
                sinkGV.addPose(t: p.t, ms: p.ms, hands: p.handRot != nil)
                sessionGV.pushGvhmr(p)
            }
            let connected = Flag()
            client.onStatus = { if $0 == "verbunden" { connected.set() } }
            sessionGV.setGvhmr(true)
            client.start(base: "", delay: Int(env["SPLATTWIN_BUEHNE_DELAY"] ?? "") ?? 10)
            let deadline = Date().addingTimeInterval(10)
            while !connected.value, Date() < deadline { Thread.sleep(forTimeInterval: 0.1) }
            guard connected.value else { return XCTFail("keine Verbindung zum GVHMR-Server (Tunnel offen?)") }
        }

        // Wie die Kamera: Bild i ist zur Zeit i/30 s dran; die Erkennung laeuft synchron (detectNow), ist
        // sie langsamer, verschiebt sich der Takt (frame_times sagt, wann Bild i wirklich aufgenommen wurde).
        var stamps: [Double] = []
        var frameTimes: [Double] = []
        var detectMs: [Double] = []
        var withPerson = 0
        let recenterAt = Set((env["SPLATTWIN_BUEHNE_ZURUECKSETZEN"] ?? "").split(separator: ",")
            .compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }.map { Int(($0 * fps).rounded()) })
        let t0 = Date()
        for (i, jpeg) in frames.enumerated() {
            if recenterAt.contains(i) { for s in sessions { s.recenter() } }
            let stamp = Clock.now
            frameTimes.append(since())
            stamps.append(stamp * 1000)
            let f = detector.detectNow(jpeg: jpeg, stamp: stamp, wantHands: settings.track.fingers,
                                       wantFace: settings.track.face)
            detectMs.append(f.duration * 1000)
            if f.image != nil { withPerson += 1 }
            if useGvhmr { client.submit(jpeg: jpeg, frame: f) }
            for s in sessions { s.pushA(f) }
            let wait = t0.addingTimeInterval(Double(i + 1) / fps).timeIntervalSinceNow
            if wait > 0 { Thread.sleep(forTimeInterval: wait) }
        }
        Thread.sleep(forTimeInterval: useGvhmr ? 2.0 : 0.3)
        for s in sessions { s.flush() }
        client.stop()

        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let took = (frameTimes.last ?? 0) - (frameTimes.first ?? 0)
        let base: [String: Any] = [
            "video": video.lastPathComponent,
            "max_side": maxSide,
            "fps": fps,
            "frame_times": frameTimes,
            "run": run,
            "settings": (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(settings))) ?? [:],
            "prior": prior,
            "recenter_frames": recenterAt.sorted(),
        ]
        let mean = { (a: [Double]) in a.isEmpty ? 0 : a.reduce(0, +) / Double(a.count) }
        var mp = base
        mp["source"] = "mediapipe"
        mp["frames"] = sinkMP.frames
        mp["stats"] = [
            "camera_frames": frames.count,
            "with_person": withPerson,
            "live_frames": sinkMP.frames.count,
            "with_hand_points": sinkMP.withHandPoints,
            "with_hand_rot": sinkMP.withHandRot,
            "detect_ms": mean(detectMs),
            "processed_fps": Double(frames.count) / max(took, 0.001),
        ]
        let mpURL = outDir.appendingPathComponent("aufnahme-mediapipe.json")
        try JSONSerialization.data(withJSONObject: mp).write(to: mpURL)
        print("Buehne-Aufnahme MediaPipe: \(frames.count) Kamerabilder, Person in \(withPerson), "
            + "Livebilder \(sinkMP.frames.count), mit Handpunkten \(sinkMP.withHandPoints), "
            + "Erkennung \(String(format: "%.1f", mean(detectMs))) ms -> \(mpURL.path)")
        XCTAssertGreaterThan(sinkMP.frames.count, 0)

        guard useGvhmr else { return }
        // Latenz GVHMR: Ankunft der Pose minus Aufnahme ihres Kamerabilds (enthaelt die Verzoegerung)
        let stampIndex = Dictionary(stamps.enumerated().map { ($0.element.rounded(), $0.offset) }, uniquingKeysWith: { a, _ in a })
        let poses = sinkGV.poses
        let lat = poses.compactMap { p in stampIndex[p.t.rounded()].map { (p.time - frameTimes[$0]) * 1000 } }
        var gv = base
        gv["source"] = "gvhmr"
        gv["frames"] = sinkGV.frames
        gv["stats"] = [
            "camera_frames": frames.count,
            "with_person": withPerson,
            "live_frames": sinkGV.frames.count,
            "with_rot": sinkGV.withRot,
            "with_hand_rot": sinkGV.withHandRot,
            "poses": poses.count,
            "poses_with_hands": poses.filter(\.hands).count,
            "server_ms": mean(poses.map(\.ms)),
            "latency_ms": mean(lat),
            "processed_fps": Double(frames.count) / max(took, 0.001),
        ]
        let gvURL = outDir.appendingPathComponent("aufnahme-gvhmr.json")
        try JSONSerialization.data(withJSONObject: gv).write(to: gvURL)
        print("Buehne-Aufnahme GVHMR: Posen \(poses.count) von \(withPerson) Bildern mit Person, "
            + "Livebilder \(sinkGV.frames.count) (mit rot \(sinkGV.withRot), mit handRot \(sinkGV.withHandRot)), "
            + "Server \(String(format: "%.0f", mean(poses.map(\.ms)))) ms, Latenz \(String(format: "%.0f", mean(lat))) ms -> \(gvURL.path)")
        XCTAssertGreaterThan(sinkGV.withRot, 0, "keine Antworten von GVHMR")
    }

    /** Knochenlaengen aus rig.json des Laufs wie TrackingModel.bodyModelRatios; nil = Roboter oder kein Rig. */
    static func bodyModel(root: URL, run: String) -> [Bone: Double]? {
        guard !run.isEmpty else { return nil }
        let url = root.appendingPathComponent("data/runs").appendingPathComponent(run).appendingPathComponent("rig.json")
        struct Rig: Decodable { var joints: [String: [Double]] }
        guard let data = try? Data(contentsOf: url), let rig = try? JSONDecoder().decode(Rig.self, from: data) else { return nil }
        return BodyProportions.ratios(rig: rig.joints)
    }

    /** Bilder wie das Livebild der Kamera: laengere Seite maxSide, JPEG mit Qualitaet 0.6. */
    static func jpegs(_ url: URL, count: Int, fps: Double, maxSide: Double) throws -> [Data] {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        generator.maximumSize = CGSize(width: maxSide, height: maxSide)
        return try (0 ..< count).map { i in
            let cg = try generator.copyCGImage(at: CMTime(seconds: Double(i) / fps, preferredTimescale: 600), actualTime: nil)
            let data = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
                throw XCTSkip("JPEG-Encoder fehlt")
            }
            CGImageDestinationAddImage(dest, cg, [kCGImageDestinationLossyCompressionQuality: 0.6] as CFDictionary)
            CGImageDestinationFinalize(dest)
            return data as Data
        }
    }

    static func duration(_ url: URL) throws -> Double {
        let asset = AVURLAsset(url: url)
        let sem = DispatchSemaphore(value: 0)
        let box = Box()
        Task {
            box.value = try? await asset.load(.duration).seconds
            sem.signal()
        }
        sem.wait()
        guard let d = box.value, d > 0 else { throw XCTSkip("Laenge des Videos unbekannt: \(url.path)") }
        return d
    }
}

private final class Box: @unchecked Sendable {
    var value: Double?
}

/** Livebilder (base64) mit Zeit seit dem Start, und Ankunft der Posen von GVHMR. */
private final class Recorder: LiveFrameSink, @unchecked Sendable {
    private let lock = NSLock()
    private let since: @Sendable () -> Double
    private var _frames: [[String: Any]] = []
    private var _poses: [(t: Double, time: Double, ms: Double, hands: Bool)] = []
    private var counts = (handPoints: 0, handRot: 0, rot: 0)
    init(_ since: @escaping @Sendable () -> Double) { self.since = since }
    var frames: [[String: Any]] { lock.withLock { _frames } }
    var poses: [(t: Double, time: Double, ms: Double, hands: Bool)] { lock.withLock { _poses } }
    var withHandPoints: Int { lock.withLock { counts.handPoints } }
    var withHandRot: Int { lock.withLock { counts.handRot } }
    var withRot: Int { lock.withLock { counts.rot } }
    func send(_ frame: LiveFrameInput, meta: StageMeta?) -> Bool {
        let entry: [String: Any] = ["time": since(), "b64": LiveProtocol.encode(frame).base64EncodedString()]
        lock.withLock {
            _frames.append(entry)
            if frame.hands.left != nil || frame.hands.right != nil { counts.handPoints += 1 }
            if frame.handRot != nil { counts.handRot += 1 }
            if frame.rot != nil { counts.rot += 1 }
        }
        return true
    }
    func addPose(t: Double, ms: Double, hands: Bool) {
        let time = since()
        lock.withLock { _poses.append((t, time, ms, hands)) }
    }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var v = false
    var value: Bool { lock.withLock { v } }
    func set() { lock.withLock { v = true } }
}
