import Foundation

// Was ueber die Kamera bekannt ist:
// Kameradaten (vom Geraet ueber die App oder aus der Schachbrett-Kalibrierung) oder, solange keine
// da sind, der Oeffnungswinkel. Daraus entsteht das CameraModel, mit dem der Tracker rechnet.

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

/** Kameradaten der Kamera und daraus das Kameramodell fuer den Tracker. */
public struct TrackerCameras: Sendable {
    public var intrinsics: LensIntrinsics?
    /** vertikaler Oeffnungswinkel in Grad, falls keine Kameradaten da sind */
    public var fov = 50.0
    /** Bildbreite / Bildhoehe, nachgefuehrt aus den Bildern (PoseFrame) */
    public var aspect = 16.0 / 9.0

    public init() {}

    /** Brennweite in Bildhoehen: gemessen, falls bekannt, sonst aus dem Oeffnungswinkel. */
    public var focal: Double {
        if let k = intrinsics { return k.fy }
        return LensMath.focalFromFov(fov != 0 ? fov : 50)
    }

    public var model: CameraModel {
        if let k = intrinsics {
            return .calibrated(aspect: aspect, fx: k.fx, fy: k.fy, cx: k.cx, cy: k.cy, dist: k.dist)
        }
        return .pinhole(aspect: aspect, focal: focal)
    }

    /** Seitenverhaeltnis aus der Bildgroesse nachfuehren (ungueltige Groessen ignorieren). */
    public mutating func setImageSize(width: Int, height: Int) {
        guard width > 0, height > 0 else { return }
        aspect = Double(width) / Double(height)
    }

    /**
     * Kameradaten der App uebernehmen (wie adoptAppCamera in pages/tracking/main.ts). Eine
     * Schachbrett-Kalibrierung fuer dasselbe Seitenverhaeltnis wird nicht ueberschrieben: Sie kennt
     * auch die Verzeichnung, die das Geraet nicht korrigiert. Liefert true, wenn sich etwas geaendert hat.
     */
    @discardableResult
    public mutating func adopt(app k: LensIntrinsics?) -> Bool {
        guard let k, k != intrinsics else { return false }
        if let have = intrinsics, have.views > 0, abs(have.aspect - k.aspect) < 0.01 { return false }
        intrinsics = k
        return true
    }
}
