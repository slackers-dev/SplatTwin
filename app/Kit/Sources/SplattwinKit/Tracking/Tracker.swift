import Foundation

// Tracking pro Bild, Port der reinen Logik von tracker.ts aus dem Browser-Prototyp (Git-Tag browser-prototyp) (ohne Video und Erkennung):
// die App gibt die PoseFrames der Kamera hinein (step), heraus kommt ein TrackFrame.
//
// Die Erkennung schaetzt die 3D-Pose, ein Kalman-Filter pro Gelenk glaettet, danach greifen die Koerperregeln.
//
// Zeiten intern in Millisekunden wie im Original, damit gleiche Eingaben gleiche Zahlen ergeben.
// Der Einstieg mit PoseFrame rechnet die Sekunden der Mac-Uhr um.

/** Einstellungen pro Bild (TrackSettings in tracker.ts). */
public struct TrackSettings: Equatable, Sendable, Codable {
    /** Prozessrauschen in m/s^2 */
    public var sigmaA: Double
    /** Messrauschen in m */
    public var sigmaZ: Double
    public var fingers: Bool
    /** Kopf und Mund mit dem Gesichtsmodell (entscheidet der Aufrufer bei der Erkennung) */
    public var face: Bool
    /** adaptive Glaettung nach dem Filter, 0 = aus, 1 = sehr ruhig */
    public var smoothing: Double

    /** Standardwerte, uebernommen vom Browser-Prototyp */
    public init(sigmaA: Double = 8, sigmaZ: Double = 0.02, fingers: Bool = false, face: Bool = true, smoothing: Double = 0.5) {
        self.sigmaA = sigmaA
        self.sigmaZ = sigmaZ
        self.fingers = fingers
        self.face = face
        self.smoothing = smoothing
    }
}

/** Ein Bild der Kamera fuer den Tracker (Detection in detection.ts). */
public struct TrackerInput: Sendable {
    /** Zeitpunkt, zu dem das Bild abgeholt wurde, in ms */
    public var t: Double
    public var width: Int
    public var height: Int
    public var image: [Landmark]?
    public var world: [Landmark]?
    /** nil = Handmodell lief nicht */
    public var hands: [HandDetection]?
    public var face: FacePose?

    public init(t: Double, width: Int = 0, height: Int = 0, image: [Landmark]?, world: [Landmark]?,
                hands: [HandDetection]? = nil, face: FacePose? = nil) {
        self.t = t
        self.width = width
        self.height = height
        self.image = image
        self.world = world
        self.hands = hands
        self.face = face
    }

    /** Aus einem PoseFrame: Sekunden der Mac-Uhr -> ms. now: Zeitpunkt der Uebergabe (Sekunden), sonst die Aufnahmezeit. */
    public init(_ f: PoseFrame, now: Double? = nil) {
        self.init(t: (now ?? f.stamp) * 1000, width: f.width, height: f.height,
                  image: f.image, world: f.world, hands: f.hands, face: f.face)
    }
}

/** Ergebnis eines Bildes. */
public struct TrackFrame: Sendable {
    /** Bildpunkte der Kamera, fuer die Vorschau */
    public var img: [Landmark]?
    public var handsImg: [[Landmark]]
    public var personSeen: Bool
    /** Gelenke relativ zur Huefte (Achsen des Avatars): Messung und gefiltert */
    public var raw: [Vec3?]
    public var filtered: [Vec3?]
    public var rawHands: HandPair<[Vec3]>
    public var filteredHands: HandPair<[Vec3]>
    /** Wie oft Koerpergrenzen eingegriffen haben (nur gefilterte Punkte) */
    public var limits: LimitReport
    /** Position im Raum: Messung und gefiltert; origin = Bezugspunkt fuer "Bewegung im Raum" */
    public var rawRoot: Vec3?
    public var root: Vec3?
    public var origin: Vec3?
    /** Hoehe der Huefte relativ zum aufrechten Stehen in m (in die Knie: negativ) */
    public var height: Double?
    /** Kopf und Mund, geglaettet; nil ohne Gesicht */
    public var face: FacePose?
    public var fps: Double
}

/** Konstanten wie in tracker.ts */
public enum TrackerConstants {
    /** so lange haelt der Kopf seine Haltung, wenn das Gesicht kurz fehlt (s) */
    public static let faceHoldS = 0.4
    /** danach gilt ein Gelenk als unbekannt (Ruhepose) */
    public static let lostTimeoutFrames = 30
    /** so lange laeuft eine verlorene Hand per Vorhersage weiter */
    public static let handTimeoutFrames = 15
}

/** Das Tracking mit einer Kamera. Nicht threadsicher: alle Aufrufe vom selben Strang. */
public final class LiveTracker {
    /** Kameradaten; das Seitenverhaeltnis folgt den Bildern */
    public var cameras: TrackerCameras

    private let poseCount = Landmarks.poseCount
    private let handCount = Landmarks.handCount
    private let filters: [KalmanPoint]
    private let rootFilter = KalmanPoint()
    private var missing: [Int]
    private let handFilters: [HandSide: [KalmanPoint]]
    private var handMissing: [HandSide: Int] = [.left: 0, .right: 0]
    // Letzte Glaettung nach dem Kalman-Filter (One-Euro): Skelett, Haende, Position im Raum
    private let smoothBody: OneEuroGroup
    private let smoothHands: [HandSide: OneEuroGroup]
    private let smoothRoot = OneEuroPoint()
    /** Verlorene Gelenke einfrieren statt in die Ruhehaltung springen lassen. */
    private let hold = PoseHold()
    private let handRules = HandRules()
    /** Sprungsperre und vertauschte Glieder auf der Messung */
    private let gate = MeasurementGate()
    /** Knochenlaengen: aus dem Avatar (setBodyModel) oder aus der Person gelernt */
    public let proportions = BodyProportions()
    /** Koerperregeln aus BodyConstraints (Sprungsperre, Seiten, Laengen, Winkel, Kopf). Aus nur fuer den
     *  Vergleich mit dem Browser-Prototyp (TrackerTests), der sie nicht kennt. */
    public var bodyRules = true
    /** Staerke des gelernten Posen-Priors (PosePrior), 0 = aus, 1 = stark */
    public var priorStrength = 0.5
    /** Der Prior; nil = keiner mitgeliefert */
    public var prior: PosePrior? = PosePrior.bundled
    private let standing = StandingHeight()
    private var face: FacePose?
    private var faceLost = 0.0
    private var lastStamp = 0.0
    private var fps = 0.0
    private var rootOrigin: Vec3?
    private let originSettle = Settle()

    public init(cameras: TrackerCameras = TrackerCameras()) {
        self.cameras = cameras
        filters = (0..<Landmarks.poseCount).map { _ in KalmanPoint() }
        missing = [Int](repeating: 0, count: Landmarks.poseCount)
        handFilters = [.left: (0..<Landmarks.handCount).map { _ in KalmanPoint() },
                       .right: (0..<Landmarks.handCount).map { _ in KalmanPoint() }]
        smoothBody = OneEuroGroup(count: Landmarks.poseCount)
        smoothHands = [.left: OneEuroGroup(count: Landmarks.handCount), .right: OneEuroGroup(count: Landmarks.handCount)]
    }

    /** Neue Quelle: Filter und Bezugspunkt neu. */
    public func reset() {
        lastStamp = 0
        rootOrigin = nil
        originSettle.reset()
        rootFilter.reset()
        filters.forEach { $0.reset() }
        for side in HandSide.allCases { handFilters[side]!.forEach { $0.reset() } }
        smoothBody.reset()
        for side in HandSide.allCases { smoothHands[side]!.reset() }
        smoothRoot.reset()
        hold.reset()
        handRules.reset()
        gate.reset()
        proportions.reset()
        standing.reset()
        face = nil
    }

    /** Proportionen des Avatars (BodyProportions.ratios aus rig.json); nil = aus der Person lernen. */
    public func setBodyModel(_ ratios: [Bone: Double]?) {
        proportions.setModel(ratios)
        proportions.reset()
    }

    /**
     * Alles neu (App: Stopp/Start, Kamerawechsel). Anders als im Browser lebt der Tracker ueber einen
     * Neustart hinweg; ohne diesen Schritt rechnete er beim ersten Bild mit dem Zustand von vor Minuten
     * weiter. Die Kameradaten bleiben.
     */
    public func resetAll() {
        reset()
        faceLost = 0
        fps = 0
        for i in missing.indices { missing[i] = 0 }
        for side in HandSide.allCases { handMissing[side] = 0 }
    }

    /** Aktuelle Position wird zum Bezugspunkt ("Position zuruecksetzen"). */
    public func recenter() {
        rootOrigin = nil
        originSettle.reset()
        standing.reset() // aufrecht stehen und zuruecksetzen: neuer Bezug fuer die Hoehe
    }

    public func step(_ frame: PoseFrame, now: Double? = nil, settings: TrackSettings) -> TrackFrame {
        step(TrackerInput(frame, now: now), settings: settings)
    }

    /** Das ganze Tracking fuer ein neues Bild. */
    public func step(_ d: TrackerInput, settings: TrackSettings) -> TrackFrame {
        cameras.setImageSize(width: d.width, height: d.height)
        let now = d.t

        let dt = lastStamp != 0 ? min(max((now - lastStamp) / 1000, 1e-3), 0.1) : 1.0 / 30.0
        if lastStamp != 0 { fps += (1 / dt - fps) * 0.1 }
        lastStamp = now

        let world = d.world
        let img = d.image
        let sigmaA = settings.sigmaA, sigmaZ = settings.sigmaZ
        let hands = trackHands(d.hands, img: img, dt: dt, settings: settings)

        // Gelenke ausserhalb des Bildes raet das Modell nur: nicht als Messung verwenden.
        var m = Measure.measureMono(world, img, cam: cameras.model)
        var limits = LimitReport()
        // Spruenge und vertauschte Seiten verwerfen, bevor sie den Filter verderben.
        if bodyRules { gate.step(&m.pts, &m.vis, time: now / 1000, report: &limits) }

        var raw = [Vec3?](repeating: nil, count: poseCount)
        var filtered = [Vec3?](repeating: nil, count: poseCount)
        for i in 0..<poseCount {
            let z = i < m.pts.count ? m.pts[i] : nil
            raw[i] = z
            missing[i] = z != nil ? 0 : missing[i] + 1
            if missing[i] > TrackerConstants.lostTimeoutFrames { filters[i].reset() }
            // Unsichere Messungen bekommen ein groesseres Messrauschen.
            let vis = i < m.vis.count ? m.vis[i] : 0
            filtered[i] = filters[i].step(z, dt: dt, sigmaA: sigmaA, sigmaZ: sigmaZ / max(vis, 0.1))
        }

        let rawRoot = m.root
        // Nullpunkt fuer die Bewegung im Raum erst, wenn die Messung ruhig ist (Settle).
        if rootOrigin == nil { rootOrigin = originSettle.step(rawRoot) }
        let root = rootFilter.step(rawRoot, dt: dt, sigmaA: sigmaA / 4, sigmaZ: sigmaZ * 3)

        // Letzte Stufe: adaptive Glaettung. In Ruhe ruhig, bei schneller Bewegung ohne viel Verzoegerung.
        let smooth = OneEuroParams.smoothing(settings.smoothing)
        let smoothed = smoothBody.step(filtered, dt: dt, params: smooth) ?? filtered
        var smoothedHands = HandPair<[Vec3]>()
        for side in HandSide.allCases {
            let h = smoothHands[side]!.step(hands.filtered[side], dt: dt, params: smooth)
            if let h, h.allSatisfy({ $0 != nil }) {
                smoothedHands[side] = h.map { $0! }
            } else {
                smoothedHands[side] = hands.filtered[side]
            }
        }
        // Was ein Koerper nicht kann: verlorene Teile einfrieren, Haende nicht in Rumpf und Kopf, Knie nicht
        // nach vorne durchknicken. Zuerst die Hand am Handgelenk festhalten, dann die Grenzen.
        // Dazu: Knochenlaengen und Gelenkwinkel (BodyConstraints), gemessen wird an der geglaetteten Pose.
        let heldPose = hold.step(smoothed, dt: dt)
        var constrained = heldPose
        if bodyRules {
            proportions.observe(smoothed)
            if let prior {
                constrained = applyPrior(constrained, visibility: m.vis, prior: prior, strength: priorStrength, report: &limits)
            }
            constrained = constrainBody(constrained, proportions: proportions, report: &limits)
        }
        var physical = limitBody(constrained, report: &limits)
        for side in HandSide.allCases {
            let wi = side == .left ? LM.lWr : LM.rWr
            let wrist = physical.flatMap { wi < $0.count ? $0[wi] : nil }
            smoothedHands[side] = hold.stepHand(side, hand: smoothedHands[side], wrist: wrist, dt: dt)
        }
        // Haende: Tiefe der Finger, Gelenkgrenzen, ganze Hand nicht in Rumpf, Kopf und der anderen Hand (HandRules)
        if bodyRules { handRules.apply(body: &physical, hands: &smoothedHands, report: &limits) }
        let smoothedFace = smoothFace(d.face, dt: dt, smoothing: settings.smoothing)
        let face = bodyRules ? limitFace(smoothedFace, report: &limits) : smoothedFace
        var smoothedRoot: Vec3?
        if let root {
            if let smooth {
                var p = smooth
                p.minCutoff = smooth.minCutoff / 2
                smoothedRoot = smoothRoot.step(root, dt: dt, params: p)
            } else {
                smoothedRoot = root
            }
        }

        return TrackFrame(
            img: img,
            handsImg: hands.img,
            personSeen: world != nil,
            raw: raw,
            filtered: physical ?? smoothed,
            rawHands: hands.raw,
            filteredHands: smoothedHands,
            limits: limits,
            rawRoot: rawRoot,
            root: smoothedRoot,
            origin: rootOrigin,
            // Hoehe nur, wenn die Huefte in diesem Bild gemessen ist: sonst haengt sie an der Schaetzung aus
            // Kopf und Schultern, und am Schreibtisch (sitzend, tiefer als beim Stehen) ginge der Avatar
            // in die Hocke. Ohne Koerperregeln wie im Browser-Prototyp.
            height: !bodyRules || (raw[LM.lHip] != nil && raw[LM.rHip] != nil)
                ? standing.step(smoothedRoot?.y, dt: dt) : nil,
            face: face,
            fps: fps
        )
    }

    /**
     * Kopf und Mund glaetten: je staerker die Glaettung, desto langsamer folgt der Kopf. Verliert das
     * Gesichtsmodell das Gesicht kurz, bleibt der letzte Stand faceHoldS stehen, danach nil.
     */
    private func smoothFace(_ m: FacePose?, dt: Double, smoothing: Double) -> FacePose? {
        guard let m else {
            faceLost += dt
            if faceLost > TrackerConstants.faceHoldS { face = nil }
            return face
        }
        faceLost = 0
        // Anteil des neuen Werts pro Bild, umgerechnet auf die Bildrate (bei 30 Bilder/s: 1 bis 0.25).
        let k = 1 - pow(1 - max(0.25, 1 - 0.75 * smoothing), dt * 30)
        face = face != nil ? mixFace(face, m, k) : m
        return face
    }

    private func trackHands(_ result: [HandDetection]?, img: [Landmark]?, dt: Double, settings: TrackSettings)
        -> (raw: HandPair<[Vec3]>, filtered: HandPair<[Vec3]>, img: [[Landmark]]) {
        let active = settings.fingers
        let measured = assignHands(result, img: img)
        var raw = HandPair<[Vec3]>()
        var filtered = HandPair<[Vec3]>()
        for side in HandSide.allCases {
            let z = measured[side]
            handMissing[side] = z != nil ? 0 : handMissing[side]! + 1
            if !active || handMissing[side]! > TrackerConstants.handTimeoutFrames {
                handFilters[side]!.forEach { $0.reset() }
                continue
            }
            raw[side] = z
            // Finger sind klein: Messrauschen entsprechend kleiner ansetzen.
            let pts = handFilters[side]!.enumerated().map { i, f in
                f.step(z.flatMap { i < $0.count ? $0[i] : nil }, dt: dt, sigmaA: settings.sigmaA, sigmaZ: settings.sigmaZ * 0.3)
            }
            filtered[side] = pts.allSatisfy { $0 != nil } ? pts.map { $0! } : nil
        }
        return (raw, filtered, result?.map(\.image) ?? [])
    }
}
