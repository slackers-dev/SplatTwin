import Foundation

// Live-Tracking in der App (Entscheidung 0012): verbindet Erkennung, LiveTracker, LiveFrameBuilder und
// LiveSender. Die Ergebnisse der Erkennung beider Kameras kommen auf beliebigen Straengen an
// (pushA, pushB); alles Weitere laeuft auf EINER seriellen Warteschlange, weil LiveTracker nicht
// threadsicher ist. Fuer die Oberflaeche geht nach jedem Bild ein Snapshot raus (onSnapshot).
//
// Zeitachse: stamp = Aufnahmezeit auf der Mac-Uhr (Clock.now), in Sekunden. Der Tracker rechnet mit der
// Aufnahmezeit (wie tracker.ts mit dem Zeitpunkt, zu dem das Bild abgeholt wurde), nicht mit dem Moment
// des Ergebnisses: sonst landet die schwankende Rechenzeit der Erkennung in dt. Nur der LiveFrameBuilder
// (Zeit der Buehne) und die Frische-Anzeige nehmen die Uhr der Sitzung. Intern ms wie das Original.
//
// Die Stereo-Kalibrierung rechnet am Ende auf einem eigenen Strang (im Debug-Build sonst Sekunden
// Stillstand der Warteschlange).

/** Wohin die Livebilder gehen (LiveSender, in Tests eine Attrappe). */
public protocol LiveFrameSink: AnyObject {
    @discardableResult
    func send(_ frame: LiveFrameInput, meta: StageMeta?) -> Bool
}

extension LiveSender: LiveFrameSink {}

/** Einstellungen des Live-Trackings (Regler und Haekchen der Oberflaeche). */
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
    /** Eingriffe der Koerperregeln in der letzten vollen Sekunde (Kamera A) */
    public var rules = LimitReport()
    /** Knochenlaengen: aus dem Avatar (true) oder aus der Person gelernt */
    public var lengthsFromModel = false
    /** Koerper kommt gerade von GVHMR (Entscheidung 0017); false = MediaPipe (aus, Einlauf oder Rueckfall) */
    public var gvhmrActive = false
    /** Rechenzeit des GVHMR-Servers pro Bild in ms (gleitender Mittelwert), 0 = noch keine Antwort */
    public var gvhmrServerMs = 0.0
    /** Bilder, die auf eine Antwort von GVHMR warten */
    public var gvhmrPending = 0
    /** Koerper von GVHMR ins Bild von A projiziert (33 Punkte wie MediaPipe, fehlende mit visibility 0),
     *  fuer die Vorschau; kommt um die Verzoegerung spaeter als das Livebild */
    public var gvhmrImage: [Landmark]?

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
    /** Aufnahmezeit des letzten Bildes je Kamera (s), fuer die Bilder pro Sekunde */
    private var rateStampA = 0.0
    /** Summe der Eingriffe seit rulesStart (Aufnahmezeit von A, s) */
    private var rulesSum = LimitReport()
    private var rulesStart = 0.0
    private var rateStampB = 0.0
    // GVHMR (Entscheidung 0017), nur auf `queue`
    private var gvhmrOn = false
    /** Bilder von A, die auf den Koerper von GVHMR warten, nach Aufnahmezeit */
    private var pending: [PoseFrame] = []
    /** Fingerwinkel von WiLoR geglaettet und bei Luecken gehalten (Entscheidung 0021) */
    private let handFilters = (left: HandRotFilter(left: true), right: HandRotFilter(left: false))
    private var handStamp: Double?
    /** Uhr der Sitzung beim letzten Koerper von GVHMR (s), 0 = noch keiner */
    private var gvhmrLast = 0.0
    /** Laufende Rechnungen der Stereo-Kalibrierung (flush wartet darauf) */
    private let solving = DispatchGroup()
    private let solveQueue = DispatchQueue(label: "splattwin.tracking.calibrate", qos: .userInitiated)

    /** clock: Mac-Uhr in Sekunden (Tests geben eine eigene). */
    public init(sink: LiveFrameSink?, label: String = "tracking", clock: @escaping @Sendable () -> Double = { Clock.now }) {
        queue = DispatchQueue(label: "splattwin.tracking.\(label)", qos: .userInteractive)
        self.sink = sink
        self.clock = clock
        tracker = LiveTracker()
        tracker.deferSolve = true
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
    /** Staerke des Posen-Priors, 0 = aus, 1 = stark */
    public func setPriorStrength(_ s: Double) { queue.async { self.tracker.priorStrength = s } }
    /** Proportionen des Avatars (BodyProportions.ratios), nil = aus der Person lernen */
    public func setBodyModel(_ ratios: [Bone: Double]?) {
        queue.async {
            self.tracker.setBodyModel(ratios)
            self.snap.lengthsFromModel = ratios != nil
        }
    }
    public func setIntrinsics(_ cam: TrackCamera, _ k: LensIntrinsics?) {
        queue.async { self.tracker.cameras.intrinsics[cam] = k }
    }
    public func setFov(_ cam: TrackCamera, degrees: Double) { queue.async { self.tracker.cameras.fov[cam] = degrees } }
    public func startCalibration() {
        queue.async {
            // Die 12 s zaehlen ab dem naechsten Bild von A, auf der Zeitachse der Aufnahmezeiten.
            self.tracker.startCalibration()
            self.snap.calibration = nil
        }
    }
    public func cancelCalibration() { queue.async { self.tracker.cancelCalibration(); self.snap.calibration = nil } }
    public func recenter() { queue.async { self.tracker.recenter() } }

    /**
     * Koerper von GVHMR (Entscheidung 0017). An: Jedes Bild von A wartet, bis pushGvhmr seinen Koerper
     * bringt, und geht dann mit Haenden und Gesicht desselben Bildes durch den Tracker. Solange keine
     * Antwort kommt oder die letzte aelter als `gvhmrTimeout` ist, laufen die Bilder sofort mit MediaPipe.
     */
    public func setGvhmr(_ on: Bool) {
        queue.async {
            self.gvhmrOn = on
            self.pending = []
            self.gvhmrLast = 0
            self.snap.gvhmrActive = false
            self.snap.gvhmrServerMs = 0
            self.snap.gvhmrImage = nil
        }
    }

    /** Koerper eines Bildes vom GVHMR-Server (von beliebigem Strang). */
    public func pushGvhmr(_ pose: GvhmrClient.Pose) {
        queue.async { [self] in
            guard gvhmrOn else { return }
            gvhmrLast = clock()
            snap.gvhmrServerMs = ema(snap.gvhmrServerMs, pose.ms)
            // Das Bild mit dieser Aufnahmezeit; aeltere bekommen keine Antwort mehr (der Server verwirft bei Stau).
            guard let i = pending.firstIndex(where: { abs($0.stamp * 1000 - pose.t) < 0.5 }) else { return }
            var frame = pending[i]
            pending.removeFirst(i + 1)
            frame.world = Self.withGvhmrBody(frame.world, pose)
            snap.gvhmrActive = true
            snap.gvhmrImage = Self.gvhmrImage(pose)
            process(frame, live: false, rot: pose.rot, handRot: pose.handRot)
        }
    }

    /** So lange ohne Antwort von GVHMR, dann wieder MediaPipe (s) */
    public static let gvhmrTimeout = 1.0
    /** Laenger warten Bilder nicht auf GVHMR (s) */
    static let gvhmrMaxWait = 3.0

    /** Bildpunkte von GVHMR als 33 Punkte wie MediaPipe (nur die 17 des Koerpers sichtbar). */
    static func gvhmrImage(_ pose: GvhmrClient.Pose) -> [Landmark]? {
        guard let img = pose.img else { return nil }
        var out = [Landmark](repeating: Landmark(x: 0, y: 0, z: 0, visibility: 0), count: Landmarks.poseCount)
        for (k, i) in GvhmrClient.bodyIndices.enumerated() {
            out[i] = Landmark(x: img[k].x, y: img[k].y, z: 0, visibility: 1)
        }
        return out
    }

    /** Weltpunkte von MediaPipe mit dem Koerper von GVHMR (17 Punkte); die uebrigen bleiben. */
    static func withGvhmrBody(_ world: [Landmark]?, _ pose: GvhmrClient.Pose) -> [Landmark]? {
        guard var w = world, w.count == Landmarks.poseCount else { return world }
        for (k, i) in GvhmrClient.bodyIndices.enumerated() {
            let p = pose.pts[k]
            w[i] = Landmark(x: p.x, y: p.y, z: p.z, visibility: max(w[i].visibility, 0.9))
        }
        return w
    }

    /** Alles neu (neue Kameras): Filter, Bezugspunkt, Statistik. */
    public func reset() {
        queue.async {
            self.tracker.resetAll()
            self.builder.reset()
            self.snap = LiveTrackingSnapshot()
            self.rateStampA = 0
            self.rateStampB = 0
            self.pending = []
            self.gvhmrLast = 0
        }
    }

    /** Wartet, bis alles Eingereihte und eine laufende Kalibrierungsrechnung erledigt ist (Tests). */
    public func flush() {
        queue.sync {}
        solving.wait()
        queue.sync {}
    }

    // MARK: Bilder

    /** Ergebnis der Erkennung von Kamera B. */
    public func pushB(_ frame: PoseFrame) {
        queue.async { [self] in
            let now = clock()
            if gvhmrOn {
                // Mit GVHMR kommt A um die Verzoegerung spaeter: B passte zeitlich nie dazu und stoerte den
                // Filter. Nur fuer die Vorschau zeigen, nicht tracken (Entscheidung 0017).
                snap.imageB = frame.image
                snap.handsB = frame.hands.map(\.image)
            } else {
                let b = tracker.stepB(frame, settings: settings.track)
                snap.imageB = b.img
                snap.handsB = b.handsImg
            }
            snap.lastB = now
            (snap.fpsB, rateStampB) = rate(snap.fpsB, rateStampB, stamp: frame.stamp)
            snap.msB = ema(snap.msB, frame.duration * 1000)
            // Ohne frisches Bild von A kaeme sonst nichts mehr an die Oberflaeche (B laeuft weiter).
            if now - snap.lastA > 0.5 { onSnapshot?(snap) }
        }
    }

    /** Ergebnis der Erkennung von Kamera A: Tracking, Livebild senden, Snapshot. */
    public func pushA(_ frame: PoseFrame) {
        queue.async { [self] in
            guard gvhmrOn else { return process(frame, live: true) }
            let now = clock()
            // Vorschau ohne Verzoegerung: Punkte von MediaPipe dieses Bildes, der Koerper kommt spaeter
            snap.lastA = now
            (snap.fpsA, rateStampA) = rate(snap.fpsA, rateStampA, stamp: frame.stamp)
            snap.msA = ema(snap.msA, frame.duration * 1000)
            snap.imageA = frame.image
            snap.handsA = frame.hands.map(\.image)
            snap.personSeen = frame.world != nil
            snap.hasFace = frame.face != nil
            // Bilder ohne Person bekommen vom Server nie eine Antwort
            if frame.world != nil { pending.append(frame) }
            pending.removeAll { frame.stamp - $0.stamp > Self.gvhmrMaxWait }
            snap.gvhmrPending = pending.count
            if gvhmrLast == 0 || now - gvhmrLast > Self.gvhmrTimeout {
                // Einlauf oder Rueckfall: sofort mit MediaPipe
                snap.gvhmrActive = false
                snap.gvhmrImage = nil
                process(frame, live: true)
            } else {
                onSnapshot?(snap)
            }
        }
    }

    /** Ein Bild von A durch den Tracker, senden, Snapshot (auf `queue`). live: false bei einem Bild, das
     *  auf GVHMR gewartet hat; dessen Vorschau hat pushA schon ohne Verzoegerung gezeigt. rot: Gelenkwinkel
     *  von GVHMR fuer dieses Bild (Entscheidung 0020), gehen ungefiltert mit, die Buehne dreht damit die Knochen. */
    private func process(_ frame: PoseFrame, live: Bool, rot: [SIMD4<Double>]? = nil, handRot: LiveHandRot? = nil) {
        do {
            let now = clock()
            let f = tracker.stepA(frame, settings: settings.track)
            if live {
                snap.lastA = now
                (snap.fpsA, rateStampA) = rate(snap.fpsA, rateStampA, stamp: frame.stamp)
                snap.msA = ema(snap.msA, frame.duration * 1000)
                snap.imageA = f.img
                snap.handsA = f.handsImg
                snap.personSeen = f.personSeen
                snap.hasFace = f.face != nil
            }
            snap.mode = f.mode
            snap.nTri = f.nTri
            snap.lagB = now - snap.lastB < 1 ? f.lagB : nil
            let l = f.limits
            rulesSum.pushed += l.pushed
            rulesSum.knees += l.knees
            rulesSum.lengths += l.lengths
            rulesSum.angles += l.angles
            rulesSum.jumps += l.jumps
            rulesSum.swaps += l.swaps
            rulesSum.prior += l.prior
            if frame.stamp - rulesStart >= 1 || frame.stamp < rulesStart {
                snap.rules = rulesSum
                rulesSum = LimitReport()
                rulesStart = frame.stamp
            }
            if let c = f.calibration {
                snap.calibration = c
                if case let .done(result) = c { onCalibrated?(result) }
            }
            if let job = tracker.takePendingCalibration() { solve(job) }
            if sending, let sink {
                var live = builder.make(f, now: now * 1000, settings: settings.output)
                live.rot = rot
                live.handRot = filterHands(handRot, rot: rot, stamp: frame.stamp)
                if sink.send(live, meta: meta) { snap.sent += 1 } else { snap.skipped += 1 }
            }
            // Unplausible Werte (Geraetezeit vor dem Uhrabgleich) verfaelschten den Mittelwert lange.
            let latency = (clock() - frame.stamp) * 1000
            if latency >= 0, latency < 5000 { snap.latencyMs = ema(snap.latencyMs, latency) }
            onSnapshot?(snap)
        }
    }

    // MARK: Hilfen

    /** Fingerwinkel durch die Filter je Hand; das Handgelenk von GVHMR (rot 20 links, 21 rechts) haelt sie am Arm. */
    private func filterHands(_ hands: LiveHandRot?, rot: [SIMD4<Double>]?, stamp: Double) -> LiveHandRot? {
        let dt = handStamp.map { min(0.2, max(0, stamp - $0)) } ?? 0
        handStamp = stamp
        let arm = rot?.count == SmplxRotations.parents.count ? rot : nil
        let out = LiveHandRot(
            left: handFilters.left.step(hands?.left, arm: arm?[20], dt: dt),
            right: handFilters.right.step(hands?.right, arm: arm?[21], dt: dt))
        return out.left == nil && out.right == nil ? nil : out
    }

    /** Stereo-Kalibrierung im Hintergrund rechnen, Ergebnis zurueck auf die Warteschlange. */
    private func solve(_ job: (run: Int, frames: [CalibrationFrame])) {
        solving.enter()
        solveQueue.async { [self] in
            let result = Result { try Stereo.calibrate(job.frames) }
            queue.async { [self] in
                defer { solving.leave() }
                guard let c = tracker.finishCalibration(run: job.run, result: result) else { return }
                snap.calibration = c
                if case let .done(r) = c { onCalibrated?(r) }
                onSnapshot?(snap)
            }
        }
    }

    /**
     * Bilder pro Sekunde als gleitender Mittelwert aus den Aufnahmezeiten (nach einem Stau kaemen die
     * Bilder sonst gehaeuft an und die Anzeige laege zu hoch). Rueckgabe (fps, letzte Aufnahmezeit).
     * Spruenge (Uhrabgleich, Pause) ueber 2 s beginnen neu.
     */
    private func rate(_ fps: Double, _ last: Double, stamp: Double) -> (Double, Double) {
        guard last > 0, stamp > last else { return (fps, stamp) }
        if stamp - last > 2 { return (fps, stamp) }
        let inst = 1 / max(stamp - last, 1e-3)
        return (fps == 0 ? inst : fps + (inst - fps) * 0.1, stamp)
    }

    private func ema(_ old: Double, _ value: Double) -> Double { old == 0 ? value : old + (value - old) * 0.1 }
}
