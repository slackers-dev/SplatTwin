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
    /** Gewaehlte Quelle des Koerpers (BodySource) */
    public var bodySource: BodySource = .mediapipe
    /** Koerper kommt gerade vom Server (GVHMR, Entscheidung 0017, oder EasyMocap, 0019); false = MediaPipe
     *  (gewaehlt, Einlauf oder Rueckfall) */
    public var remoteActive = false
    /** Warum der gewaehlte Server gerade nicht gefragt wird (EasyMocap ohne Stereo), nil = er wird gefragt */
    public var remoteBlocked: String?
    /** Rechenzeit des Servers pro Bild in ms (gleitender Mittelwert), 0 = noch keine Antwort */
    public var remoteServerMs = 0.0
    /** Bilder, die auf eine Antwort des Servers warten */
    public var remotePending = 0
    /** Koerper vom Server ins Bild von A projiziert (33 Punkte wie MediaPipe, fehlende mit visibility 0),
     *  fuer die Vorschau; kommt um die Verzoegerung spaeter als das Livebild */
    public var remoteImage: [Landmark]?

    public init() {}
}

public final class LiveTrackingSession: @unchecked Sendable {
    /** Wird nach jedem Bild aufgerufen, auf der Warteschlange der Sitzung. */
    public var onSnapshot: (@Sendable (LiveTrackingSnapshot) -> Void)?
    /** Neue Stereo-Kalibrierung fertig (zum Speichern), auf der Warteschlange der Sitzung. */
    public var onCalibrated: (@Sendable (StereoCalibration) -> Void)?
    /** EasyMocap (Entscheidung 0019): Anfrage mit beiden Kameras zu einem Bild von A, an EasymocapClient.submit.
     *  Auf der Warteschlange der Sitzung. */
    public var onEasymocapRequest: (@Sendable (EasymocapRequest) -> Void)?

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
    // Koerper vom Server (Entscheidungen 0017, 0019), nur auf `queue`
    private var source: BodySource = .mediapipe
    /** Bilder von A, die auf den Koerper vom Server warten, nach Aufnahmezeit */
    private var pending: [PoseFrame] = []
    /** Uhr der Sitzung beim letzten Koerper vom Server (s), 0 = noch keiner */
    private var remoteLast = 0.0
    /** EasyMocap: die letzten Bilder von B, um B auf die Aufnahmezeit von A umzurechnen */
    private var recentB: [PoseFrame] = []
    /** Fingerwinkel von WiLoR geglaettet und bei Luecken gehalten (Entscheidung 0021) */
    private let handFilters = (left: HandRotFilter(left: true), right: HandRotFilter(left: false))
    private var handStamp: Double?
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
     * Quelle des Koerpers (Entscheidungen 0017, 0019). Mit einem Server wartet jedes Bild von A, bis pushRemote
     * seinen Koerper bringt, und geht dann mit Haenden und Gesicht desselben Bildes durch den Tracker. Solange
     * keine Antwort kommt oder die letzte aelter als `remoteTimeout` ist, laufen die Bilder sofort mit
     * MediaPipe. EasyMocap braucht Kamera B und die Stereo-Kalibrierung; ohne sie laeuft alles wie mit MediaPipe.
     */
    public func setBodySource(_ s: BodySource) {
        queue.async {
            self.source = s
            self.pending = []
            self.recentB = []
            self.remoteLast = 0
            self.snap.bodySource = s
            self.snap.remoteActive = false
            self.snap.remoteBlocked = nil
            self.snap.remoteServerMs = 0
            self.snap.remoteImage = nil
        }
    }

    /** GVHMR an oder aus (kurz fuer setBodySource). */
    public func setGvhmr(_ on: Bool) { setBodySource(on ? .gvhmr : .mediapipe) }

    /** Koerper eines Bildes vom Server (von beliebigem Strang). */
    public func pushRemote(_ pose: RemoteBodyPose) {
        queue.async { [self] in
            guard source != .mediapipe else { return }
            remoteLast = clock()
            snap.remoteServerMs = ema(snap.remoteServerMs, pose.ms)
            // Das Bild mit dieser Aufnahmezeit; aeltere bekommen keine Antwort mehr (der Server verwirft bei Stau).
            guard let i = pending.firstIndex(where: { abs($0.stamp * 1000 - pose.t) < 0.5 }) else { return }
            var frame = pending[i]
            pending.removeFirst(i + 1)
            frame.world = Self.withRemoteBody(frame.world, pose)
            snap.remoteActive = true
            snap.remoteImage = Self.remoteImage(pose, cameras: tracker.cameras)
            process(frame, live: false, rot: pose.rot, handRot: pose.handRot)
        }
    }

    /** Koerper eines Bildes vom GVHMR-Server (kurz fuer pushRemote). */
    public func pushGvhmr(_ pose: GvhmrClient.Pose) { pushRemote(pose) }

    /** So lange ohne Antwort vom Server, dann wieder MediaPipe (s) */
    public static let remoteTimeout = 1.0
    /** Laenger warten Bilder nicht auf den Server (s) */
    static let remoteMaxWait = 3.0
    /** EasyMocap: aelter darf das letzte Bild von B nicht sein, sonst gilt B als weg (s) */
    static let easymocapStaleB = 0.5
    /** EasyMocap: so weit darf B zeitlich von A entfernt sein (s); dazwischen wird umgerechnet */
    static let easymocapMaxLag = 0.15

    /** Bildpunkte vom Server als 33 Punkte wie MediaPipe (nur die 17 des Koerpers sichtbar). Ohne img
     *  (EasyMocap) aus den Punkten im System von Kamera A projiziert. */
    static func remoteImage(_ pose: RemoteBodyPose, cameras: TrackerCameras) -> [Landmark]? {
        let img = pose.img ?? pose.abs.flatMap { abs in
            let p = abs.compactMap { cameras.project(.a, $0) }
            return p.count == abs.count ? p : nil
        }
        guard let img else { return nil }
        var out = [Landmark](repeating: Landmark(x: 0, y: 0, z: 0, visibility: 0), count: Landmarks.poseCount)
        for (k, i) in GvhmrClient.bodyIndices.enumerated() {
            out[i] = Landmark(x: img[k].x, y: img[k].y, z: 0, visibility: 1)
        }
        return out
    }

    /** Weltpunkte von MediaPipe mit dem Koerper vom Server (17 Punkte); die uebrigen bleiben. */
    static func withRemoteBody(_ world: [Landmark]?, _ pose: RemoteBodyPose) -> [Landmark]? {
        guard var w = world, w.count == Landmarks.poseCount else { return world }
        for (k, i) in GvhmrClient.bodyIndices.enumerated() {
            let p = pose.pts[k]
            w[i] = Landmark(x: p.x, y: p.y, z: p.z, visibility: max(w[i].visibility, 0.9))
        }
        return w
    }

    // MARK: EasyMocap (Entscheidung 0019)

    /** Warum EasyMocap gerade nicht geht (nil = geht), auf `queue`. now: Uhr der Sitzung. */
    private func easymocapBlocked(now: Double) -> String? {
        if tracker.calibrating { return "Stereo-Kalibrierung läuft" }
        if tracker.stereo == nil { return "braucht die Stereo-Kalibrierung" }
        if snap.lastB == 0 || now - snap.lastB > Self.easymocapStaleB { return "keine Bilder von Kamera B" }
        return nil
    }

    /** Fragt die Sitzung gerade einen Server? Setzt snap.remoteBlocked. Auf `queue`. */
    private func usesRemote(now: Double) -> Bool {
        switch source {
        case .mediapipe:
            snap.remoteBlocked = nil
            return false
        case .gvhmr:
            snap.remoteBlocked = nil
            return true
        case .easymocap:
            let blocked = easymocapBlocked(now: now)
            if blocked != nil, snap.remoteBlocked == nil {
                // Gerade unbrauchbar geworden: wartende Bilder bekommen keine Antwort mehr
                pending = []
                snap.remoteActive = false
                snap.remoteImage = nil
            }
            snap.remoteBlocked = blocked
            return blocked == nil
        }
    }

    /** Die 33 Punkte eines Bildes normiert und entzerrt, z = Sicherheit; Gelenke, die die Kamera nicht sicher
     *  sieht (ausserhalb des Bildes, visibility unter 0.5), mit Sicherheit 0. nil ohne Person. */
    static func easymocapView(_ f: PoseFrame, cam: CameraModel) -> [Vec3]? {
        guard let img = f.image, let world = f.world, img.count == Landmarks.poseCount else { return nil }
        return (0 ..< Landmarks.poseCount).map { i in
            guard Measure.okJoint(world, img, i) else { return Vec3(0, 0, 0) }
            let n = cam.normalize(img[i])
            return Vec3(n.x, n.y, world[i].visibility)
        }
    }

    /**
     * Punkte von B zur Aufnahmezeit t von A: zwischen den letzten beiden Bildern von B linear umgerechnet
     * (hoechstens eine halbe Bildzeit ueber das letzte hinaus), Gelenke nur, wo beide Bilder sie sehen.
     * Mit nur einem Bild von B dieses. nil, wenn B zu weit von t entfernt ist.
     */
    static func easymocapViewB(at t: Double, _ frames: [PoseFrame], cam: CameraModel) -> [Vec3]? {
        guard let b1 = frames.last, abs(t - b1.stamp) <= easymocapMaxLag, let v1 = easymocapView(b1, cam: cam) else { return nil }
        guard frames.count >= 2 else { return v1 }
        let b0 = frames[frames.count - 2], dt = b1.stamp - b0.stamp
        guard dt > 1e-3, dt < 0.2, let v0 = easymocapView(b0, cam: cam) else { return v1 }
        let w = min(max((t - b0.stamp) / dt, 0), 1.5)
        return zip(v0, v1).map { p0, p1 in
            guard p0.z > 0, p1.z > 0 else { return Vec3(0, 0, 0) }
            return Vec3(p0.x + w * (p1.x - p0.x), p0.y + w * (p1.y - p0.y), min(p0.z, p1.z))
        }
    }

    /** Anfrage an den EasyMocap-Server fuer ein Bild von A; nil ohne Person in A oder ohne passendes Bild von B. */
    static func easymocapRequest(_ a: PoseFrame, recentB: [PoseFrame], stereo: StereoPose,
                                 camA: CameraModel, camB: CameraModel) -> EasymocapRequest? {
        guard let va = easymocapView(a, cam: camA), let vb = easymocapViewB(at: a.stamp, recentB, cam: camB) else { return nil }
        let r = stereo.R.e, tr = stereo.T
        let P = [[1.0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0],
                 [r[0], r[1], r[2], tr.x, r[3], r[4], r[5], tr.y, r[6], r[7], r[8], tr.z]]
        return EasymocapRequest(t: a.stamp * 1000, views: [va, vb], P: P)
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
            self.recentB = []
            self.remoteLast = 0
            self.snap.bodySource = self.source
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
            snap.lastB = now
            if usesRemote(now: now) {
                // Mit einem Server kommt A um die Verzoegerung spaeter: B passte zeitlich nie dazu und stoerte
                // den Filter. Nur fuer die Vorschau zeigen, nicht tracken (Entscheidung 0017). EasyMocap nimmt
                // B selbst mit (Entscheidung 0019): die letzten Bilder fuer die Anfrage zum naechsten Bild von A.
                snap.imageB = frame.image
                snap.handsB = frame.hands.map(\.image)
                if source == .easymocap {
                    recentB.append(frame)
                    if recentB.count > 2 { recentB.removeFirst(recentB.count - 2) }
                }
            } else {
                let b = tracker.stepB(frame, settings: settings.track)
                snap.imageB = b.img
                snap.handsB = b.handsImg
            }
            (snap.fpsB, rateStampB) = rate(snap.fpsB, rateStampB, stamp: frame.stamp)
            snap.msB = ema(snap.msB, frame.duration * 1000)
            // Ohne frisches Bild von A kaeme sonst nichts mehr an die Oberflaeche (B laeuft weiter).
            if now - snap.lastA > 0.5 { onSnapshot?(snap) }
        }
    }

    /** Ergebnis der Erkennung von Kamera A: Tracking, Livebild senden, Snapshot. */
    public func pushA(_ frame: PoseFrame) {
        queue.async { [self] in
            let now = clock()
            guard usesRemote(now: now) else { return process(frame, live: true) }
            // Vorschau ohne Verzoegerung: Punkte von MediaPipe dieses Bildes, der Koerper kommt spaeter
            snap.lastA = now
            (snap.fpsA, rateStampA) = rate(snap.fpsA, rateStampA, stamp: frame.stamp)
            snap.msA = ema(snap.msA, frame.duration * 1000)
            snap.imageA = frame.image
            snap.handsA = frame.hands.map(\.image)
            snap.personSeen = frame.world != nil
            snap.hasFace = frame.face != nil
            // Bilder ohne Person bekommen vom Server nie eine Antwort
            if source == .easymocap {
                if let stereo = tracker.stereo,
                   let request = Self.easymocapRequest(frame, recentB: recentB, stereo: stereo,
                                                       camA: tracker.cameras.model(.a), camB: tracker.cameras.model(.b)) {
                    onEasymocapRequest?(request)
                    pending.append(frame)
                }
            } else if frame.world != nil {
                pending.append(frame)
            }
            pending.removeAll { frame.stamp - $0.stamp > Self.remoteMaxWait }
            snap.remotePending = pending.count
            if remoteLast == 0 || now - remoteLast > Self.remoteTimeout {
                // Einlauf oder Rueckfall: sofort mit MediaPipe
                snap.remoteActive = false
                snap.remoteImage = nil
                process(frame, live: true)
            } else {
                onSnapshot?(snap)
            }
        }
    }

    /** Ein Bild von A durch den Tracker, senden, Snapshot (auf `queue`). live: false bei einem Bild, das
     *  auf den Server gewartet hat; dessen Vorschau hat pushA schon ohne Verzoegerung gezeigt. rot: Gelenkwinkel
     *  von GVHMR fuer dieses Bild (Entscheidung 0020), gehen ungefiltert mit, die Buehne dreht damit die Knochen.
     *  handRot: Fingerwinkel von WiLoR (Entscheidung 0021). */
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
