import AppKit
import AVFoundation
import Combine
import SplattwinKit

/// Gespeicherter Aufbau: Einstellungen aller Kameras und der gemessene Kameraabstand (M-20).
struct Setup: Codable, Identifiable, Equatable {
    var id: String { name }
    var name: String
    var configs: [String: CameraConfig]
    var baseline: Double
    var main: String?
}

struct CaptureSummary: Equatable {
    var name: String
    var lines: [String]
    var notes: [String]
}

/// Koerper und Gesicht sind getrennte Aufnahmen: fuer das Gesicht setzt man sich bequem nah an die Kamera.
enum CaptureMode: String, CaseIterable, Identifiable {
    case body = "Körper", face = "Gesicht"
    var id: String { rawValue }
}

/// Woher die Ansagen kommen (H-13).
enum Announce: String, CaseIterable, Identifiable {
    case mac = "Mac", phone = "Handy", both = "Beide"
    var id: String { rawValue }
}

enum RunState: Equatable {
    case idle, starting, running
    case saving(String)
    case finished(CaptureSummary)
    case failed(String)

    var isActive: Bool {
        switch self {
        case .starting, .running, .saving: return true
        default: return false
        }
    }
}

@MainActor
final class AppModel: ObservableObject {
    let hub = Hub()
    let pose = CapturePose()
    /// Live-Tracking in der App (Entscheidung 0012)
    let tracking: TrackingModel

    // Projekt
    @Published var projectDir: URL { didSet { defaults.set(projectDir.path, forKey: "projectDir"); refreshCaptures(); syncPose() } }
    var store: CaptureStore { CaptureStore(project: projectDir) }

    // Kameras
    @Published var poses: [String: PoseObservation] = [:]
    @Published var poseReady = false
    @Published var poseError: String?
    /// Gezeigte Seite der App.
    @Published var section: Pane = .cameras { didSet { if (section == .capture) != (oldValue == .capture) { syncPose() } } }
    /// Ist die Seite «Aufnahme» zu sehen? Nur dann (und waehrend einer Aufnahme) rechnet die Koerpererkennung.
    private var captureVisible: Bool { section == .capture }
    @Published var mainCameraID: String? { didSet { defaults.set(mainCameraID, forKey: "mainCamera") } }
    @Published var excluded: Set<String> = []
    @Published var setups: [Setup] = [] { didSet { save(setups, "setups") } }
    @Published var message: String?

    // Aufnahme
    @Published var captureName = CaptureStore.suggestedName()
    @Published var heightCm: Double { didSet { defaults.set(heightCm, forKey: "heightCm") } }
    @Published var options = FlowOptions()
    @Published var mode = CaptureMode.body
    /// Im Modus Gesicht: die Koerper-Aufnahme, auf die der Kopf gesetzt wird.
    @Published var faceBody = ""
    @Published var run = RunState.idle { didSet { if run.isActive != oldValue.isActive { syncPose() } } }
    @Published var phaseTitle = "Bereit"
    @Published var phaseProgress = 0.0
    @Published var phaseGood = false
    @Published var poseStale = false
    /// Beim Start der Aufnahme die Kameras selbst richtig einstellen: Handys auf Hauptkamera, 4K, hochkant,
    /// danach Belichtung, Fokus und Weissabgleich einpendeln lassen und sperren.
    @Published var autoConfigure: Bool { didSet { defaults.set(autoConfigure, forKey: "autoConfigure") } }
    @Published var announce: Announce { didSet { defaults.set(announce.rawValue, forKey: "announce") } }
    /// Laeuft gerade «Einrichten und sperren»?
    @Published var settingUp = false

    // Pipeline und Ablage
    @Published var captures: [CaptureEntry] = []
    @Published var pipelineLog = ""
    @Published var pipelineName: String?
    @Published var pipelineRunning = false
    @Published var reports: [String: QualityReport] = [:]

    // Tracking
    @Published var baseline: Double { didSet { defaults.set(baseline, forKey: "baseline") } }

    private let defaults = UserDefaults.standard
    let runner = PipelineRunner()
    let speaker = AVSpeechSynthesizer()
    var localNodes: [String: CameraNode] = [:]
    private var known: Set<String> = []
    /// Erkennung immer rechnen (Start mit --auto oder --pose-log, ohne dass die Seite «Aufnahme» offen ist).
    var poseAlways = false
    /// Keine Ansagen am Mac (Start mit --stumm, fuer Tests).
    var muted = false
    var bag: Set<AnyCancellable> = []
    var lastConfigs: [String: CameraConfig] = [:]
    var engine: FlowEngine?
    var abortRequested = false
    var faceModel = false
    var lastPhase = PhaseInfo(title: "")
    private let server = LocalServer()
    private var timer: Timer?
    private var activity: NSObjectProtocol?

    init() {
        let bundled = Bundle.main.object(forInfoDictionaryKey: "SplattwinProjectDir") as? String
        let path = defaults.string(forKey: "projectDir") ?? bundled ?? FileManager.default.homeDirectoryForCurrentUser.path
        projectDir = URL(fileURLWithPath: path).standardizedFileURL
        tracking = TrackingModel(hub: hub)
        heightCm = defaults.object(forKey: "heightCm") as? Double ?? 175
        announce = Announce(rawValue: defaults.string(forKey: "announce") ?? "") ?? .mac
        autoConfigure = defaults.object(forKey: "autoConfigure") as? Bool ?? true
        baseline = defaults.double(forKey: "baseline")
        mainCameraID = defaults.string(forKey: "mainCamera")
        setups = load("setups") ?? []
        lastConfigs = load("lastConfigs") ?? [:]

        // Kameras und Koerpererkennung muessen auch laufen, wenn das Fenster nicht vorne ist oder niemand
        // am Mac sitzt (die Person steht waehrend der Aufnahme vor der Kamera): kein App Nap, Bildschirm bleibt an.
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .latencyCritical, .idleDisplaySleepDisabled], reason: "Kameras und Körpererkennung laufen")

        hub.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &bag)
        hub.$cameras.sink { [weak self] in self?.attach($0) }.store(in: &bag)
        hub.startBrowsing()

        pose.onObservation = { [weak self] id, observation in self?.poses[id] = observation }

        // Waehrend des Live-Trackings rechnet die Koerpererkennung der Aufnahme nicht mit.
        tracking.runningChanged = { [weak self] in self?.syncPose() }
        tracking.ensureServer = { [weak self] in await self?.ensureServer() ?? false }
        tracking.baseline = { [weak self] in self?.baseline ?? 0 }
        tracking.projectDir = { [weak self] in self?.projectDir ?? FileManager.default.homeDirectoryForCurrentUser }
        tracking.prepareCamera = { [weak self] camera in self?.prepareForTracking(camera) }

        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        refreshCaptures()
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.server.terminate()
                self?.tracking.terminate()
                self?.runner.cancel()
            }
        }
        handleLaunchArguments()
    }

    // MARK: Koerpererkennung der Aufnahme

    private func attach(_ cameras: [RemoteCamera]) {
        for camera in cameras where !known.contains(camera.id) {
            known.insert(camera.id)
            // Einstellungen vom letzten Mal wiederverwenden (M-20).
            if let config = lastConfigs[camera.id] {
                camera.config = config
                camera.apply()
            }
        }
        for id in known where !cameras.contains(where: { $0.id == id }) {
            known.remove(id)
            poses[id] = nil
        }
        syncPose(cameras)
    }

    /// Koerpererkennung der Aufnahme an- oder abhaengen: sie rechnet nur, solange die Seite «Aufnahme» zu
    /// sehen ist oder eine Aufnahme laeuft, und nie neben dem Live-Tracking.
    func syncPose(_ list: [RemoteCamera]? = nil) {
        let wanted = (captureVisible || run.isActive || poseAlways) && !tracking.running
        let url = projectDir.appendingPathComponent(MediaPipeLandmarker.defaultModelPath)
        let exists = FileManager.default.fileExists(atPath: url.path)
        pose.watch(wanted && exists ? (list ?? cameras) : [], model: exists ? url : nil)
        if !wanted, !poses.isEmpty { poses = [:] }
        let error = exists ? pose.error
            : "Modell der Körpererkennung fehlt (\(MediaPipeLandmarker.defaultModelPath)): siehe scripts/mediapipe-coreml/README.md"
        if poseError != error { poseError = error }
        if poseReady != (error == nil) { poseReady = error == nil }
    }

    private func tick() {
        // Das Modell laedt beim ersten Bild: einen Fehler dabei melden.
        if let error = pose.error, poseError != error {
            poseError = error
            poseReady = false
        }
        if case .saving = run { objectWillChange.send() }
    }

    // MARK: Server und Seiten im Browser (M-14)

    /// Startet den Server (splattwin serve), falls er nicht schon laeuft.
    func ensureServer() async -> Bool {
        await server.ensure(projectDir: projectDir)
    }

    /// Oeffnet eine Seite des Servers auf diesem Rechner, z. B. den Viewer.
    func openPage(_ path: String) {
        Task {
            guard await ensureServer() else {
                message = "Der Server lässt sich nicht starten. Im Projektordner einmal «make setup» ausführen, dann «uv run splattwin serve» testen."
                return
            }
            if let url = URL(string: path, relativeTo: LocalServer.url) { NSWorkspace.shared.open(url) }
        }
    }

    // MARK: Hilfen

    func save<T: Encodable>(_ value: T, _ key: String) {
        defaults.set(try? JSONEncoder().encode(value), forKey: key)
    }

    private func load<T: Decodable>(_ key: String) -> T? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }
}
