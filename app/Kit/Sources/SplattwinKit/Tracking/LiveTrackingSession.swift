import Foundation

// Live-Tracking in der App (Entscheidung 0012): verbindet Erkennung, LiveTracker, LiveFrameBuilder und
// LiveSender. Die Ergebnisse der Erkennung kommen auf beliebigen Straengen an (push); alles Weitere
// laeuft auf EINER seriellen Warteschlange, weil LiveTracker nicht threadsicher ist. Fuer die Oberflaeche
// geht nach jedem Bild ein Snapshot raus (onSnapshot).
//
// Zeitachse: stamp = Aufnahmezeit auf der Mac-Uhr (Clock.now), in Sekunden. Der Tracker rechnet mit der
// Aufnahmezeit (wie tracker.ts mit dem Zeitpunkt, zu dem das Bild abgeholt wurde), nicht mit dem Moment
// des Ergebnisses: sonst landet die schwankende Rechenzeit der Erkennung in dt. Nur der LiveFrameBuilder
// (Zeit der Buehne) und die Frische-Anzeige nehmen die Uhr der Sitzung. Intern ms wie das Original.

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
    /** Bildpunkte (0..1), fuer das Skelett ueber dem Livebild */
    public var image: [Landmark]?
    public var hands: [[Landmark]] = []
    public var personSeen = false
    /** Erkannte Bilder pro Sekunde */
    public var fps = 0.0
    /** Rechenzeit der Erkennung in ms (gleitender Mittelwert) */
    public var detectionMs = 0.0
    /** Verzoegerung Aufnahme bis gesendet in ms (gleitender Mittelwert) */
    public var latencyMs = 0.0
    public var sent = 0
    public var skipped = 0
    public var hasFace = false
    /** Zeitpunkt des letzten Bildes (Mac-Uhr, s), 0 = noch keines */
    public var lastFrame = 0.0
    /** Eingriffe der Koerperregeln in der letzten vollen Sekunde */
    public var rules = LimitReport()
    /** Knochenlaengen: aus dem Avatar (true) oder aus der Person gelernt */
    public var lengthsFromModel = false
    /** Gewaehlte Quelle des Koerpers (BodySource) */
    public var bodySource: BodySource = .mediapipe
    /** Koerper kommt gerade vom Server (GVHMR, Entscheidung 0017); false = MediaPipe
     *  (gewaehlt, Einlauf oder Rueckfall) */
    public var remoteActive = false
    /** Rechenzeit des Servers pro Bild in ms (gleitender Mittelwert), 0 = noch keine Antwort */
    public var remoteServerMs = 0.0
    /** Bilder, die auf eine Antwort des Servers warten */
    public var remotePending = 0
    /** Koerper vom Server im Bild (33 Punkte wie MediaPipe, fehlende mit visibility 0),
     *  fuer die Vorschau; kommt um die Verzoegerung spaeter als das Livebild */
    public var remoteImage: [Landmark]?

    public init() {}
}

public final class LiveTrackingSession: @unchecked Sendable {
    /** Wird nach jedem Bild aufgerufen, auf der Warteschlange der Sitzung. */
    public var onSnapshot: (@Sendable (LiveTrackingSnapshot) -> Void)?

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
    /** Aufnahmezeit des letzten Bildes (s), fuer die Bilder pro Sekunde */
    private var rateStamp = 0.0
    /** Summe der Eingriffe seit rulesStart (Aufnahmezeit, s) */
    private var rulesSum = LimitReport()
    private var rulesStart = 0.0
    // Koerper vom Server (Entscheidung 0017), nur auf `queue`
    private var source: BodySource = .mediapipe
    /** Bilder, die auf den Koerper vom Server warten, nach Aufnahmezeit */
    private var pending: [PoseFrame] = []
    /** Uhr der Sitzung beim letzten Koerper vom Server (s), 0 = noch keiner */
    private var remoteLast = 0.0
    /** Fingerwinkel von WiLoR geglaettet und bei Luecken gehalten (Entscheidung 0021) */
    private let handFilters = (left: HandRotFilter(left: true), right: HandRotFilter(left: false))
    private var handStamp: Double?

    /** clock: Mac-Uhr in Sekunden (Tests geben eine eigene). */
    public init(sink: LiveFrameSink?, label: String = "tracking", clock: @escaping @Sendable () -> Double = { Clock.now }) {
        queue = DispatchQueue(label: "splattwin.tracking.\(label)", qos: .userInteractive)
        self.sink = sink
        self.clock = clock
        tracker = LiveTracker()
    }

    // MARK: Steuerung (von beliebigem Strang)

    public func update(settings: LiveTrackingSettings) { queue.async { self.settings = settings } }
    /** Name und Lauf fuer die Buehne; nil = nichts mitschicken. */
    public func update(meta: StageMeta?) { queue.async { self.meta = meta } }
    /** Senden an die Buehne an oder aus (das Tracking laeuft weiter). */
    public func setSending(_ on: Bool) { queue.async { self.sending = on } }
    /** Staerke des Posen-Priors, 0 = aus, 1 = stark */
    public func setPriorStrength(_ s: Double) { queue.async { self.tracker.priorStrength = s } }
    /** Proportionen des Avatars (BodyProportions.ratios), nil = aus der Person lernen */
    public func setBodyModel(_ ratios: [Bone: Double]?) {
        queue.async {
            self.tracker.setBodyModel(ratios)
            self.snap.lengthsFromModel = ratios != nil
        }
    }
    public func setIntrinsics(_ k: LensIntrinsics?) { queue.async { self.tracker.cameras.intrinsics = k } }
    public func setFov(degrees: Double) { queue.async { self.tracker.cameras.fov = degrees } }
    public func recenter() { queue.async { self.tracker.recenter() } }

    /**
     * Quelle des Koerpers (Entscheidung 0017). Mit dem Server wartet jedes Bild, bis pushRemote seinen
     * Koerper bringt, und geht dann mit Haenden und Gesicht desselben Bildes durch den Tracker. Solange
     * keine Antwort kommt oder die letzte aelter als `remoteTimeout` ist, laufen die Bilder sofort mit
     * MediaPipe.
     */
    public func setBodySource(_ s: BodySource) {
        queue.async {
            self.source = s
            self.pending = []
            self.remoteLast = 0
            self.snap.bodySource = s
            self.snap.remoteActive = false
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
            snap.remoteImage = Self.remoteImage(pose)
            process(frame, live: false, rot: pose.rot, handRot: pose.handRot)
        }
    }

    /** Koerper eines Bildes vom GVHMR-Server (kurz fuer pushRemote). */
    public func pushGvhmr(_ pose: GvhmrClient.Pose) { pushRemote(pose) }

    /** So lange ohne Antwort vom Server, dann wieder MediaPipe (s) */
    public static let remoteTimeout = 1.0
    /** Laenger warten Bilder nicht auf den Server (s) */
    static let remoteMaxWait = 3.0

    /** Bildpunkte vom Server als 33 Punkte wie MediaPipe (nur die 17 des Koerpers sichtbar). */
    static func remoteImage(_ pose: RemoteBodyPose) -> [Landmark]? {
        guard let img = pose.img else { return nil }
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

    /** Alles neu (neue Kamera): Filter, Bezugspunkt, Statistik. */
    public func reset() {
        queue.async {
            self.tracker.resetAll()
            self.builder.reset()
            self.snap = LiveTrackingSnapshot()
            self.rateStamp = 0
            self.pending = []
            self.remoteLast = 0
            self.snap.bodySource = self.source
        }
    }

    /** Wartet, bis alles Eingereihte erledigt ist (Tests). */
    public func flush() { queue.sync {} }

    // MARK: Bilder

    /** Ergebnis der Erkennung: Tracking, Livebild senden, Snapshot. */
    public func push(_ frame: PoseFrame) {
        queue.async { [self] in
            let now = clock()
            guard source != .mediapipe else { return process(frame, live: true) }
            // Vorschau ohne Verzoegerung: Punkte von MediaPipe dieses Bildes, der Koerper kommt spaeter
            snap.lastFrame = now
            (snap.fps, rateStamp) = rate(snap.fps, rateStamp, stamp: frame.stamp)
            snap.detectionMs = ema(snap.detectionMs, frame.duration * 1000)
            snap.image = frame.image
            snap.hands = frame.hands.map(\.image)
            snap.personSeen = frame.world != nil
            snap.hasFace = frame.face != nil
            // Bilder ohne Person bekommen vom Server nie eine Antwort
            if frame.world != nil { pending.append(frame) }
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

    /** Ein Bild durch den Tracker, senden, Snapshot (auf `queue`). live: false bei einem Bild, das
     *  auf den Server gewartet hat; dessen Vorschau hat push schon ohne Verzoegerung gezeigt. rot: Gelenkwinkel
     *  von GVHMR fuer dieses Bild (Entscheidung 0020), gehen ungefiltert mit, die Buehne dreht damit die Knochen.
     *  handRot: Fingerwinkel von WiLoR (Entscheidung 0021). */
    private func process(_ frame: PoseFrame, live: Bool, rot: [SIMD4<Double>]? = nil, handRot: LiveHandRot? = nil) {
        do {
            let now = clock()
            let f = tracker.step(frame, settings: settings.track)
            if live {
                snap.lastFrame = now
                (snap.fps, rateStamp) = rate(snap.fps, rateStamp, stamp: frame.stamp)
                snap.detectionMs = ema(snap.detectionMs, frame.duration * 1000)
                snap.image = f.img
                snap.hands = f.handsImg
                snap.personSeen = f.personSeen
                snap.hasFace = f.face != nil
            }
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
