import Foundation

// Tracking pro Bild, Port der reinen Logik von tracker.ts aus dem Browser-Prototyp (Git-Tag browser-prototyp) (ohne Video und Erkennung):
// die App gibt die PoseFrames beider Kameras hinein (stepA, stepB), heraus kommt ein TrackFrame.
//
// Eine Kamera:   die Erkennung schaetzt die 3D-Pose, ein Kalman-Filter pro Gelenk glaettet.
// Zwei Kameras:  nach der Stereo-Kalibrierung trianguliert; ein Extended Kalman Filter fuehrt
//                beide Kameras zusammen, jede zu ihrem eigenen Aufnahmezeitpunkt.
//
// Zeiten intern in Millisekunden wie im Original (EKF, Kalibrierung), damit gleiche Eingaben gleiche
// Zahlen ergeben. Die Einstiege mit PoseFrame rechnen die Sekunden der Mac-Uhr um.

/** Einstellungen pro Bild (TrackSettings in tracker.ts). */
public struct TrackSettings: Equatable, Sendable, Codable {
    /** Prozessrauschen in m/s^2 */
    public var sigmaA: Double
    /** Messrauschen in m */
    public var sigmaZ: Double
    public var fingers: Bool
    /** Kopf und Mund mit dem Gesichtsmodell (nur Kamera A; entscheidet der Aufrufer bei der Erkennung) */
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

/** Stand der Stereo-Kalibrierung. */
public enum CalibrationProgress: Equatable, Sendable {
    case collecting(left: Double, frames: Int)
    case done(StereoCalibration)
    case failed(String)
}

/** Ein Bild einer Kamera fuer den Tracker (Detection in detection.ts). */
public struct TrackerInput: Sendable {
    /** Zeitpunkt, zu dem das Bild abgeholt wurde, in ms */
    public var t: Double
    /** Aufnahmezeit des Bildes in ms (fuer den EKF) */
    public var stamp: Double
    public var width: Int
    public var height: Int
    public var image: [Landmark]?
    public var world: [Landmark]?
    /** nil = Handmodell lief nicht */
    public var hands: [HandDetection]?
    public var face: FacePose?

    public init(t: Double, stamp: Double, width: Int = 0, height: Int = 0, image: [Landmark]?, world: [Landmark]?,
                hands: [HandDetection]? = nil, face: FacePose? = nil) {
        self.t = t
        self.stamp = stamp
        self.width = width
        self.height = height
        self.image = image
        self.world = world
        self.hands = hands
        self.face = face
    }

    /** Aus einem PoseFrame: Sekunden der Mac-Uhr -> ms. now: Zeitpunkt der Uebergabe (Sekunden), sonst die Aufnahmezeit. */
    public init(_ f: PoseFrame, now: Double? = nil) {
        self.init(t: (now ?? f.stamp) * 1000, stamp: f.stamp * 1000, width: f.width, height: f.height,
                  image: f.image, world: f.world, hands: f.hands, face: f.face)
    }
}

public enum TrackMode: String, Codable, Sendable {
    case mono
    case stereo
}

/** Ergebnis eines Bildes von Kamera A. */
public struct TrackFrame: Sendable {
    /** Bildpunkte von Kamera A, fuer die Vorschau */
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
    public var mode: TrackMode
    public var nTri: Int
    /** Wechsel zwischen Stereo und einer Kamera seit dem Start (jeder setzt den Filter zurueck) */
    public var modeSwitches: Int
    /** Alter des letzten Bildes von Kamera B in ms (Aufnahmezeit A minus B), nil ohne B */
    public var lagB: Double?
    public var fused: Int
    public var rejected: Int
    public var fps: Double
    public var calibration: CalibrationProgress?
}

/** Ergebnis eines neuen Bildes von Kamera B (nur fuer die Vorschau). */
public struct TrackFrameB: Sendable {
    public var img: [Landmark]?
    public var handsImg: [[Landmark]]
}

/** Konstanten wie in tracker.ts */
public enum TrackerConstants {
    /** aelter darf das Bild der zweiten Kamera nicht sein (ms) */
    public static let staleMs = 200.0
    /** So lange bleibt der EKF im Stereo-Modus, wenn Kamera B kurz ausfaellt (ms): Kamera A korrigiert
     *  allein weiter. Ohne diese Spanne setzte jeder kurze Aussetzer den Filter zurueck. */
    public static let stereoHoldMs = 1500.0
    /** Hoechstens so viel aelter (Aufnahmezeit) darf das Bild von Kamera B sein als das von A (ms) */
    public static let maxLagMs = 250.0
    /** so lange haelt der Kopf seine Haltung, wenn das Gesicht kurz fehlt (s) */
    public static let faceHoldS = 0.4
    /** danach gilt ein Gelenk als unbekannt (Ruhepose) */
    public static let lostTimeoutFrames = 30
    /** so lange laeuft eine verlorene Hand per Vorhersage weiter */
    public static let handTimeoutFrames = 15
    /** Dauer der Stereo-Kalibrierung in s */
    public static let calibSeconds = 12.0
}

/** Das Tracking beider Kameras. Nicht threadsicher: alle Aufrufe vom selben Strang. */
public final class LiveTracker {
    /** Relative Pose von Kamera B nach der Kalibrierung, nil = eine Kamera */
    public var stereo: StereoPose?
    /** Kameradaten; das Seitenverhaeltnis folgt den Bildern */
    public var cameras: TrackerCameras
    /** Mit dem Messband gemessener Kameraabstand in m (App), legt den Massstab genauer fest. */
    public var measuredBaseline: () -> Double?

    private let poseCount = Landmarks.poseCount
    private let handCount = Landmarks.handCount
    private let ekf = SkeletonEKF(count: Landmarks.poseCount)
    private let filters: [KalmanPoint]
    private let rootFilter = KalmanPoint()
    private var missing: [Int]
    private let handFilters: [HandSide: [KalmanPoint]]
    private var handMissing: [HandSide: Int] = [.left: 0, .right: 0]
    // Letzte Glaettung nach Kalman/EKF (One-Euro): Skelett, Haende, Position im Raum
    private let smoothBody: OneEuroGroup
    private let smoothHands: [HandSide: OneEuroGroup]
    private let smoothRoot = OneEuroPoint()
    /** Verlorene Gelenke einfrieren statt in die Ruhehaltung springen lassen. */
    private let hold = PoseHold()
    private let handRules = HandRules()
    /** Sprungsperre und vertauschte Glieder auf der Messung (eine Kamera) */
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
    private var lastMode: TrackMode = .mono
    private var lastStereoAt = -Double.infinity
    private var modeSwitches = 0
    private var lastStampB: Double?
    private var lastStampA: Double?
    /** start nil = beginnt mit dem naechsten Bild von A (Zeitachse der Bilder). */
    private var collecting: (start: Double?, frames: [CalibrationFrame])?
    /** Rechnung im Hintergrund (deferSolve): fertig gesammelte Bilder, abgeholt von der Sitzung. */
    private var pendingSolve: [CalibrationFrame]?
    /** Zaehlt Start, Abbruch und Neubeginn der Kalibrierung; eine spaete Rechnung mit alter Nummer verfaellt. */
    public private(set) var calibrationRun = 0
    /**
     * true: Stereo.calibrate laeuft nicht in stepA (blockiert sonst die Warteschlange, im Debug-Build
     * Sekunden), sondern der Aufrufer holt die Bilder mit takePendingCalibration ab und gibt das
     * Ergebnis mit finishCalibration zurueck.
     */
    public var deferSolve = false
    // Letzter Stand von Kamera B
    private var bStamp = -Double.infinity
    private var bWorld: [Landmark]?
    private var bImg: [Landmark]?
    private var bRejected = 0
    /** Haende von Kamera B in Achsen des Avatars von Kamera A (nur mit Stereo-Kalibrierung) */
    private var bHands = HandPair<[Vec3]>()

    public init(cameras: TrackerCameras = TrackerCameras(), measuredBaseline: @escaping () -> Double? = { nil }) {
        self.cameras = cameras
        self.measuredBaseline = measuredBaseline
        filters = (0..<Landmarks.poseCount).map { _ in KalmanPoint() }
        missing = [Int](repeating: 0, count: Landmarks.poseCount)
        handFilters = [.left: (0..<Landmarks.handCount).map { _ in KalmanPoint() },
                       .right: (0..<Landmarks.handCount).map { _ in KalmanPoint() }]
        smoothBody = OneEuroGroup(count: Landmarks.poseCount)
        smoothHands = [.left: OneEuroGroup(count: Landmarks.handCount), .right: OneEuroGroup(count: Landmarks.handCount)]
    }

    public var calibrating: Bool { collecting != nil }
    public var mode: TrackMode { lastMode }

    /** Neue Quelle fuer Kamera A: Filter und Bezugspunkt neu. */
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

    /** Neue Quelle fuer Kamera B. */
    public func resetB() {
        bStamp = -Double.infinity
    }

    /**
     * Alles neu (App: Stopp/Start, Kamerawechsel). Anders als im Browser lebt der Tracker ueber einen
     * Neustart hinweg; ohne diesen Schritt rechnete der EKF beim ersten Bild mit dem Zustand von vor
     * Minuten weiter. Stereo-Pose, Kameradaten und eine laufende Kalibrierung bleiben.
     */
    public func resetAll() {
        reset()
        resetB()
        ekf.reset()
        lastMode = .mono
        lastStereoAt = -Double.infinity
        lastStampA = nil
        lastStampB = nil
        bRejected = 0
        bWorld = nil
        bImg = nil
        bHands = HandPair()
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

    /** Startet die Stereo-Kalibrierung (now in ms, gleiche Zeitachse wie TrackerInput.t). */
    public func startCalibration(now: Double) {
        stereo = nil
        collecting = (now, [])
        pendingSolve = nil
        calibrationRun += 1
    }

    /** Startet die Stereo-Kalibrierung; die 12 s zaehlen ab dem naechsten Bild von A, auf dessen Zeitachse. */
    public func startCalibration() {
        stereo = nil
        collecting = (nil, [])
        pendingSolve = nil
        calibrationRun += 1
    }

    public func cancelCalibration() {
        collecting = nil
        pendingSolve = nil
        calibrationRun += 1
    }

    /** Mit deferSolve: fertig gesammelte Bilder zum Rechnen (einmal), mit der Nummer der Kalibrierung. */
    public func takePendingCalibration() -> (run: Int, frames: [CalibrationFrame])? {
        guard let frames = pendingSolve else { return nil }
        pendingSolve = nil
        return (calibrationRun, frames)
    }

    /**
     * Mit deferSolve: Ergebnis der Hintergrundrechnung uebernehmen. nil, wenn die Kalibrierung inzwischen
     * neu gestartet oder abgebrochen wurde (die Rechnung verfaellt).
     */
    public func finishCalibration(run: Int, result: Result<StereoCalibration, Error>) -> CalibrationProgress? {
        guard run == calibrationRun, collecting == nil else { return nil }
        return apply(result)
    }

    /** Ergebnis der Rechnung: Massstab aus dem gemessenen Abstand, Stereo-Pose setzen. */
    private func apply(_ result: Result<StereoCalibration, Error>) -> CalibrationProgress {
        switch result {
        case var .success(r):
            // Gemessener Kameraabstand aus der App: genauer als die Koerperschaetzung. Die Richtung der
            // Verschiebung bleibt, nur ihre Laenge wird ersetzt.
            if let measured = measuredBaseline(), measured > 0, r.baseline > 0 {
                r.T = VecMath.scale(r.T, measured / r.baseline)
                r.baseline = measured
            }
            stereo = StereoPose(R: r.R, T: r.T)
            return .done(r)
        case let .failure(error):
            return .failed((error as? LocalizedError)?.errorDescription ?? "\(error)")
        }
    }

    // MARK: Kamera B

    /** Kamera B: Ergebnis mit Zeitstempel merken, EKF zum Aufnahmezeitpunkt von B korrigieren. */
    @discardableResult
    public func stepB(_ d: TrackerInput, settings: TrackSettings) -> TrackFrameB {
        cameras.setImageSize(.b, width: d.width, height: d.height)
        bWorld = d.world
        bImg = d.image
        bStamp = d.t
        // Finger auch von B: springen ein, wenn Kamera A eine Hand nicht sieht (z.B. verdeckt).
        var handsImg: [[Landmark]] = []
        bHands = HandPair()
        if settings.fingers, let hands = d.hands {
            handsImg = hands.map(\.image)
            if let stereo {
                let measured = assignHands(hands, img: bImg)
                for side in HandSide.allCases {
                    bHands[side] = measured[side]?.map { fromCamB($0, stereo.R) }
                }
            }
        }
        lastStampB = d.stamp
        let lag = lastStampA.map { $0 - d.stamp } ?? 0
        // Betrag: ein Stempel weit in der Zukunft (z.B. Geraetezeit vor dem Uhrabgleich) zaehlt nicht als frisch.
        if let stereo, lastMode == .stereo, abs(lag) < TrackerConstants.maxLagMs {
            let obs = Measure.buildObs(bWorld, bImg, cam: cameras.model(.b), R: stereo.R)
            ekf.updateCamera(t: d.stamp, obs: obs, R: stereo.R, T: stereo.T,
                             params: EKFParams(sigmaA: settings.sigmaA, sigmaZ: settings.sigmaZ))
            bRejected = ekf.rejected
        }
        return TrackFrameB(img: bImg, handsImg: handsImg)
    }

    @discardableResult
    public func stepB(_ frame: PoseFrame, now: Double? = nil, settings: TrackSettings) -> TrackFrameB {
        stepB(TrackerInput(frame, now: now), settings: settings)
    }

    // MARK: Kamera A

    public func stepA(_ frame: PoseFrame, now: Double? = nil, settings: TrackSettings) -> TrackFrame {
        stepA(TrackerInput(frame, now: now), settings: settings)
    }

    /** Kamera A: das ganze Tracking fuer ein neues Bild. */
    public func stepA(_ d: TrackerInput, settings: TrackSettings) -> TrackFrame {
        cameras.setImageSize(.a, width: d.width, height: d.height)
        let now = d.t

        let dt = lastStamp != 0 ? min(max((now - lastStamp) / 1000, 1e-3), 0.1) : 1.0 / 30.0
        if lastStamp != 0 { fps += (1 / dt - fps) * 0.1 }
        lastStamp = now

        let world = d.world
        let img = d.image
        let sigmaA = settings.sigmaA, sigmaZ = settings.sigmaZ
        lastStampA = d.stamp
        let lagB = lastStampB.map { d.stamp - $0 }
        let bFresh = abs(now - bStamp) < TrackerConstants.staleMs && (lagB == nil || abs(lagB!) < TrackerConstants.maxLagMs)
        let hands = trackHands(d.hands, img: img, dt: dt, settings: settings, bFresh: bFresh)

        let calibration = collecting != nil ? collect(now: now, worldA: world, imgA: img, worldB: bFresh ? bWorld : nil, imgB: bImg) : nil

        let camA = cameras.model(.a)
        // Gelenke ausserhalb des Bildes raet das Modell nur: nicht als Messung verwenden.
        var stereoM: PoseMeasurement?
        if let stereo, let world, let img, bFresh, let bw = bWorld, let bi = bImg {
            stereoM = Measure.measureStereo(world, img, bw, bi, pose: stereo, camA: camA, camB: cameras.model(.b))
        }
        if stereoM != nil { lastStereoAt = now }
        // Kurzer Ausfall von B: im Stereo-Modus bleiben, A korrigiert den EKF allein.
        let holding = stereoM == nil && stereo != nil && lastMode == .stereo && world != nil && img != nil
            && now - lastStereoAt < TrackerConstants.stereoHoldMs
        let mode: TrackMode = stereoM != nil || holding ? .stereo : .mono
        var m = stereoM ?? Measure.measureMono(world, img, cam: camA)
        var limits = LimitReport()
        // Eine Kamera: Spruenge und vertauschte Seiten verwerfen, bevor sie den Filter verderben
        // (bei Stereo prueft der EKF die Messungen selbst).
        if bodyRules, mode == .mono { gate.step(&m.pts, &m.vis, time: now / 1000, report: &limits) }
        if mode != lastMode {
            modeSwitches += 1
            // Die Positionen beider Verfahren sind nicht deckungsgleich: neu einmitten.
            lastMode = mode
            rootOrigin = nil
            originSettle.reset()
            rootFilter.reset()
            standing.reset()
            ekf.reset()
        }

        // Zwei Kameras: Kamera A korrigiert den EKF, unbekannte Gelenke starten bei der Triangulation.
        var fused: [Vec3?]?
        var fusedRoot: Vec3?
        var rejected = 0
        if mode == .stereo {
            // Beim Halten liegt keine Triangulation vor: neue Gelenke starten bei der Einzelschaetzung des EKF.
            let absPts: [Vec3?]? = holding ? nil : (m.abs ?? [])
            let obs = Measure.buildObs(world, img, cam: camA, R: nil)
            let initial: ((Int) -> Vec3?)? = absPts.map { a in { i in i < a.count ? a[i] : nil } }
            ekf.updateCamera(t: d.stamp, obs: obs, R: .identity, T: Vec3(0, 0, 0),
                             params: EKFParams(sigmaA: sigmaA, sigmaZ: sigmaZ, initial: initial))
            rejected = ekf.rejected + bRejected
            let f = ekf.positions()
            fused = f
            if let l = f[LM.lHip], let r = f[LM.rHip] {
                fusedRoot = VecMath.scale(VecMath.add(l, r), 0.5)
            } else {
                fusedRoot = ekf.offset
            }
        }

        var raw = [Vec3?](repeating: nil, count: poseCount)
        var filtered = [Vec3?](repeating: nil, count: poseCount)
        for i in 0..<poseCount {
            let z = i < m.pts.count ? m.pts[i] : nil
            raw[i] = z
            if let fused {
                if let f = fused[i], let fusedRoot { filtered[i] = Landmarks.camToThree(VecMath.sub(f, fusedRoot)) }
                continue
            }
            missing[i] = z != nil ? 0 : missing[i] + 1
            if missing[i] > TrackerConstants.lostTimeoutFrames { filters[i].reset() }
            // Unsichere Messungen bekommen ein groesseres Messrauschen.
            let vis = i < m.vis.count ? m.vis[i] : 0
            filtered[i] = filters[i].step(z, dt: dt, sigmaA: sigmaA, sigmaZ: sigmaZ / max(vis, 0.1))
        }

        let rawRoot = m.root
        // Nullpunkt fuer die Bewegung im Raum erst, wenn die Messung ruhig ist (Settle).
        if rootOrigin == nil { rootOrigin = originSettle.step(rawRoot) }
        let root: Vec3?
        if fused != nil {
            root = fusedRoot.map { Vec3($0.x, -$0.y, -$0.z) }
        } else {
            root = rootFilter.step(rawRoot, dt: dt, sigmaA: sigmaA / 4, sigmaZ: sigmaZ * 3)
        }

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
            mode: mode,
            nTri: m.nTri,
            modeSwitches: modeSwitches,
            lagB: lagB,
            fused: fused?.reduce(0) { $0 + ($1 != nil ? 1 : 0) } ?? 0,
            rejected: rejected,
            fps: fps,
            calibration: calibration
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

    private func trackHands(_ result: [HandDetection]?, img: [Landmark]?, dt: Double, settings: TrackSettings, bFresh: Bool)
        -> (raw: HandPair<[Vec3]>, filtered: HandPair<[Vec3]>, img: [[Landmark]]) {
        let active = settings.fingers
        var measured = assignHands(result, img: img)
        // Sieht Kamera A eine Hand nicht, aber B: deren Finger nehmen.
        if bFresh { for side in HandSide.allCases where measured[side] == nil { measured[side] = bHands[side] } }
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

    /** Sammelt waehrend der Kalibrierung Gelenke, die beide Kameras sicher sehen. */
    private func collect(now: Double, worldA: [Landmark]?, imgA: [Landmark]?, worldB: [Landmark]?, imgB: [Landmark]?) -> CalibrationProgress {
        guard var c = collecting else { return .failed("") }
        let start = c.start ?? now
        c.start = start
        if let worldA, let imgA, let worldB, let imgB,
           let frame = Measure.calibrationFrame(worldA, imgA, worldB, imgB, camA: cameras.model(.a), camB: cameras.model(.b)) {
            c.frames.append(frame)
        }
        collecting = c
        let left = TrackerConstants.calibSeconds - (now - start) / 1000
        if left > 0 { return .collecting(left: left, frames: c.frames.count) }
        collecting = nil
        if deferSolve {
            pendingSolve = c.frames
            return .collecting(left: 0, frames: c.frames.count)
        }
        return apply(Result { try Stereo.calibrate(c.frames) })
    }
}

/**
 * Punkt in Achsen des Avatars, gemessen von Kamera B -> Achsen des Avatars von Kamera A.
 * Avatar-Achsen = Kameraachsen mit gespiegeltem y und z (D = diag(1, -1, -1)), also D R^T D.
 */
func fromCamB(_ p: Vec3, _ R: Mat3) -> Vec3 {
    let q = R.mulT(Vec3(p.x, -p.y, -p.z))
    return Vec3(q.x, -q.y, -q.z)
}
