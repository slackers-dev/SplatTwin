import AppKit
import Combine
import Foundation
import SplattwinKit

// Live-Tracking in der App (Entscheidung 0012): Livebilder der Kamera -> Erkennung (eigene Warteschlange)
// -> LiveTrackingSession (Tracker auf eigener serieller Warteschlange, nicht auf dem MainActor)
// -> LiveSender an den Server. Der Browser zeigt nur die Buehne (live.html).

/// Was sich pro Bild aendert: eigenes Objekt, damit nur Livebild und Status neu zeichnen.
@MainActor
final class TrackingLive: ObservableObject {
    @Published var snapshot = LiveTrackingSnapshot()
}

/// Laufende Schachbrett-Kalibrierung der Kamera.
struct ChessboardRun: Equatable {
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
    private var _gvhmr = false
    var gvhmr: Bool { lock.withLock { _gvhmr } }
    func set(gvhmr: Bool) { lock.withLock { _gvhmr = gvhmr } }
}

/// Generation der Bild-Rueckrufe: nach einem Kamerawechsel kommen Ergebnisse der alten Kamera, die noch in der
/// Erkennung steckten, nicht mehr in den Tracker. Pruefen und Einreihen geschehen unter derselben Sperre wie das
/// Hochzaehlen, damit nichts Altes nach dem `reset` der Sitzung eingereiht wird.
private final class Generation: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func next() -> Int { lock.withLock { value += 1; return value } }
    func run(_ generation: Int, _ body: () -> Void) { lock.withLock { if generation == value { body() } } }
}

@MainActor
final class TrackingModel: ObservableObject {
    // Auswahl und Einstellungen (in UserDefaults gemerkt)
    @Published var cameraID: String? {
        didSet { defaults.set(cameraID, forKey: "tracking.camera"); cameraChanged() }
    }
    @Published var settings: LiveTrackingSettings { didSet { settingsChanged() } }
    @Published var slot: LiveSlot { didSet { defaults.set(slot.rawValue, forKey: "tracking.slot"); sender.setSlot(slot) } }
    @Published var name: String { didSet { defaults.set(name, forKey: "tracking.name"); metaChanged() } }
    @Published var run: String { didSet { defaults.set(run, forKey: "tracking.run"); metaChanged() } }
    @Published var sending: Bool { didSet { defaults.set(sending, forKey: "tracking.sending"); sendingChanged() } }
    /// Adresse des Servers mit der Buehne; leer = dieser Rechner. Fuer einen Server auf einem anderen Rechner
    /// die Presenter-Adresse (beginnt mit «present.»), dazu das Passwort des Platzes.
    @Published var server: String { didSet { defaults.set(server, forKey: "tracking.server"); serverChanged() } }
    /// Passwort des Platzes fuer die Anmeldung als Presenter. Wird nicht gespeichert.
    @Published var password = "" { didSet { serverChanged() } }
    /// Staerke des gelernten Posen-Priors (0 = aus, 1 = stark)
    @Published var priorStrength: Double {
        didSet { defaults.set(priorStrength, forKey: "tracking.priorStrength"); session.setPriorStrength(priorStrength) }
    }

    /// Woher der Koerper kommt: MediaPipe oder GVHMR auf dem Pod (Entscheidung 0017). Haende und Gesicht
    /// bleiben immer von MediaPipe.
    @Published var bodySource: BodySource {
        didSet { defaults.set(bodySource.rawValue, forKey: "tracking.body"); bodyChanged() }
    }
    /// Adresse des GVHMR-Servers, leer = ws://127.0.0.1:8765 (SSH-Tunnel, scripts/pod-do/gvhmr_tunnel.py)
    @Published var gvhmrServer: String { didSet { defaults.set(gvhmrServer, forKey: "tracking.gvhmrServer"); gvhmrChanged() } }
    /// Verzoegerung in Bildern, die GVHMR in die Zukunft schauen darf
    @Published var gvhmrDelay: Int { didSet { defaults.set(gvhmrDelay, forKey: "tracking.gvhmrDelay"); gvhmrChanged() } }
    @Published private(set) var gvhmrStatus = "aus"

    // Zustand
    @Published private(set) var running = false
    @Published private(set) var senderStatus = ""
    @Published private(set) var lens: LensIntrinsics?
    @Published var chessboard: ChessboardRun?
    @Published var message: String?
    /// Hinweis, wenn die Koerpererkennung nicht rechnet (Modell fehlt oder laedt nicht)
    @Published private(set) var detectionNote: String?
    /// Laeufe der Splat-Pipeline (data/runs) fuer die Auswahl «Lauf», siehe `refreshRuns`.
    @Published private(set) var runs: [String] = []

    let live = TrackingLive()

    private let hub: Hub
    private let defaults = UserDefaults.standard
    private let store = TrackingStore()
    private let sender: LiveSender
    private let session: LiveTrackingSession
    private let wants = Wants()
    private let gvhmrClient = GvhmrClient()
    private let generation = Generation()
    private var tap: (camera: RemoteCamera, id: UUID)?
    private var detector: CameraPoseDetector?
    private var chessTap: (camera: RemoteCamera, id: UUID)?
    private var chessTask: Task<Void, Never>?
    /// Kennung des laufenden Schachbrett-Laufs: ein spaeter Rueckruf eines alten Laufs beendet den neuen nicht.
    private var chessRun: UUID?
    private var timer: Timer?

    // Von der App
    /// Das Tracking wurde gestartet oder gestoppt.
    var runningChanged: () -> Void = {}
    var ensureServer: () async -> Bool = { true }
    var projectDir: () -> URL = { FileManager.default.homeDirectoryForCurrentUser }
    /// Kamera fuer das Tracking einstellen (Handy: 0,5x, Mac-Kamera: 4:3), siehe AppModel.prepareForTracking
    var prepareCamera: (RemoteCamera) -> Void = { _ in }

    init(hub: Hub) {
        self.hub = hub
        cameraID = defaults.string(forKey: "tracking.camera")
        settings = TrackingStore().settings ?? LiveTrackingSettings()
        slot = LiveSlot(rawValue: defaults.string(forKey: "tracking.slot") ?? "") ?? .a
        name = defaults.string(forKey: "tracking.name") ?? ""
        run = defaults.string(forKey: "tracking.run") ?? ""
        sending = defaults.object(forKey: "tracking.sending") as? Bool ?? true
        let storedServer = defaults.string(forKey: "tracking.server") ?? ""
        server = storedServer
        priorStrength = defaults.object(forKey: "tracking.priorStrength") as? Double ?? 0.5
        // frueher nur «GVHMR an/aus» (tracking.gvhmr)
        bodySource = BodySource(rawValue: defaults.string(forKey: "tracking.body") ?? "")
            ?? (defaults.bool(forKey: "tracking.gvhmr") ? .gvhmr : .mediapipe)
        gvhmrServer = defaults.string(forKey: "tracking.gvhmrServer") ?? ""
        gvhmrDelay = defaults.object(forKey: "tracking.gvhmrDelay") as? Int ?? 10

        let status = Box()
        sender = LiveSender(server: Self.serverURL(storedServer)) { text in Task { @MainActor in status.model?.senderStatus = text } }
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
            }
        }
        session.update(settings: effective)
        session.setPriorStrength(priorStrength)
        wants.set(hands: settings.track.fingers, face: settings.track.face)
        metaChanged()
        let session = session
        gvhmrClient.onPose = { session.pushRemote($0) }
        gvhmrClient.onStatus = { [weak self] text in Task { @MainActor in self?.gvhmrStatus = text } }

        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    /// Schwacher Verweis fuer den Rueckruf des Senders, der vor `self` entsteht.
    private final class Box: @unchecked Sendable { weak var model: TrackingModel? }

    // MARK: Kameras

    var cameras: [RemoteCamera] { hub.cameras }
    var camera: RemoteCamera? { cameras.first { $0.id == cameraID } }

    /// Ordner in data/runs neu einlesen. Nur Namen, die der Server als Lauf annimmt (stage-meta.schema.json),
    /// sonst verwirft er die Metadaten still und die Buehne zeigt weiter den alten Splat.
    func refreshRuns() {
        let dir = projectDir().appendingPathComponent("data/runs")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        let list = names.filter { name in
            var isDir: ObjCBool = false
            return !name.hasPrefix("_") && Self.isValidRun(name)
                && FileManager.default.fileExists(atPath: dir.appendingPathComponent(name).path, isDirectory: &isDir)
                && isDir.boolValue
        }.sorted()
        if list != runs { runs = list }
    }

    /// Wie `^[\w-]{1,60}$` in Python: Buchstaben, Ziffern, `_` und `-`, hoechstens 60 Zeichen (Codepunkte).
    static func isValidRun(_ name: String) -> Bool {
        let scalars = name.unicodeScalars
        guard (1...60).contains(scalars.count) else { return false }
        return scalars.allSatisfy { c in
            if c == "_" || c == "-" { return true }
            switch c.properties.generalCategory {
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
                 .decimalNumber, .letterNumber, .otherNumber: return true
            default: return false
            }
        }
    }

    /// Name fuer die Buehne wie im Web (`trim().slice(0, 24)`), gezaehlt in Codepunkten wie das Schema.
    static func stageName(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        scalars.append(contentsOf: text.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.prefix(24))
        return String(scalars)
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
        guard running else { return }
        // Andere Kamera waehrend des Trackings: neu verbinden.
        attachTap()
        session.reset()
        syncIntrinsics()
    }

    // MARK: Server

    /// Adresse aus dem Eingabefeld: leer = dieser Rechner; ohne «http://» gilt https, ausser auf diesem Rechner.
    static func serverURL(_ text: String) -> URL {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return LiveSender.defaultServer }
        if trimmed.contains("://") { return URL(string: trimmed) ?? LiveSender.defaultServer }
        let local = trimmed.hasPrefix("127.") || trimmed.hasPrefix("localhost") || trimmed.contains(".localhost")
        return URL(string: (local ? "http://" : "https://") + trimmed) ?? LiveSender.defaultServer
    }

    var serverURL: URL { Self.serverURL(server) }
    /// Laeuft die Buehne auf einem anderen Rechner? Dann meldet sich die App als Presenter an.
    var isRemote: Bool { !LiveSender.isLocal(serverURL) }

    private func serverChanged() {
        sender.server = serverURL
        sender.password = isRemote ? password : ""
    }

    // MARK: Start und Stopp

    func start() {
        guard !running else { return }
        guard let camera, camera.isConnected else { message = "Kamera wählen und verbinden."; return }
        guard landmarkerModel() != nil else { message = detectionNote; return }
        running = true
        prepareCamera(camera)
        runningChanged()
        refreshRuns()
        session.reset()
        syncIntrinsics()
        attachTap()
        bodyChanged()
        sendingChanged()
        Task {
            // Den Server auf diesem Rechner startet die App selbst, einen anderen nicht.
            if sending, !isRemote, !(await ensureServer()) {
                message = "Der Server läuft nicht: die Bühne bekommt keine Bilder. Im Projektordner «make serve» starten."
            }
        }
    }

    func stop() {
        guard running else { return }
        running = false
        detachTap()
        gvhmrClient.stop()
        session.setBodySource(.mediapipe)
        sender.stop()
        session.reset()
        live.snapshot = LiveTrackingSnapshot()
        runningChanged()
    }

    private func attachTap() {
        detachTap()
        // Neue Generation: Ergebnisse, die noch vom alten Tap unterwegs sind, werden verworfen.
        let current = generation.next(), generation = generation
        detector = nil
        guard let model = landmarkerModel(), let camera else { return }
        // Bei jedem Anhaengen ein neuer Detektor: Ausschnitt und Glaettung der alten Kamera bzw. der alten
        // Verbindung gelten fuer die neue nicht.
        let detector = CameraPoseDetector(label: "A", options: .init(landmarkerModel: model))
        self.detector = detector
        let session = session, wants = wants, gvhmrClient = gvhmrClient
        let id = camera.frames.add { _, jpeg, hubTime in
            // hubTime: Aufnahmezeit auf der Mac-Uhr (Uhrabgleich mit dem Geraet)
            detector.submit(jpeg: jpeg, stamp: hubTime, wantHands: wants.hands, wantFace: wants.face) { frame in
                // Ausschnitt an GVHMR, bevor das Bild in der Sitzung auf den Koerper wartet
                if wants.gvhmr { gvhmrClient.submit(jpeg: jpeg, frame: frame) }
                generation.run(current) { session.push(frame) }
            }
        }
        tap = (camera, id)
    }

    /// Modell der Koerpererkennung im Projektordner; nil, wenn es fehlt (dann ein Hinweis).
    private func landmarkerModel() -> URL? {
        let url = projectDir().appendingPathComponent(MediaPipeLandmarker.defaultModelPath)
        guard FileManager.default.fileExists(atPath: url.path) else {
            detectionNote = "Modell der Körpererkennung fehlt (\(MediaPipeLandmarker.defaultModelPath)): "
                + "siehe scripts/mediapipe-coreml/README.md."
            return nil
        }
        detectionNote = nil
        return url
    }

    private func detachTap() {
        if let tap { tap.camera.frames.remove(tap.id) }
        tap = nil
        _ = generation.next()
    }

    // MARK: Einstellungen

    private func settingsChanged() {
        store.settings = settings
        session.update(settings: effective)
        wants.set(hands: settings.track.fingers, face: settings.track.face)
    }

    /// Ohne Filter auch ohne Glaettung, wie frueher das Haekchen «Kalman-Filter» im Browser-Prototyp.
    private var effective: LiveTrackingSettings {
        var s = settings
        if !s.output.useFilter { s.track.smoothing = 0 }
        return s
    }

    private func metaChanged() {
        // Ungueltiger Lauf (alter Wert, Ordner umbenannt): nur Roboter statt still abgelehnter Metadaten.
        session.update(meta: StageMeta(name: Self.stageName(name), run: Self.isValidRun(run) ? run : ""))
        session.setBodyModel(bodyModelRatios())
    }

    /// Knochenlaengen des gewaehlten Avatars (rig.json des Laufs) fuer die Koerperregeln; nil = Roboter
    /// oder kein Rig, dann lernt der Tracker die Laengen an der Person.
    private func bodyModelRatios() -> [Bone: Double]? {
        guard Self.isValidRun(run), !run.isEmpty else { return nil }
        let url = projectDir().appendingPathComponent("data/runs").appendingPathComponent(run).appendingPathComponent("rig.json")
        struct Rig: Decodable { var joints: [String: [Double]] }
        guard let data = try? Data(contentsOf: url), let rig = try? JSONDecoder().decode(Rig.self, from: data) else { return nil }
        return BodyProportions.ratios(rig: rig.joints)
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

    /// Quelle des Koerpers umschalten. Nur waehrend das Tracking laeuft, sonst rechnet die Sitzung mit MediaPipe.
    private func bodyChanged() {
        session.setBodySource(running ? bodySource : .mediapipe)
        gvhmrChanged()
    }

    /// GVHMR ein- oder ausschalten bzw. neu verbinden (Adresse, Verzoegerung).
    private func gvhmrChanged() {
        let on = bodySource == .gvhmr && running
        wants.set(gvhmr: on)
        if on { gvhmrClient.start(base: gvhmrServer, delay: gvhmrDelay) } else { gvhmrClient.stop() }
    }

    // MARK: Kameradaten

    private func tick() {
        guard running else { return }
        if let error = detector?.landmarkerError, detectionNote != error {
            detectionNote = error
        }
        syncIntrinsics()
        // Getrennte Kamera wieder verbunden: neuer Bild-Rueckruf am neuen Objekt
        if tap?.camera !== camera { attachTap() }
    }

    private func syncIntrinsics() {
        let k = intrinsics(of: camera)
        if k != lens || lens == nil { session.setIntrinsics(k) }
        // Nur bei echter Aenderung zuweisen: @Published meldet auch gleiche Werte, und tick() laeuft jede Sekunde.
        if k != lens { lens = k }
    }

    // MARK: Schachbrett

    func startChessboard() {
        guard chessboard == nil else { return }
        guard let camera, camera.isConnected else {
            message = "Kamera wählen und verbinden."
            return
        }
        let latest = LatestJPEG()
        chessTap = (camera, camera.frames.add { _, jpeg, _ in latest.set(jpeg) })
        chessboard = ChessboardRun()
        let cameraID = camera.id, runID = UUID()
        chessRun = runID
        chessTask = Task { [weak self] in
            let client = ChessboardClient()
            guard await self?.ensureServer() ?? false else {
                if !Task.isCancelled { self?.endChessboard("Der Server läuft nicht. Im Projektordner «make serve» starten.", run: runID) }
                return
            }
            var first = true
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(ChessboardClient.interval * 1e9))
                guard let jpeg = latest.take() else { continue }
                do {
                    let view = try await client.post(jpeg: jpeg, reset: first)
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
                        let k = try await client.calibrate()
                        guard !Task.isCancelled, self.chessRun == runID else { return }
                        self.store.setChessboard(k.lens, for: cameraID)
                        let rms = k.rms.map { String(format: ", Fehler %.2f px", $0) } ?? ""
                        self.endChessboard("Kamera kalibriert: \(String(format: "%.0f° × %.0f°", k.fovX, k.fovY))\(rms).", run: runID)
                        self.syncIntrinsics()
                        return
                    }
                } catch {
                    // Ein eigener Abbruch bricht die laufende Anfrage ab: kein Fehlertext, den naechsten Lauf nicht beenden.
                    guard !Task.isCancelled else { return }
                    self?.endChessboard("Kalibrierung abgebrochen: \(error.localizedDescription)", run: runID)
                    return
                }
            }
        }
    }

    func cancelChessboard() {
        endChessboard(nil)
    }

    /// run: nur diesen Lauf beenden (Rueckruf aus der Task), nil = den laufenden.
    private func endChessboard(_ text: String?, run: UUID? = nil) {
        if let run, run != chessRun { return }
        chessRun = nil
        chessTask?.cancel()
        chessTask = nil
        if let tap = chessTap { tap.camera.frames.remove(tap.id) }
        chessTap = nil
        chessboard = nil
        if let text { message = text }
    }

    func clearChessboard() {
        guard let camera else { return }
        store.setChessboard(nil, for: camera.id)
        syncIntrinsics()
    }

    var hasChessboard: Bool {
        guard let camera else { return false }
        return store.chessboard(for: camera.id) != nil
    }

    // MARK: Bühne

    func openStage() {
        Task {
            if !isRemote, !(await ensureServer()) {
                message = "Der Server lässt sich nicht starten. Im Projektordner «make serve» ausführen."
                return
            }
            NSWorkspace.shared.open(serverURL.appendingPathComponent("live.html"))
        }
    }
}

private extension ChessboardIntrinsics {
    var fovX: Double { 2 * atan(0.5 / fx) * 180 / .pi }
    var fovY: Double { 2 * atan(0.5 / fy) * 180 / .pi }
}
