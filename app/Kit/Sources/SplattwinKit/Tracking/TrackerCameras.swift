import Foundation

// Was ueber die beiden Kameras A und B bekannt ist:
// Kameradaten (vom Geraet ueber die App oder aus der Schachbrett-Kalibrierung) oder, solange keine
// da sind, der Oeffnungswinkel. Daraus entsteht das CameraModel, mit dem der Tracker rechnet.

/** Kamera A (Hauptkamera) oder B (zweite Kamera fuer Stereo). */
public enum TrackCamera: String, CaseIterable, Codable, Sendable {
    case a = "A"
    case b = "B"
}

/** Kameradaten bezogen auf Bildbreite und -hoehe (0..1) wie Intrinsics in contracts/. */
public struct LensIntrinsics: Codable, Equatable, Sendable {
    public var fx: Double
    public var fy: Double
    public var cx: Double
    public var cy: Double
    /** OpenCV-Verzeichnung k1, k2, p1, p2, k3; Kameras der App: Nullen (Bild schon entzerrt) */
    public var dist: [Double]
    /** Bildgroesse, bei der gemessen wurde (Pixel) */
    public var width: Int
    public var height: Int
    /** Anzahl Schachbrett-Ansichten; 0 = vom Geraet bzw. geschaetzt */
    public var views: Int
    /** "device", "fov" oder "chessboard" */
    public var source: String

    public init(fx: Double, fy: Double, cx: Double, cy: Double, dist: [Double] = [0, 0, 0, 0, 0],
                width: Int, height: Int, views: Int = 0, source: String) {
        self.fx = fx
        self.fy = fy
        self.cx = cx
        self.cy = cy
        self.dist = dist.count == 5 ? dist : [0, 0, 0, 0, 0]
        self.width = width
        self.height = height
        self.views = views
        self.source = source
    }

    /** Kameradaten, wie die App sie pro Kamera meldet (CameraStatus.intrinsics): ohne Verzeichnung. */
    public init(_ k: Intrinsics, width: Int, height: Int) {
        self.init(fx: k.fx, fy: k.fy, cx: k.cx, cy: k.cy, width: width, height: height, views: 0, source: k.source)
    }

    var aspect: Double { height > 0 ? Double(width) / Double(height) : 0 }
}

/** Kameradaten beider Kameras und daraus das Kameramodell fuer den Tracker. */
public struct TrackerCameras: Sendable {
    public var intrinsics: [TrackCamera: LensIntrinsics] = [:]
    /** vertikaler Oeffnungswinkel in Grad, falls keine Kameradaten da sind */
    public var fov: [TrackCamera: Double] = [.a: 50, .b: 40]
    /** Bildbreite / Bildhoehe, nachgefuehrt aus den Bildern (PoseFrame) */
    public var aspect: [TrackCamera: Double] = [.a: 16.0 / 9.0, .b: 16.0 / 9.0]

    public init() {}

    /** Brennweite in Bildhoehen: gemessen, falls bekannt, sonst aus dem Oeffnungswinkel. */
    public func focal(_ cam: TrackCamera) -> Double {
        if let k = intrinsics[cam] { return k.fy }
        let deg = fov[cam] ?? 50
        return Stereo.focalFromFov(deg != 0 ? deg : 50)
    }

    public func model(_ cam: TrackCamera) -> CameraModel {
        let aspect = aspect[cam] ?? 16.0 / 9.0
        if let k = intrinsics[cam] {
            return .calibrated(aspect: aspect, fx: k.fx, fy: k.fy, cx: k.cx, cy: k.cy, dist: k.dist)
        }
        return .pinhole(aspect: aspect, focal: focal(cam))
    }

    /**
     * Punkt im System der Kamera (Meter, y nach unten, z in Blickrichtung) -> Bildpunkt 0..1 von oben links,
     * das Gegenstueck zu model(cam).normalize ohne Verzeichnung (fuer die Vorschau). nil hinter der Kamera.
     */
    public func project(_ cam: TrackCamera, _ p: Vec3) -> (x: Double, y: Double)? {
        guard p.z > 1e-3 else { return nil }
        if let k = intrinsics[cam] { return (k.fx * p.x / p.z + k.cx, k.fy * p.y / p.z + k.cy) }
        let f = focal(cam), a = aspect[cam] ?? 16.0 / 9.0
        return (p.x / p.z * f / a + 0.5, p.y / p.z * f + 0.5)
    }

    /** Seitenverhaeltnis aus der Bildgroesse nachfuehren (ungueltige Groessen ignorieren). */
    public mutating func setImageSize(_ cam: TrackCamera, width: Int, height: Int) {
        guard width > 0, height > 0 else { return }
        aspect[cam] = Double(width) / Double(height)
    }

    /**
     * Kameradaten der App uebernehmen (wie adoptAppCamera in pages/tracking/main.ts). Eine
     * Schachbrett-Kalibrierung fuer dasselbe Seitenverhaeltnis wird nicht ueberschrieben: Sie kennt
     * auch die Verzeichnung, die das Geraet nicht korrigiert. Liefert true, wenn sich etwas geaendert hat.
     */
    @discardableResult
    public mutating func adopt(_ cam: TrackCamera, app k: LensIntrinsics?) -> Bool {
        guard let k, k != intrinsics[cam] else { return false }
        if let have = intrinsics[cam], have.views > 0, abs(have.aspect - k.aspect) < 0.01 { return false }
        intrinsics[cam] = k
        return true
    }
}
