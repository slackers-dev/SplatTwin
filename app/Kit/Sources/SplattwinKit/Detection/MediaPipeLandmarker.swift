import CoreGraphics
import CoreImage
import CoreML
import CoreVideo
import Foundation

// Koerperpunkte mit dem Landmarkenmodell von MediaPipe (BlazePose heavy) auf einem Ausschnitt um die
// Person, wie die Pose-Pipeline von MediaPipe selbst: Ausschnitt (gedrehtes Quadrat) auf 256 x 256
// bringen, Modell rechnen, Punkte zurueck ins ganze Bild. Den Ausschnitt fuer das naechste Bild liefern
// die Hilfspunkte 33 (Mitte der Huefte) und 34 (Radius und Richtung des Koerpers) des Modells selbst;
// nur wenn die Person verloren ist, sucht Apple Vision sie im ganzen Bild (statt des Personendetektors
// von MediaPipe, siehe ROI.fromBody).
//
// Das Modell kommt aus scripts/mediapipe-coreml/convert.py (data/models/PoseLandmarksHeavy.mlpackage).
// Achsen wie bei MediaPipe: Bildpunkte 0..1 mit Ursprung oben links, Welt in Metern, Ursprung Mitte der
// Huefte, x rechts im Bild, y unten, z von der Kamera weg. Das passt direkt zu Landmark.

/** Gedrehtes Quadrat im aufrechten Bild, in Pixeln, Ursprung oben links. rotation in Radiant: um so viel
 *  ist der Ausschnitt gedreht (0 = Person steht aufrecht). */
public struct PoseROI: Equatable, Sendable {
    public var centerX: Double
    public var centerY: Double
    public var size: Double
    public var rotation: Double

    public init(centerX: Double, centerY: Double, size: Double, rotation: Double) {
        self.centerX = centerX
        self.centerY = centerY
        self.size = size
        self.rotation = rotation
    }

    /** Wie RectTransformationCalculator in MediaPipe (scale 1.25, square_long) */
    static let scale = 1.25

    /** Punkt im Ausschnitt (Pixel des 256er-Eingangs) -> Pixel im ganzen Bild */
    func toImage(u: Double, v: Double, input: Double) -> (x: Double, y: Double) {
        let dx = (u / input - 0.5) * size, dy = (v / input - 0.5) * size
        let c = cos(rotation), s = sin(rotation)
        return (centerX + c * dx - s * dy, centerY + s * dx + c * dy)
    }

    /** Drehung, die den Vektor von (x0, y0) nach (x1, y1) nach oben zeigen laesst (Pixel, y unten),
     *  wie AlignmentPointsRectsCalculator mit target_angle 90 Grad */
    static func rotation(x0: Double, y0: Double, x1: Double, y1: Double) -> Double {
        normalize(Double.pi / 2 - atan2(-(y1 - y0), x1 - x0))
    }

    static func normalize(_ a: Double) -> Double {
        a - 2 * Double.pi * ((a + Double.pi) / (2 * Double.pi)).rounded(.down)
    }

    /**
     * Ausschnitt aus den 33 Bildpunkten einer Vision-Person (0..1). Mitte = Mitte der Huefte, Radius =
     * weitester erkannter Punkt mal 1.15 (Vision kennt weder Scheitel noch Zehen), Richtung Huefte ->
     * Schultern. Ohne Huefte (Person nah an der Kamera) liegt die Mitte eine Schulterbreite unter den
     * Schultern. nil, wenn weder Huefte noch Schultern erkannt sind.
     */
    static func fromBody(_ points: [Landmark], width: Int, height: Int) -> PoseROI? {
        guard points.count >= PoseIndex.count else { return nil }
        let w = Double(width), h = Double(height)
        func px(_ i: Int) -> (x: Double, y: Double)? {
            points[i].visibility > 0 ? (points[i].x * w, points[i].y * h) : nil
        }
        func mid(_ a: (x: Double, y: Double), _ b: (x: Double, y: Double)) -> (x: Double, y: Double) {
            ((a.x + b.x) / 2, (a.y + b.y) / 2)
        }
        let shoulders = px(11).flatMap { l in px(12).map { mid(l, $0) } }
        let shoulderWidth = px(11).flatMap { l in px(12).map { hypot(l.x - $0.x, l.y - $0.y) } }
        var center: (x: Double, y: Double)
        if let l = px(23), let r = px(24) {
            center = mid(l, r)
        } else if let shoulders, let shoulderWidth {
            center = (shoulders.x, shoulders.y + shoulderWidth)
        } else {
            return nil
        }
        var radius = 0.0
        for i in 0..<PoseIndex.count {
            guard let p = px(i) else { continue }
            radius = max(radius, hypot(p.x - center.x, p.y - center.y))
        }
        if let shoulderWidth { radius = max(radius, 2 * shoulderWidth) }
        radius *= 1.15
        guard radius > 8 else { return nil }
        let up = shoulders ?? (center.x, center.y - radius)
        return PoseROI(centerX: center.x, centerY: center.y, size: 2 * radius * scale,
                       rotation: rotation(x0: center.x, y0: center.y, x1: up.x, y1: up.y))
    }
}

/** Ergebnis fuer einen Ausschnitt */
struct LandmarkerResult {
    /** 33 Bildpunkte (0..1, Ursprung oben links) */
    var image: [Landmark]
    /** 33 Weltpunkte (Meter) */
    var world: [Landmark]
    /** Person im Ausschnitt, 0..1 */
    var score: Double
    /** Ausschnitt fuer das naechste Bild (aus den Hilfspunkten 33 und 34) */
    var next: PoseROI
    /** Hilfspunkte 33 und 34 in Pixeln des ganzen Bildes (fuer die Glaettung des Ausschnitts) */
    var aux: [(x: Double, y: Double)] = []
}

/** Nicht threadsicher: eine Instanz pro Warteschlange (pro Kamera). */
public final class MediaPipeLandmarker {
    static let input = 256
    /** Unter diesem Score gilt die Person im Ausschnitt als verloren (min_pose_presence_confidence) */
    static let minScore = 0.5
    /** Ort des Modells im Projektordner (erzeugt von scripts/mediapipe-coreml/convert.py) */
    public static let defaultModelPath = "data/models/PoseLandmarksHeavy.mlpackage"

    private let model: MLModel
    private let context = CIContext(options: [.workingColorSpace: NSNull(), .cacheIntermediates: false])
    private var buffer: CVPixelBuffer?
    private let black = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: MediaPipeLandmarker.input,
                                                                    height: MediaPipeLandmarker.input))

    init(modelURL: URL) throws {
        let config = MLModelConfiguration()
        config.computeUnits = .all
        model = try MLModel(contentsOf: Self.compiled(modelURL), configuration: config)
    }

    // MARK: Modell uebersetzen (einmal pro Programmlauf)

    private static let compileLock = NSLock()
    private static var compiledURLs: [URL: URL] = [:]

    /** .mlpackage -> .mlmodelc (einmal pro Programmlauf, dauert ein paar Sekunden); .mlmodelc direkt */
    static func compiled(_ url: URL) throws -> URL {
        if url.pathExtension == "mlmodelc" { return url }
        compileLock.lock()
        defer { compileLock.unlock() }
        if let done = compiledURLs[url] { return done }
        let done = try MLModel.compileModel(at: url)
        compiledURLs[url] = done
        return done
    }

    // MARK: Erkennung

    /** Rechnet einen Ausschnitt. `upright`: aufrechtes Bild mit Ausdehnung (0, 0, width, height). */
    func run(_ upright: CIImage, width: Int, height: Int, roi: PoseROI) -> LandmarkerResult? {
        guard let pixels = crop(upright, height: height, roi: roi),
              let input = try? MLDictionaryFeatureProvider(dictionary: ["image": MLFeatureValue(pixelBuffer: pixels)]),
              let out = try? model.prediction(from: input),
              let lm = out.featureValue(for: "landmarks")?.multiArrayValue,
              let world = out.featureValue(for: "world")?.multiArrayValue,
              let score = out.featureValue(for: "score")?.multiArrayValue,
              lm.count >= 39 * 5, world.count >= 39 * 3, score.count >= 1
        else { return nil }
        return Self.decode(landmarks: Self.values(lm), world: Self.values(world), score: score[0].doubleValue,
                           roi: roi, width: width, height: height)
    }

    /** Ausgaben des Modells -> Punkte im ganzen Bild (getrennt von CoreML, damit testbar) */
    static func decode(landmarks lm: [Double], world w: [Double], score: Double, roi: PoseROI,
                       width: Int, height: Int) -> LandmarkerResult {
        let size = Double(input), fw = Double(width), fh = Double(height)
        let c = cos(roi.rotation), s = sin(roi.rotation)
        var image: [Landmark] = []
        var worldOut: [Landmark] = []
        image.reserveCapacity(PoseIndex.count)
        worldOut.reserveCapacity(PoseIndex.count)
        for i in 0..<PoseIndex.count {
            let p = roi.toImage(u: lm[i * 5], v: lm[i * 5 + 1], input: size)
            let visibility = sigmoid(lm[i * 5 + 3])
            // z wie bei MediaPipe: in Pixeln des Eingangs, auf die Breite des ganzen Bildes bezogen
            let z = lm[i * 5 + 2] / size * roi.size / fw
            image.append(Landmark(x: p.x / fw, y: p.y / fh, z: z, visibility: visibility))
            // Weltpunkte mitdrehen (WorldLandmarkProjectionCalculator)
            let wx = w[i * 3], wy = w[i * 3 + 1], wz = w[i * 3 + 2]
            worldOut.append(Landmark(x: c * wx - s * wy, y: s * wx + c * wy, z: wz, visibility: visibility))
        }
        let a = roi.toImage(u: lm[33 * 5], v: lm[33 * 5 + 1], input: size)
        let b = roi.toImage(u: lm[34 * 5], v: lm[34 * 5 + 1], input: size)
        let next = PoseROI(centerX: a.x, centerY: a.y, size: 2 * hypot(b.x - a.x, b.y - a.y) * PoseROI.scale,
                           rotation: PoseROI.rotation(x0: a.x, y0: a.y, x1: b.x, y1: b.y))
        return LandmarkerResult(image: image, world: worldOut, score: score, next: next, aux: [a, b])
    }

    static func sigmoid(_ x: Double) -> Double { 1 / (1 + exp(-x)) }

    private static func values(_ a: MLMultiArray) -> [Double] {
        (0..<a.count).map { a[$0].doubleValue }
    }

    /**
     * Ausschnitt auf 256 x 256 (aussen schwarz, wie MediaPipe). Core Image rechnet mit Ursprung unten
     * links: Bild und Ausgabe darum vorher und nachher in y spiegeln, dazwischen die Abbildung
     * Bild -> Ausschnitt (Mitte abziehen, zurueckdrehen, skalieren, in die Mitte des Eingangs).
     */
    private func crop(_ upright: CIImage, height: Int, roi: PoseROI) -> CVPixelBuffer? {
        guard roi.size > 1, let buffer = pixelBuffer() else { return nil }
        let n = CGFloat(Self.input)
        let toCrop = CGAffineTransform(translationX: -roi.centerX, y: -roi.centerY)
            .concatenating(CGAffineTransform(rotationAngle: -roi.rotation))
            .concatenating(CGAffineTransform(scaleX: n / roi.size, y: n / roi.size))
            .concatenating(CGAffineTransform(translationX: n / 2, y: n / 2))
        let flipIn = CGAffineTransform(scaleX: 1, y: -1).concatenating(CGAffineTransform(translationX: 0, y: CGFloat(height)))
        let flipOut = CGAffineTransform(scaleX: 1, y: -1).concatenating(CGAffineTransform(translationX: 0, y: n))
        let image = upright.transformed(by: flipIn.concatenating(toCrop).concatenating(flipOut))
            .composited(over: black)
            .cropped(to: CGRect(x: 0, y: 0, width: n, height: n))
        context.render(image, to: buffer, bounds: CGRect(x: 0, y: 0, width: n, height: n), colorSpace: nil)
        return buffer
    }

    private func pixelBuffer() -> CVPixelBuffer? {
        if let buffer { return buffer }
        var out: CVPixelBuffer?
        let attrs: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
                                      kCVPixelBufferMetalCompatibilityKey: true]
        CVPixelBufferCreate(kCFAllocatorDefault, Self.input, Self.input, kCVPixelFormatType_32BGRA,
                            attrs as CFDictionary, &out)
        buffer = out
        return out
    }
}

// MARK: - Glaettung wie MediaPipe

/**
 * One-Euro-Filter genau wie in MediaPipe (util/filtering/one_euro_filter.cc): die Geschwindigkeit kommt
 * aus dem letzten ROHEN Wert, mal valueScale (bei Bildpunkten 1 / Groesse der Person, also Koerper pro
 * Sekunde). Etwas anders als OneEuroPoint im Tracker, darum eigen.
 */
struct MediaPipeOneEuro {
    var minCutoff: Double
    var beta: Double
    var derivateCutoff = 1.0
    private var lastTime: Double?
    private var lastRaw: Double?
    private var x: Double?
    private var dx: Double?
    private var frequency = 30.0

    init(minCutoff: Double, beta: Double) {
        self.minCutoff = minCutoff
        self.beta = beta
    }

    mutating func apply(_ value: Double, time: Double, valueScale: Double) -> Double {
        if let lastTime {
            guard time > lastTime else { return x ?? value }
            frequency = 1 / (time - lastTime)
        }
        lastTime = time
        let dvalue = lastRaw.map { (value - $0) * valueScale * frequency } ?? 0
        lastRaw = value
        let edvalue = Self.lowPass(&dx, dvalue, alpha: alpha(derivateCutoff))
        return Self.lowPass(&x, value, alpha: alpha(minCutoff + beta * abs(edvalue)))
    }

    private func alpha(_ cutoff: Double) -> Double {
        let tau = 1 / (2 * Double.pi * cutoff)
        return 1 / (1 + tau * frequency)
    }

    private static func lowPass(_ state: inout Double?, _ value: Double, alpha: Double) -> Double {
        let next = state.map { alpha * value + (1 - alpha) * $0 } ?? value
        state = next
        return next
    }
}

/**
 * Glaettung der Modellausgabe wie die Pose-Pipeline von MediaPipe im Video-Modus
 * (pose_landmark_filtering.pbtxt), die der Browser-Prototyp ueber PoseLandmarker mitbekam:
 * - Bildpunkte 0..32: One-Euro min_cutoff 0.05, beta 80, in Pixeln, Geschwindigkeit bezogen auf die
 *   Groesse der Person (Mittel aus Breite und Hoehe ihres Rahmens)
 * - Hilfspunkte 33, 34 (Ausschnitt fuer das naechste Bild): min_cutoff 0.01, beta 10, ebenso bezogen
 * - Weltpunkte: min_cutoff 0.1, beta 40, in Metern
 * - visibility: Tiefpass alpha 0.1
 * Ohne die Glaettung wackelt der Ausschnitt von Bild zu Bild und reisst die Punkte mit.
 */
final class MediaPipeSmoother {
    private var image: [MediaPipeOneEuro] = []
    private var aux: [MediaPipeOneEuro] = []
    private var world: [MediaPipeOneEuro] = []
    private var visibility: [Double]?

    init() { reset() }

    func reset() {
        image = (0..<PoseIndex.count * 3).map { _ in MediaPipeOneEuro(minCutoff: 0.05, beta: 80) }
        aux = (0..<2 * 2).map { _ in MediaPipeOneEuro(minCutoff: 0.01, beta: 10) }
        world = (0..<PoseIndex.count * 3).map { _ in MediaPipeOneEuro(minCutoff: 0.1, beta: 40) }
        visibility = nil
    }

    /** Glaettet Bild- und Weltpunkte und die Hilfspunkte (in Pixeln) fuer den naechsten Ausschnitt. */
    func apply(_ r: LandmarkerResult, auxPixels: [(x: Double, y: Double)], time: Double,
               width: Int, height: Int) -> LandmarkerResult {
        let w = Double(width), h = Double(height)
        let xs = r.image.map { $0.x * w }, ys = r.image.map { $0.y * h }
        let scale = ((xs.max()! - xs.min()!) + (ys.max()! - ys.min()!)) / 2
        guard scale > 1e-6 else { return r }
        let valueScale = 1 / scale

        let alpha = 0.1
        let vis = r.image.enumerated().map { i, p in visibility.map { alpha * p.visibility + (1 - alpha) * $0[i] } ?? p.visibility }
        visibility = vis

        var out = r
        for i in 0..<PoseIndex.count {
            let p = r.image[i]
            out.image[i] = Landmark(x: image[i * 3].apply(p.x * w, time: time, valueScale: valueScale) / w,
                                    y: image[i * 3 + 1].apply(p.y * h, time: time, valueScale: valueScale) / h,
                                    z: image[i * 3 + 2].apply(p.z * w, time: time, valueScale: valueScale) / w,
                                    visibility: vis[i])
            let q = r.world[i]
            out.world[i] = Landmark(x: world[i * 3].apply(q.x, time: time, valueScale: 1),
                                    y: world[i * 3 + 1].apply(q.y, time: time, valueScale: 1),
                                    z: world[i * 3 + 2].apply(q.z, time: time, valueScale: 1),
                                    visibility: vis[i])
        }
        let a = (x: aux[0].apply(auxPixels[0].x, time: time, valueScale: valueScale),
                 y: aux[1].apply(auxPixels[0].y, time: time, valueScale: valueScale))
        let b = (x: aux[2].apply(auxPixels[1].x, time: time, valueScale: valueScale),
                 y: aux[3].apply(auxPixels[1].y, time: time, valueScale: valueScale))
        out.next = PoseROI(centerX: a.x, centerY: a.y, size: 2 * hypot(b.x - a.x, b.y - a.y) * PoseROI.scale,
                           rotation: PoseROI.rotation(x0: a.x, y0: a.y, x1: b.x, y1: b.y))
        return out
    }
}
