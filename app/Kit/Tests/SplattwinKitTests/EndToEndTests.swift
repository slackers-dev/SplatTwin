import AVFoundation
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import SplattwinKit

// Ende-zu-Ende wie in der App, aber mit den Testvideos statt Handys: beide Aufnahmen werden in Echtzeit
// (30 Bilder/s, Wanduhr) abgespielt, je ein CameraPoseDetector pro Kamera arbeitet parallel und verwirft
// Bilder, solange er beschaeftigt ist (wie im Betrieb). LiveTrackingSession -> LiveSender -> laufender
// Server (/ws/send?slot=B) -> /ws/stage. Zuerst eine Kamera, dann 12 s Stereo-Kalibrierung aus Gelenken,
// danach Stereo. Gemessen und ausgegeben werden Bilder/s, Rechenzeit, Verzoegerung, rms, Anteil Stereo
// und die Plausibilitaet der Figur. Ohne Server oder ohne Testvideos wird der Test uebersprungen.
//
// Name und Lauf werden NICHT gesendet (meta nil), damit data/stage/seats.json unberuehrt bleibt.
final class EndToEndTests: XCTestCase {
    private static let server = URL(string: "http://127.0.0.1:8931")!

    /** Ab hier steht die Person frontal (aufnahme.json: Drehung ab 15,7 s). */
    private static let videoStart = 11.5
    private static let seconds = 20.0
    private static let fps = 30.0
    /** Kalibrierung startet nach so vielen Sekunden Wiedergabe (vorher eine Kamera) */
    private static let calibrateAt = 3.0
    /** Bis hier steht die Person frontal: Seitenpruefung nur in diesem Abschnitt (Sekunden Wiedergabe) */
    private static let frontalUntil = 15.7 - videoStart

    func testVideoToStageEndToEnd() async throws {
        // Sendet rund 30 s auf Platz B einer laufenden Buehne: nur auf Wunsch.
        guard ProcessInfo.processInfo.environment["SPLATTWIN_LIVE_TEST"] == "1" else {
            throw XCTSkip("Nur mit SPLATTWIN_LIVE_TEST=1 (sendet an die laufende Bühne)")
        }
        guard await serverRunning() else { throw XCTSkip("Server auf 127.0.0.1:8931 laeuft nicht") }
        let count = Int(Self.seconds * Self.fps)

        // Bilder vorab dekodieren (wie die Handys JPEG liefern), beide Videos mit denselben Zeitpunkten
        let t0Decode = CFAbsoluteTimeGetCurrent()
        let decoded = try [String](["aufnahme_a.mp4", "aufnahme_b.mp4"]).concurrentMap { name in
            try Self.jpegFrames(video: name, start: Self.videoStart, count: count)
        }
        let (framesA, framesB) = (decoded[0], decoded[1])
        print("E2E: \(framesA.frames.count)+\(framesB.frames.count) Bilder dekodiert in "
            + f(CFAbsoluteTimeGetCurrent() - t0Decode, 1) + " s, erstes Bild A \(f(framesA.firstTime, 3)) s, B \(f(framesB.firstTime, 3)) s")
        XCTAssertEqual(framesA.firstTime, framesB.firstTime, accuracy: 0.5 / Self.fps, "Videos zeitlich versetzt")
        let n = min(framesA.frames.count, framesB.frames.count)
        XCTAssertGreaterThan(n, count - 5)

        // Zuschauer auf der Buehne
        let stageWS = URLSession.shared.webSocketTask(with: URL(string: "ws://127.0.0.1:8931/ws/stage")!)
        stageWS.resume()
        let received = Received()
        let listening = Task {
            while !Task.isCancelled {
                guard let message = try? await stageWS.receive() else { break }
                guard case .data(let data) = message, data.first == UInt8(LiveSlot.b.index),
                      let frame = try? LiveProtocol.decode(data, offset: 1) else { continue }
                received.add(frame, at: Clock.now)
            }
        }

        // Sender und Sitzung wie TrackingModel
        let sender = LiveSender(server: Self.server)
        sender.start(slot: .b)
        let connectDeadline = Date().addingTimeInterval(5)
        while !sender.isConnected {
            if Date() > connectDeadline {
                listening.cancel()
                stageWS.cancel(with: .normalClosure, reason: nil)
                return XCTFail("keine Verbindung zu /ws/send, Status: \(sender.statusText)")
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }

        let log = Log()
        let sink = RecordingSink(sender, log: log)
        let session = LiveTrackingSession(sink: sink, label: "e2e")
        let calibrated = Locked<StereoCalibration>()
        let calibFailed = Locked<String>()
        session.onSnapshot = { snap in log.snapshot(snap) }
        session.onCalibrated = { calibrated.value = $0 }

        let detA = try DetectionTests.detector("e2eA")
        let detB = try DetectionTests.detector("e2eB")
        let stats = DetectorStats()

        // Echtzeit-Wiedergabe: Bild i geht zur Wanduhr t0 + i/fps an den Detektor, stamp = Aufnahmezeit
        let t0 = Clock.now + 0.2
        log.start = t0
        let done = DispatchGroup()
        for (cam, frames) in [(TrackCamera.a, framesA.frames), (TrackCamera.b, framesB.frames)] {
            done.enter()
            Thread.detachNewThread {
                for i in 0..<n {
                    let target = t0 + Double(i) / Self.fps
                    let wait = target - Clock.now
                    if wait > 0 { Thread.sleep(forTimeInterval: wait) }
                    let stamp = Clock.now
                    let det = cam == .a ? detA : detB
                    det.submit(jpeg: frames[i], stamp: stamp, wantHands: true, wantFace: cam == .a) { frame in
                        stats.done(cam, frame: frame)
                        if cam == .a {
                            log.pushedA(stamp: frame.stamp)
                            session.pushA(frame)
                        } else {
                            session.pushB(frame)
                        }
                    }
                }
                done.leave()
            }
        }

        // Kalibrierung nach calibrateAt Sekunden starten
        try await Task.sleep(nanoseconds: UInt64((t0 + Self.calibrateAt - Clock.now) * 1e9))
        session.startCalibration()
        log.calibrationStart = Clock.now
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            done.notify(queue: .global()) { c.resume() }
        }
        try await Task.sleep(nanoseconds: 300_000_000) // letzte Erkennungen
        session.flush()
        try await Task.sleep(nanoseconds: 500_000_000) // letzte Bilder an die Buehne
        let skippedBySender = sender.skipped
        let statusText = sender.statusText
        sender.stop()
        if case let .failed(reason)? = log.lastCalibration { calibFailed.value = reason }

        // MARK: Auswertung

        let all = log.records
        let records = all.filter(\.ok)
        let snaps = log.lastSnapshot
        let sentTimes = Set(records.map { LiveProtocol.uint32($0.frame.t) })
        let got = received.frames.filter { sentTimes.contains(UInt32($0.frame.t)) }
        let gotRatio = Double(got.count) / Double(max(records.count, 1))
        let wall = Self.seconds

        let fpsA = Double(stats.count(.a)) / wall, fpsB = Double(stats.count(.b)) / wall
        let msA = stats.durations(.a), msB = stats.durations(.b)
        let latency = records.map { $0.sentAt - $0.stamp }.map { $0 * 1000 }
        let stageLatency: [Double] = {
            let byT = Dictionary(records.map { (LiveProtocol.uint32($0.frame.t), $0.stamp) }, uniquingKeysWith: { a, _ in a })
            return got.compactMap { r in byT[UInt32(r.frame.t)].map { (r.at - $0) * 1000 } }
        }()
        let calibEnd = log.calibrationEnd
        let after = all.filter { calibEnd != nil && $0.sentAt > calibEnd! + 0.5 }
        let stereoShare = Double(after.filter { $0.mode == .stereo }.count) / Double(max(after.count, 1))
        let nTriStereo = after.filter { $0.mode == .stereo }.map { Double($0.nTri) }

        // Plausibilitaet an den Bildern, die die Buehne wirklich bekam (Avatar-Achsen: x links der Person, y oben)
        let rel: (Double) -> Double = { $0 - t0 }
        let byT = Dictionary(records.map { (LiveProtocol.uint32($0.frame.t), $0) }, uniquingKeysWith: { a, _ in a })
        var sideChecked = 0, sideOK = 0, hipOK = 0, shoulderUp = 0, headUp = 0, upChecked = 0
        var heights: [Double] = [], heightsStereo: [Double] = [], spans: [Double] = [], spansStereo: [Double] = []
        for r in got {
            guard let rec = byT[UInt32(r.frame.t)] else { continue }
            let p = r.frame.pts
            func pt(_ i: Int) -> SIMD3<Double>? { i < p.count ? p[i] : nil }
            if let h = r.frame.height { (rec.mode == .stereo ? { heightsStereo.append(h) } : { heights.append(h) })() }
            if rel(rec.sentAt) < Self.frontalUntil, let ls = pt(11), let rs = pt(12), let lh = pt(23), let rh = pt(24) {
                sideChecked += 1
                if ls.x > rs.x { sideOK += 1 }
                if lh.x > rh.x { hipOK += 1 }
            }
            if let ls = pt(11), let rs = pt(12), let lh = pt(23), let rh = pt(24), let nose = pt(0) {
                upChecked += 1
                if (ls.y + rs.y) / 2 > (lh.y + rh.y) / 2 + 0.2 { shoulderUp += 1 }
                if nose.y > (ls.y + rs.y) / 2 { headUp += 1 }
                if let la = pt(27), let ra = pt(28) {
                    let span = nose.y - (la.y + ra.y) / 2
                    if rec.mode == .stereo { spansStereo.append(span) } else { spans.append(span) }
                }
            }
        }

        // Laengste Pause zwischen zwei gesendeten Bildern (z. B. Rechnen der Kalibrierung auf der Warteschlange)
        var gap = (ms: 0.0, at: 0.0)
        for (x, y) in zip(records, records.dropFirst()) where (y.sentAt - x.sentAt) * 1000 > gap.ms {
            gap = ((y.sentAt - x.sentAt) * 1000, rel(x.sentAt))
        }
        let slow = records.filter { ($0.sentAt - $0.stamp) * 1000 > 200 }
        let c = calibrated.value
        let fxPx = 0.5 / tan(25.0 * .pi / 180) * 1280 // Kamera A, Standard-Oeffnungswinkel 50 Grad
        let report = """

        ===== E2E Video -> Vision -> Tracker -> LiveSender -> Server -> /ws/stage =====
        Wiedergabe: \(f(wall, 0)) s je Kamera mit \(f(Self.fps, 0)) Bilder/s, Video ab \(f(Self.videoStart, 1)) s
        Erkennung A: \(f(fpsA, 1)) Bilder/s, Rechenzeit Median \(f(median(msA), 1)) ms, p90 \(f(pct(msA, 0.9), 1)) ms, verworfen \(detA.dropped)
        Erkennung B: \(f(fpsB, 1)) Bilder/s, Rechenzeit Median \(f(median(msB), 1)) ms, p90 \(f(pct(msB, 0.9), 1)) ms, verworfen \(detB.dropped)
        Sitzung (Snapshot): fpsA \(f(snaps?.fpsA ?? 0, 1)), fpsB \(f(snaps?.fpsB ?? 0, 1)), msA \(f(snaps?.msA ?? 0, 1)), msB \(f(snaps?.msB ?? 0, 1)), latencyMs \(f(snaps?.latencyMs ?? 0, 1)), lagB \(snaps?.lagB.map { f($0, 0) } ?? "-") ms
        Verzoegerung Aufnahme -> gesendet: Median \(f(median(latency), 1)) ms, p90 \(f(pct(latency, 0.9), 1)) ms, max \(f(latency.max() ?? 0, 1)) ms
        Verzoegerung Aufnahme -> Buehne (/ws/stage): Median \(f(median(stageLatency), 1)) ms, p90 \(f(pct(stageLatency, 0.9), 1)) ms
        Laengste Sendepause: \(f(gap.ms, 0)) ms ab \(f(gap.at, 1)) s, Bilder mit > 200 ms Verzoegerung: \(slow.count) (\(slow.first.map { f(rel($0.sentAt), 1) } ?? "-") bis \(slow.last.map { f(rel($0.sentAt), 1) } ?? "-") s), Kalibrierung gestartet bei \(log.calibrationStart.map { f(rel($0), 1) } ?? "-") s, fertig bei \(calibEnd.map { f(rel($0), 1) } ?? "-") s
        Gesendet: \(records.count) (Sitzung sent \(snaps?.sent ?? 0), skipped \(snaps?.skipped ?? 0), Sender ausgelassen \(skippedBySender)), Status «\(statusText)»
        Buehne bekam: \(got.count) von \(records.count) (\(f(gotRatio * 100, 1)) %), alle Platz-B-Bilder \(received.frames.count)
        Kalibrierung: \(c.map { "rms \(f($0.rms, 5)) (~\(f($0.rms * fxPx, 1)) px), Baseline \(f($0.baseline, 3)) m, Paare \($0.pairs), Bilder \($0.frames)" } ?? "keine (\(calibFailed.value ?? "\(String(describing: log.lastCalibration))"))"), Dauer \(calibEnd.flatMap { e in log.calibrationStart.map { f(e - $0, 1) } } ?? "-") s
        Nach Kalibrierung: \(after.count) Bilder, davon Stereo \(f(stereoShare * 100, 1)) %, nTri Median \(f(median(nTriStereo), 0)), Moduswechsel \(log.modeSwitches)
        Seiten (frontal, \(sideChecked) Bilder): Schultern richtig \(f(Double(sideOK) / Double(max(sideChecked, 1)) * 100, 1)) %, Huefte richtig \(f(Double(hipOK) / Double(max(sideChecked, 1)) * 100, 1)) %
        Oben/unten (\(upChecked) Bilder): Schultern ueber Huefte \(f(Double(shoulderUp) / Double(max(upChecked, 1)) * 100, 1)) %, Nase ueber Schultern \(f(Double(headUp) / Double(max(upChecked, 1)) * 100, 1)) %
        Hoehe Huefte (Stehen ~0): Mono Median \(f(median(heights), 3)) m (|h| p90 \(f(pct(heights.map(abs), 0.9), 3))), Stereo Median \(f(median(heightsStereo), 3)) m (|h| p90 \(f(pct(heightsStereo.map(abs), 0.9), 3)))
        Nase bis Knoechel: Mono Median \(f(median(spans), 2)) m, Stereo Median \(f(median(spansStereo), 2)) m
        ===========================================================================
        """
        print(report)

        listening.cancel()
        stageWS.cancel(with: .normalClosure, reason: nil)

        // MARK: Pruefungen (grosszuegig: der Test soll Fehler finden, nicht Rauschen)

        XCTAssertGreaterThan(fpsA, 10, "Erkennung A zu langsam")
        XCTAssertGreaterThan(fpsB, 10, "Erkennung B zu langsam")
        XCTAssertGreaterThan(records.count, Int(wall * 10))
        XCTAssertGreaterThan(gotRatio, 0.8, "Buehne bekommt zu wenige Bilder")
        XCTAssertLessThan(median(latency), 150, "Verzoegerung Aufnahme bis gesendet")
        let calib = try XCTUnwrap(c, "keine Stereo-Kalibrierung: \(calibFailed.value ?? "\(String(describing: log.lastCalibration))")")
        XCTAssertLessThan(calib.rms, 0.05)
        XCTAssertGreaterThan(calib.baseline, 0.2)
        XCTAssertLessThan(calib.baseline, 10)
        XCTAssertGreaterThan(stereoShare, 0.5, "nach der Kalibrierung kaum Stereo")
        XCTAssertGreaterThan(Double(sideOK) / Double(max(sideChecked, 1)), 0.8, "links/rechts vertauscht")
        XCTAssertGreaterThan(Double(shoulderUp) / Double(max(upChecked, 1)), 0.9, "Figur steht nicht aufrecht")
        XCTAssertLessThan(abs(median(heights)), 0.1, "Hoehe der Huefte im Stehen (Mono)")
        if !heightsStereo.isEmpty { XCTAssertLessThan(abs(median(heightsStereo)), 0.1, "Hoehe der Huefte im Stehen (Stereo)") }

        // MARK: Platz B danach frei: neuer Zuschauer bekommt nach 2 s kein Bild von B mehr

        try await Task.sleep(nanoseconds: 2_300_000_000)
        let fresh = URLSession.shared.webSocketTask(with: URL(string: "ws://127.0.0.1:8931/ws/stage")!)
        fresh.resume()
        let leftover = Locked<Int>()
        let probe = Task {
            while !Task.isCancelled {
                guard let message = try? await fresh.receive() else { break }
                if case .data(let data) = message, data.first == UInt8(LiveSlot.b.index) {
                    leftover.value = (leftover.value ?? 0) + 1
                }
            }
        }
        try await Task.sleep(nanoseconds: 1_000_000_000)
        probe.cancel()
        fresh.cancel(with: .normalClosure, reason: nil)
        XCTAssertNil(leftover.value, "Platz B nach dem Stopp nicht frei")
        print("E2E: Platz B danach frei: \(leftover.value == nil ? "ja" : "nein (\(leftover.value!) Bilder)")")
    }

    // MARK: - Hilfen

    private func serverRunning() async -> Bool {
        var request = URLRequest(url: Self.server.appendingPathComponent("api/info"))
        request.timeoutInterval = 1
        guard let (_, response) = try? await URLSession.shared.data(for: request) else { return false }
        return (response as? HTTPURLResponse)?.statusCode == 200
    }

    /** Alle Bilder ab `start` der Reihe nach (AVAssetReader, schneller als einzeln suchen) als JPEG. */
    private static func jpegFrames(video: String, start: Double, count: Int) throws -> (frames: [Data], firstTime: Double) {
        let url = DetectionTests.captures.appendingPathComponent(video)
        guard FileManager.default.fileExists(atPath: url.path) else { throw XCTSkip("Testvideo fehlt: \(url.path)") }
        let asset = AVURLAsset(url: url)
        let reader = try AVAssetReader(asset: asset)
        let semaphore = DispatchSemaphore(value: 0)
        let box = Locked<AVAssetTrack>()
        asset.loadTracks(withMediaType: .video) { tracks, _ in
            box.value = tracks?.first
            semaphore.signal()
        }
        semaphore.wait()
        guard let track = box.value else { throw XCTSkip("keine Videospur in \(video)") }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        reader.add(output)
        reader.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600),
                                       duration: CMTime(seconds: Double(count) / fps + 1, preferredTimescale: 600))
        guard reader.startReading() else { throw reader.error ?? XCTSkip("Video nicht lesbar") }
        let context = CIContext()
        var frames: [Data] = []
        var first = -1.0
        while frames.count < count, let sample = output.copyNextSampleBuffer() {
            let time = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            guard time >= start - 0.5 / fps, let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
            if first < 0 { first = time }
            let image = CIImage(cvPixelBuffer: buffer)
            guard let cg = context.createCGImage(image, from: image.extent) else { continue }
            frames.append(try DetectionTests.jpeg(cg))
        }
        reader.cancelReading()
        return (frames, first)
    }
}

// MARK: - Zahlen

private func f(_ v: Double, _ digits: Int) -> String { String(format: "%.\(digits)f", v) }

private func median(_ v: [Double]) -> Double { pct(v, 0.5) }

private func pct(_ v: [Double], _ q: Double) -> Double {
    guard !v.isEmpty else { return .nan }
    let s = v.sorted()
    return s[min(s.count - 1, Int((Double(s.count - 1) * q).rounded()))]
}

private extension Array {
    func concurrentMap<T>(_ transform: @escaping (Element) throws -> T) throws -> [T] {
        let results = Locked<[Int: Result<T, Error>]>()
        results.value = [:]
        DispatchQueue.concurrentPerform(iterations: count) { i in
            let r = Result { try transform(self[i]) }
            results.mutate { $0?[i] = r }
        }
        return try (0..<count).map { try results.value![$0]!.get() }
    }
}

// MARK: - Aufzeichnung

private final class Locked<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var v: T?
    var value: T? {
        get { lock.withLock { v } }
        set { lock.withLock { v = newValue } }
    }
    func mutate(_ change: (inout T?) -> Void) { lock.withLock { change(&v) } }
}

/** Was die Buehne ueber /ws/stage bekam, mit Empfangszeit (Mac-Uhr). */
private final class Received: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [(frame: LiveFrameInput, at: Double)] = []
    func add(_ f: LiveFrameInput, at t: Double) { lock.withLock { items.append((f, t)) } }
    var frames: [(frame: LiveFrameInput, at: Double)] { lock.withLock { items } }
}

private final class DetectorStats: @unchecked Sendable {
    private let lock = NSLock()
    private var ms: [TrackCamera: [Double]] = [:]
    func done(_ cam: TrackCamera, frame: PoseFrame) { lock.withLock { ms[cam, default: []].append(frame.duration * 1000) } }
    func count(_ cam: TrackCamera) -> Int { lock.withLock { ms[cam]?.count ?? 0 } }
    func durations(_ cam: TrackCamera) -> [Double] { lock.withLock { ms[cam] ?? [] } }
}

/** Pro gesendetem Bild: Aufnahmezeit, Sendezeit, Modus. Alles ausser pushedA laeuft auf der
 *  Warteschlange der Sitzung, in derselben Reihenfolge wie pushA. */
private final class Log: @unchecked Sendable {
    struct Record {
        var frame: LiveFrameInput
        var stamp: Double
        var sentAt: Double
        var mode: TrackMode = .mono
        var nTri = 0
        var ok = true
    }

    private let lock = NSLock()
    private var stamps: [Double] = []
    private var _records: [Record] = []
    private var _last: LiveTrackingSnapshot?
    private var _calibration: CalibrationProgress?
    private var _calibrationEnd: Double?
    private var _modeSwitches = 0
    var start = 0.0
    var calibrationStart: Double?

    var records: [Record] { lock.withLock { _records } }
    var lastSnapshot: LiveTrackingSnapshot? { lock.withLock { _last } }
    var lastCalibration: CalibrationProgress? { lock.withLock { _calibration } }
    var calibrationEnd: Double? { lock.withLock { _calibrationEnd } }
    var modeSwitches: Int { lock.withLock { _modeSwitches } }

    func pushedA(stamp: Double) { lock.withLock { stamps.append(stamp) } }

    /** ok false: Sender hat das Bild ausgelassen (keine Verbindung oder Stau) */
    func sent(_ frame: LiveFrameInput, ok: Bool) {
        let now = Clock.now
        lock.withLock {
            let stamp = stamps.isEmpty ? now : stamps.removeFirst()
            _records.append(Record(frame: frame, stamp: stamp, sentAt: now, ok: ok))
        }
    }

    func snapshot(_ s: LiveTrackingSnapshot) {
        lock.withLock {
            if let i = _records.indices.last {
                if i > 0, _records[i - 1].mode != s.mode { _modeSwitches += 1 }
                _records[i].mode = s.mode
                _records[i].nTri = s.nTri
            }
            _last = s
            if let c = s.calibration, c != _calibration {
                _calibration = c
                if case .done = c { _calibrationEnd = Clock.now }
                if case .failed = c { _calibrationEnd = Clock.now }
            }
        }
    }
}

/** Gibt die Bilder an den echten LiveSender weiter und merkt sich, was rausging. */
private final class RecordingSink: LiveFrameSink, @unchecked Sendable {
    private let sender: LiveSender
    private let log: Log
    init(_ sender: LiveSender, log: Log) {
        self.sender = sender
        self.log = log
    }

    func send(_ frame: LiveFrameInput, meta: StageMeta?) -> Bool {
        let ok = sender.send(frame, meta: meta)
        log.sent(frame, ok: ok)
        return ok
    }
}
