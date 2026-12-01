import Foundation

// Was das Live-Tracking der App sich merkt (wie stereo-store.ts im Browser): die Stereo-Kalibrierung
// mit den Kameras und Kameradaten, fuer die sie gilt, und die Schachbrett-Kalibrierung pro Kamera.
// Die Stereo-Kalibrierung gilt nur, solange dieselben Kameras mit denselben Kameradaten dastehen.

/** Gespeicherte Stereo-Kalibrierung. */
public struct SavedStereo: Codable, Equatable, Sendable {
    public var R: Mat3
    public var T: Vec3
    public var rms: Double
    public var baseline: Double
    public var pairs: Int
    /** Kennung der Kameras A und B (RemoteCamera.id) */
    public var cameraA: String
    public var cameraB: String
    /** Kameradaten zur Zeit der Kalibrierung, nil = aus dem Oeffnungswinkel */
    public var intrinsicsA: LensIntrinsics?
    public var intrinsicsB: LensIntrinsics?
    public var date: Date

    public init(_ c: StereoCalibration, cameraA: String, cameraB: String, intrinsicsA: LensIntrinsics?,
                intrinsicsB: LensIntrinsics?, date: Date = Date()) {
        R = c.R
        T = c.T
        rms = c.rms
        baseline = c.baseline
        pairs = c.pairs
        self.cameraA = cameraA
        self.cameraB = cameraB
        self.intrinsicsA = intrinsicsA
        self.intrinsicsB = intrinsicsB
        self.date = date
    }

    public var pose: StereoPose { StereoPose(R: R, T: T) }

    /** Gilt die Kalibrierung noch fuer diese Kameras und Kameradaten? Kleine Schwankungen der
     *  Brennweite (Geraet misst pro Bild) zaehlen nicht. */
    public func matches(cameraA a: String, cameraB b: String, intrinsicsA ka: LensIntrinsics?, intrinsicsB kb: LensIntrinsics?) -> Bool {
        a == cameraA && b == cameraB && Self.similar(ka, intrinsicsA) && Self.similar(kb, intrinsicsB)
    }

    /** Gleiche Kameradaten bis auf 2 % Brennweite und 0.02 Bildmittelpunkt, gleiches Seitenverhaeltnis. */
    public static func similar(_ x: LensIntrinsics?, _ y: LensIntrinsics?) -> Bool {
        switch (x, y) {
        case (nil, nil): return true
        case let (x?, y?):
            func near(_ u: Double, _ v: Double, _ tol: Double) -> Bool { abs(u - v) <= tol * max(abs(v), 1e-9) }
            return near(x.fx, y.fx, 0.02) && near(x.fy, y.fy, 0.02) && abs(x.cx - y.cx) < 0.02 && abs(x.cy - y.cy) < 0.02
                && abs(x.aspect - y.aspect) < 0.01 && x.views == y.views
        default: return false
        }
    }
}

/** Ablage in UserDefaults. */
public struct TrackingStore {
    public let defaults: UserDefaults
    public let prefix: String

    public init(defaults: UserDefaults = .standard, prefix: String = "tracking.") {
        self.defaults = defaults
        self.prefix = prefix
    }

    public func load<T: Decodable>(_ key: String, as type: T.Type = T.self) -> T? {
        defaults.data(forKey: prefix + key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }

    public func save<T: Encodable>(_ key: String, _ value: T?) {
        if let value, let data = try? JSONEncoder().encode(value) {
            defaults.set(data, forKey: prefix + key)
        } else {
            defaults.removeObject(forKey: prefix + key)
        }
    }

    public var stereo: SavedStereo? {
        get { load("stereo") }
        nonmutating set { save("stereo", newValue) }
    }

    public var settings: LiveTrackingSettings? {
        get { load("settings") }
        nonmutating set { save("settings", newValue) }
    }

    /** Schachbrett-Kalibrierung einer Kamera (nach RemoteCamera.id). */
    public func chessboard(for camera: String) -> LensIntrinsics? {
        let all: [String: LensIntrinsics] = load("chessboard") ?? [:]
        return all[camera]
    }

    public func setChessboard(_ k: LensIntrinsics?, for camera: String) {
        var all: [String: LensIntrinsics] = load("chessboard") ?? [:]
        all[camera] = k
        save("chessboard", all)
    }
}
