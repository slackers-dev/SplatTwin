import Foundation

// Live-Tracking in der App (Entscheidung 0012): verbindet Erkennung, LiveTracker, LiveFrameBuilder und
// LiveSender. Die Ergebnisse der Erkennung beider Kameras kommen auf beliebigen Straengen an
// (pushA, pushB); alles Weitere laeuft auf EINER seriellen Warteschlange, weil LiveTracker nicht
// threadsicher ist. Fuer die Oberflaeche geht nach jedem Bild ein Snapshot raus (onSnapshot).
//
// Zeitachse: stamp = Aufnahmezeit auf der Mac-Uhr (Clock.now), t = Uebergabe an den Tracker (Clock.now),
// beide in Sekunden; der Tracker rechnet intern in ms wie das Original.

/** Wohin die Livebilder gehen (LiveSender, in Tests eine Attrappe). */
public protocol LiveFrameSink: AnyObject {
    @discardableResult
    func send(_ frame: LiveFrameInput, meta: StageMeta?) -> Bool
}

extension LiveSender: LiveFrameSink {}

/** Einstellungen des Live-Trackings, wie die Regler und Haekchen auf tracking.html. */
public struct LiveTrackingSettings: Equatable, Sendable, Codable {
    public var track: TrackSettings
    public var output: LiveOutputSettings

    public init(track: TrackSettings = TrackSettings(), output: LiveOutputSettings = LiveOutputSettings()) {
        self.track = track
        self.output = output
    }
}

/** Stand nach einem Bild, fuer die Oberflaeche. */
public struct LiveTrackingSnapshot: Sendable {
    /** Bildpunkte A und B (0..1), fuer das Skelett ueber dem Livebild */
    public var imageA: [Landmark]?
    public var handsA: [[Landmark]] = []
    public var imageB: [Landmark]?
    public var handsB: [[Landmark]] = []
    public var personSeen = false
    public var mode: TrackMode = .mono
    public var nTri = 0
    /** Bild B ist so viel aelter als Bild A (ms), nil ohne B */
    public var lagB: Double?
    /** Erkannte Bilder pro Sekunde je Kamera */
    public var fpsA = 0.0
    public var fpsB = 0.0
    /** Rechenzeit der Erkennung je Kamera in ms (gleitender Mittelwert) */
    public var msA = 0.0
    public var msB = 0.0
    /** Verzoegerung Aufnahme bis gesendet in ms (Kamera A, gleitender Mittelwert) */
    public var latencyMs = 0.0
    public var sent = 0
    public var skipped = 0
    public var hasFace = false
    public var calibration: CalibrationProgress?
    /** Zeitpunkt des letzten Bildes von A bzw. B (Mac-Uhr, s), 0 = noch keines */
    public var lastA = 0.0
    public var lastB = 0.0

    public init() {}
}

public final class LiveTrackingSession: @unchecked Sendable {
    /** Wird nach jedem Bild aufgerufen, auf der Warteschlange der Sitzung. */
    public var onSnapshot: (@Sendable (LiveTrackingSnapshot) -> Void)?
    /** Neue Stereo-Kalibrierung fertig (zum Speichern), auf der Warteschlange der Sitzung. */
    public var onCalibrated: (@Sendable (StereoCalibration) -> Void)?

    public let queue: DispatchQueue
    private let tracker: LiveTracker
    private let builder = LiveFrameBuilder()
    private weak var sink: LiveFrameSink?
    private let clock: @Sendable () -> Double

    // Nur auf `queue`
    private var settings = LiveTrackingSettings()
    private var meta: StageMeta?
    private var sending = true
    private var snap = LiveTrackingSnapshot()
    private var baseline: Double?

    /** clock: Mac-Uhr in Sekunden (Tests geben eine eigene). */
    public init(sink: LiveFrameSink?, label: String = "tracking", clock: @escaping @Sendable () -> Double = { Clock.now }) {
        queue = DispatchQueue(label: "splattwin.tracking.\(label)", qos: .userInteractive)
        self.sink = sink
        self.clock = clock
        tracker = LiveTracker()
        tracker.measuredBaseline = { [weak self] in self?.baseline }
    }

    // MARK: Steuerung (von beliebigem Strang)

    public func update(settings: LiveTrackingSettings) { queue.async { self.settings = settings } }
    /** Name und Lauf fuer die Buehne; nil = nichts mitschicken. */
    public func update(meta: StageMeta?) { queue.async { self.meta = meta } }
    /** Senden an die Buehne an oder aus (das Tracking laeuft weiter). */
    public func setSending(_ on: Bool) { queue.async { self.sending = on } }
    /** Mit dem Messband gemessener Kameraabstand in m, nil oder 0 = aus der Koerperschaetzung. */
    public func setBaseline(_ meters: Double?) { queue.async { self.baseline = (meters ?? 0) > 0 ? meters : nil } }
    public func setStereo(_ pose: StereoPose?) { queue.async { self.tracker.stereo = pose } }
    public func setIntrinsics(_ cam: TrackCamera, _ k: LensIntrinsics?) {
        queue.async { self.tracker.cameras.intrinsics[cam] = k }
    }
    public func setFov(_ cam: TrackCamera, degrees: Double) { queue.async { self.tracker.cameras.fov[cam] = degrees } }
    public func startCalibration() {
        queue.async {
            self.tracker.startCalibration(now: self.clock() * 1000)
            self.snap.calibration = nil
        }
    }
    public func cancelCalibration() { queue.async { self.tracker.cancelCalibration(); self.snap.calibration = nil } }
    public func recenter() { queue.async { self.tracker.recenter() } }

    /** Alles neu (neue Kameras): Filter, Bezugspunkt, Statistik. */
    public func reset() {
        queue.async {
            self.tracker.reset()
            self.tracker.resetB()
            self.builder.reset()
            self.snap = LiveTrackingSnapshot()
        }
    }

    /** Wartet, bis alles Eingereihte erledigt ist (Tests). */
    public func flush() { queue.sync {} }

    // MARK: Bilder

    /** Ergebnis der Erkennung von Kamera B. */
    public func pushB(_ frame: PoseFrame) {
        queue.async { [self] in
            let now = clock()
            let b = tracker.stepB(frame, now: now, settings: settings.track)
            snap.imageB = b.img
            snap.handsB = b.handsImg
            (snap.fpsB, snap.lastB) = rate(snap.fpsB, snap.lastB, now: now)
            snap.msB = ema(snap.msB, frame.duration * 1000)
        }
    }

    /** Ergebnis der Erkennung von Kamera A: Tracking, Livebild senden, Snapshot. */
    public func pushA(_ frame: PoseFrame) {
        queue.async { [self] in
            let now = clock()
            let f = tracker.stepA(frame, now: now, settings: settings.track)
            (snap.fpsA, snap.lastA) = rate(snap.fpsA, snap.lastA, now: now)
            snap.msA = ema(snap.msA, frame.duration * 1000)
            snap.imageA = f.img
            snap.handsA = f.handsImg
            snap.personSeen = f.personSeen
            snap.mode = f.mode
            snap.nTri = f.nTri
            snap.lagB = now - snap.lastB < 1 ? f.lagB : nil
            snap.hasFace = f.face != nil
            if let c = f.calibration {
                snap.calibration = c
                if case let .done(result) = c { onCalibrated?(result) }
            }
            if sending, let sink {
                let live = builder.make(f, now: now * 1000, settings: settings.output)
                if sink.send(live, meta: meta) { snap.sent += 1 } else { snap.skipped += 1 }
            }
            snap.latencyMs = ema(snap.latencyMs, (clock() - frame.stamp) * 1000)
            onSnapshot?(snap)
        }
    }

    // MARK: Hilfen

    /** Bilder pro Sekunde als gleitender Mittelwert; Rueckgabe (fps, letzter Zeitpunkt). */
    private func rate(_ fps: Double, _ last: Double, now: Double) -> (Double, Double) {
        guard last > 0, now > last else { return (fps, now) }
        let inst = 1 / max(now - last, 1e-3)
        return (fps == 0 ? inst : fps + (inst - fps) * 0.1, now)
    }

    private func ema(_ old: Double, _ value: Double) -> Double { old == 0 ? value : old + (value - old) * 0.1 }
}
