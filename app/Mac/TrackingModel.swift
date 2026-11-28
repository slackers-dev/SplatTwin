import AppKit
import Combine
import Foundation
import SplattwinKit

// Live-Tracking in der App (Entscheidung 0012): Livebilder der Kameras A und B -> je eine Vision-Erkennung
// (parallel, eigene Warteschlangen) -> LiveTrackingSession (Tracker auf eigener serieller Warteschlange,
// nicht auf dem MainActor) -> LiveSender an den Server. Chrome zeigt nur noch die Buehne (live.html).

/// Was sich pro Bild aendert: eigenes Objekt, damit nur Livebild und Status neu zeichnen.
@MainActor
final class TrackingLive: ObservableObject {
    @Published var snapshot = LiveTrackingSnapshot()
}

/// Laufende Schachbrett-Kalibrierung einer Kamera.
struct ChessboardRun: Equatable {
    var cam: TrackCamera
    var count = 0
    var hint = "Warte auf das erste Bild …"
    /// gefundene Ecken aller uebernommenen Ansichten (0..1)
    var corners: [[Double]] = []
    var computing = false
}

/// Neuestes Livebild einer Kamera, von einem beliebigen Strang geschrieben.
private final class LatestJPEG: @unchecked Sendable {
    private let lock = NSLock()
    private var data: Data?
    func set(_ d: Data) { lock.withLock { data = d } }
    func take() -> Data? { lock.withLock { defer { data = nil }; return data } }
}

/// Laesst hoechstens einen Durchgang gleichzeitig zu.
private final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var busy = false
    func enter() -> Bool { lock.withLock { busy ? false : { busy = true; return true }() } }
    func leave() { lock.withLock { busy = false } }
}

/// Was die Bild-Rueckrufe (Netz-Strang) wissen muessen.
private final class Wants: @unchecked Sendable {
    private let lock = NSLock()
    private var _hands = true
    private var _face = true
    var hands: Bool { lock.withLock { _hands } }
    var face: Bool { lock.withLock { _face } }
    func set(hands: Bool, face: Bool) { lock.withLock { _hands = hands; _face = face } }
}

@MainActor
final class TrackingModel: ObservableObject {
    // Auswahl und Einstellungen (in UserDefaults gemerkt)
    @Published var cameraA: String? { didSet { defaults.set(cameraA, forKey: "tracking.cameraA"); cameraChanged() } }
    @Published var cameraB: String? { didSet { defaults.set(cameraB, forKey: "tracking.cameraB"); cameraChanged() } }
    @Published var settings: LiveTrackingSettings { didSet { settingsChanged() } }
    @Published var slot: LiveSlot { didSet { defaults.set(slot.rawValue, forKey: "tracking.slot"); sender.setSlot(slot) } }
    @Published var name: String { didSet { defaults.set(name, forKey: "tracking.name"); metaChanged() } }
    @Published var run: String { didSet { defaults.set(run, forKey: "tracking.run"); metaChanged() } }
    @Published var sending: Bool { didSet { defaults.set(sending, forKey: "tracking.sending"); sendingChanged() } }

    // Zustand
    @Published private(set) var running = false
    @Published private(set) var senderStatus = ""
    @Published private(set) var stereo: SavedStereo?
    @Published private(set) var stereoNote: String?
    @Published private(set) var calibrating = false
    @Published private(set) var intrinsicsA: LensIntrinsics?
    @Published private(set) var intrinsicsB: LensIntrinsics?
    @Published var chessboard: ChessboardRun?
    @Published var message: String?

    let live = TrackingLive()

    private let hub: Hub
    private let defaults = UserDefaults.standard
    private let store = TrackingStore()
    private let sender: LiveSender
    private let session: LiveTrackingSession
    private let wants = Wants()
    private var detectors: [TrackCamera: VisionPoseDetector] = [:]
    private var taps: [TrackCamera: (camera: RemoteCamera, id: UUID)] = [:]
    private var chessTap: (camera: RemoteCamera, id: UUID)?
    private var chessTask: Task<Void, Never>?
    private var timer: Timer?

    // Von der App
    var pausePose: (Bool) -> Void = { _ in }
    var ensureServer: () async -> Bool = { true }
    var baseline: () -> Double = { 0 }
    var projectDir: () -> URL = { FileManager.default.homeDirectoryForCurrentUser }

    init(hub: Hub) {
        self.hub = hub
        cameraA = defaults.string(forKey: "tracking.cameraA")
        cameraB = defaults.string(forKey: "tracking.cameraB")
        settings = TrackingStore().settings ?? LiveTrackingSettings()
        slot = LiveSlot(rawValue: defaults.string(forKey: "tracking.slot") ?? "") ?? .a
        name = defaults.string(forKey: "tracking.name") ?? ""
        run = defaults.string(forKey: "tracking.run") ?? ""
        sending = defaults.object(forKey: "tracking.sending") as? Bool ?? true
        stereo = TrackingStore().stereo

        let status = Box()
        sender = LiveSender { text in Task { @MainActor in status.model?.senderStatus = text } }
        session = LiveTrackingSession(sink: sender)
        status.model = self

        let live = live, gate = Gate()
        session.onSnapshot = { [weak self] snap in
            // Hoechstens ein Snapshot unterwegs zum MainActor: die Oberflaeche staut sonst bei vielen Bildern.
            guard gate.enter() else { return }
            Task { @MainActor in
                gate.leave()
                guard let self, self.running else { return }
                live.snapshot = snap
                self.calibrationFinished(snap.calibration)
            }
        }
        session.onCalibrated = { [weak self] result in
            Task { @MainActor in self?.calibrated(result) }
        }
        session.update(settings: effective)
        wants.set(hands: settings.track.fingers, face: settings.track.face)
        metaChanged()

        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    /// Schwacher Verweis fuer den Rueckruf des Senders, der vor `self` entsteht.
    private final class Box: @unchecked Sendable { weak var model: TrackingModel? }

    // MARK: Kameras

    var cameras: [RemoteCamera] { hub.cameras }
    var camA: RemoteCamera? { cameras.first { $0.id == cameraA } }
    var camB: RemoteCamera? { cameras.first { $0.id == cameraB } }

    /// Laeufe der Splat-Pipeline (data/runs) fuer die Auswahl «Lauf».
    var runs: [String] {
        let dir = projectDir().appendingPathComponent("data/runs")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return names.filter { !$0.hasPrefix("_") && !$0.hasPrefix(".") }.sorted()
    }

    /// Kameradaten: Schachbrett (gleiches Seitenverhaeltnis), sonst vom Geraet, sonst nil (Oeffnungswinkel).
    func intrinsics(of camera: RemoteCamera?) -> LensIntrinsics? {
        guard let camera else { return nil }
        let status = camera.status
        let width = status?.width ?? camera.stats.width, height = status?.height ?? camera.stats.height
        let device = status?.intrinsics.flatMap { k in width > 0 && height > 0 ? LensIntrinsics(k, width: width, height: height) : nil }
        if let board = store.chessboard(for: camera.id) {
            let aspect = height > 0 ? Double(width) / Double(height) : 0
            if aspect == 0 || abs(Double(board.width) / Double(max(board.height, 1)) - aspect) < 0.01 { return board }
        }
        return device
    }

    private func cameraChanged() {
        guard running else { return syncStereo() }
        // Andere Kamera waehrend des Trackings: neu verbinden.
        attachTaps()
        session.reset()
        syncIntrinsics()
    }

    // MARK: Start und Stopp

    func start() {
        guard !running else { return }
        guard let a = camA, a.isConnected else { message = "Kamera A wählen und verbinden."; return }
        if let b = camB, b.id == a.id { message = "Kamera B muss eine andere Kamera sein als A."; return }
        running = true
        pausePose(true)
        session.reset()
        session.setBaseline(baseline())
        syncIntrinsics()
        attachTaps()
        sendingChanged()
        Task {
            if sending, !(await ensureServer()) {
                message = "Der Server läuft nicht: die Bühne bekommt keine Bilder. Im Projektordner «make serve» starten."
            }
        }
    }

    func stop() {
        guard running else { return }
        running = false
        cancelCalibration()
        detachTaps()
        sender.stop()
        session.reset()
        live.snapshot = LiveTrackingSnapshot()
        pausePose(false)
    }

    private func attachTaps() {
        detachTaps()
        for (cam, camera) in [(TrackCamera.a, camA), (.b, camB)] {
            guard let camera else { continue }
            let detector = detectors[cam] ?? VisionPoseDetector(label: cam.rawValue)
            detectors[cam] = detector
            let session = session, wants = wants
            let id = camera.frames.add { _, jpeg, hubTime in
                // hubTime: Aufnahmezeit auf der Mac-Uhr (Uhrabgleich mit dem Geraet)
                detector.submit(jpeg: jpeg, stamp: hubTime, wantHands: wants.hands, wantFace: cam == .a && wants.face) { frame in
                    if cam == .a { session.pushA(frame) } else { session.pushB(frame) }
                }
            }
            taps[cam] = (camera, id)
        }
    }

    private func detachTaps() {
        for (_, tap) in taps { tap.camera.frames.remove(tap.id) }
        taps = [:]
    }

    // MARK: Einstellungen

    private func settingsChanged() {
        store.settings = settings
        session.update(settings: effective)
        wants.set(hands: settings.track.fingers, face: settings.track.face)
    }

    /// Ohne Filter auch ohne Glaettung, wie das Haekchen «Kalman-Filter» auf tracking.html.
    private var effective: LiveTrackingSettings {
        var s = settings
        if !s.output.useFilter { s.track.smoothing = 0 }
        return s
    }

    private func metaChanged() {
        session.update(meta: StageMeta(name: String(name.prefix(24)), run: run))
    }

    private func sendingChanged() {
        session.setSending(sending)
        if running && sending {
            if !sender.isRunning { sender.start(slot: slot) }
        } else {
            sender.stop()
            senderStatus = ""
        }
    }

    func recenter() { session.recenter() }

    func resetSettings() { settings = LiveTrackingSettings() }

    // MARK: Kameradaten und Stereo

    private func tick() {
        guard running else { return }
        syncIntrinsics()
        session.setBaseline(baseline())
        // Getrennte Kamera wieder verbunden: neuer Bild-Rueckruf am neuen Objekt
        for (cam, camera) in [(TrackCamera.a, camA), (.b, camB)] where taps[cam]?.camera !== camera {
            attachTaps()
            break
        }
    }

    private func syncIntrinsics() {
        let ka = intrinsics(of: camA), kb = intrinsics(of: camB)
        if ka != intrinsicsA || intrinsicsA == nil { session.setIntrinsics(.a, ka) }
        if kb != intrinsicsB || intrinsicsB == nil { session.setIntrinsics(.b, kb) }
        intrinsicsA = ka
        intrinsicsB = kb
        syncStereo()
    }

    /// Gespeicherte Stereo-Kalibrierung verwenden, wenn sie zu den Kameras passt, sonst eine Kamera.
    private func syncStereo() {
        guard let saved = store.stereo else {
            stereo = nil
            session.setStereo(nil)
            return
        }
        guard let a = cameraA, let b = cameraB else {
            stereo = nil
            stereoNote = nil
            session.setStereo(nil)
            return
        }
        let ka = intrinsics(of: camA), kb = intrinsics(of: camB)
        // Vor dem ersten Status einer Kamera nicht verwerfen: die Daten kommen gleich.
        let unknown = (camA?.status == nil) || (camB?.status == nil)
        if saved.matches(cameraA: a, cameraB: b, intrinsicsA: ka, intrinsicsB: kb) || unknown && saved.cameraA == a && saved.cameraB == b {
            if stereo != saved { session.setStereo(saved.pose) }
            stereo = saved
            stereoNote = nil
        } else {
            if stereo != nil { session.setStereo(nil) }
            stereo = nil
            stereoNote = saved.cameraA == a && saved.cameraB == b
                ? "Kameradaten geändert (Linse, Format oder Ausrichtung): bitte Stereo neu kalibrieren."
                : "Die gespeicherte Kalibrierung gehört zu anderen Kameras."
        }
    }

    func startCalibration() {
        guard running else { message = "Zuerst das Tracking starten."; return }
        guard camB != nil else { message = "Für Stereo braucht es Kamera B."; return }
        calibrating = true
        session.startCalibration()
    }

    func cancelCalibration() {
        guard calibrating else { return }
        calibrating = false
        session.cancelCalibration()
        // startCalibration hat die Stereo-Pose im Tracker geloescht: die gespeicherte wieder einsetzen.
        session.setStereo(stereo?.pose)
    }

    private func calibrated(_ result: StereoCalibration) {
        calibrating = false
        guard let a = cameraA, let b = cameraB else { return }
        let saved = SavedStereo(result, cameraA: a, cameraB: b, intrinsicsA: intrinsics(of: camA), intrinsicsB: intrinsics(of: camB))
        store.stereo = saved
        stereo = saved
        stereoNote = nil
    }

    /// Stand der Kalibrierung aus dem letzten Snapshot: fehlgeschlagen beendet das Sammeln (fertig kommt ueber onCalibrated).
    private func calibrationFinished(_ progress: CalibrationProgress?) {
        guard calibrating, let progress else { return }
        if case .failed = progress {
            calibrating = false
            session.setStereo(stereo?.pose) // die bisherige Kalibrierung gilt weiter
        }
    }

    func forgetStereo() {
        store.stereo = nil
        stereo = nil
        stereoNote = nil
        session.setStereo(nil)
    }

    // MARK: Schachbrett

    func startChessboard(_ cam: TrackCamera) {
        guard chessboard == nil else { return }
        guard let camera = cam == .a ? camA : camB, camera.isConnected else {
            message = "Kamera \(cam.rawValue) wählen und verbinden."
            return
        }
        let latest = LatestJPEG()
        chessTap = (camera, camera.frames.add { _, jpeg, _ in latest.set(jpeg) })
        chessboard = ChessboardRun(cam: cam)
        let cameraID = camera.id
        chessTask = Task { [weak self] in
            let client = ChessboardClient()
            guard await self?.ensureServer() ?? false else {
                self?.endChessboard("Der Server läuft nicht. Im Projektordner «make serve» starten.")
                return
            }
            var first = true
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(ChessboardClient.interval * 1e9))
                guard let jpeg = latest.take() else { continue }
                do {
                    let view = try await client.post(cam: cam, jpeg: jpeg, reset: first)
                    first = false
                    guard let self, !Task.isCancelled, var run = self.chessboard else { return }
                    run.count = view.count
                    run.corners += view.corners ?? []
                    run.hint = !view.found ? "Brett nicht erkannt" : view.accepted ? "übernommen" : "erkannt, bitte weiterbewegen"
                    self.chessboard = run
                    if view.count >= ChessboardClient.views {
                        run.computing = true
                        run.hint = "Rechne …"
                        self.chessboard = run
                        let k = try await client.calibrate(cam: cam)
                        self.store.setChessboard(k.lens, for: cameraID)
                        let rms = k.rms.map { String(format: ", Fehler %.2f px", $0) } ?? ""
                        self.endChessboard("Kamera \(cam.rawValue) kalibriert: \(String(format: "%.0f° × %.0f°", k.fovX, k.fovY))\(rms). Danach Stereo neu kalibrieren.")
                        self.syncIntrinsics()
                        return
                    }
                } catch {
                    self?.endChessboard("Kalibrierung abgebrochen: \(error.localizedDescription)")
                    return
                }
            }
        }
    }

    func cancelChessboard() {
        endChessboard(nil)
    }

    private func endChessboard(_ text: String?) {
        chessTask?.cancel()
        chessTask = nil
        if let tap = chessTap { tap.camera.frames.remove(tap.id) }
        chessTap = nil
        chessboard = nil
        if let text { message = text }
    }

    func clearChessboard(_ cam: TrackCamera) {
        guard let camera = cam == .a ? camA : camB else { return }
        store.setChessboard(nil, for: camera.id)
        syncIntrinsics()
    }

    func hasChessboard(_ cam: TrackCamera) -> Bool {
        guard let camera = cam == .a ? camA : camB else { return false }
        return store.chessboard(for: camera.id) != nil
    }

    // MARK: Bühne

    func openStage() {
        Task {
            guard await ensureServer() else {
                message = "Der Server lässt sich nicht starten. Im Projektordner «make serve» ausführen."
                return
            }
            if let url = URL(string: "http://127.0.0.1:8931/live.html") { NSWorkspace.shared.open(url) }
        }
    }
}

private extension ChessboardIntrinsics {
    var fovX: Double { 2 * atan(0.5 / fx) * 180 / .pi }
    var fovY: Double { 2 * atan(0.5 / fy) * 180 / .pi }
}
