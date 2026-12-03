import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Vision

// Native Erkennung pro Kamera (Entscheidungen 0012, 0013, 0016). Liefert Koerper, Haende und Kopf im Format
// von MediaPipe (siehe TrackingTypes.swift).
//
// Koerper: das Landmarkenmodell von MediaPipe (MediaPipeLandmarker, CoreML) auf einem Ausschnitt um die
// Person, Bild- und Weltpunkte kommen beide daher. Der Ausschnitt folgt der Person von Bild zu Bild; Apple
// Vision sucht die Person nur, wenn sie verloren ist (dann die, die der letzten am naechsten ist, sonst die
// groesste). Haende und Gesicht erkennt Apple Vision.
//
// Ablauf pro Bild: JPEG dekodieren, Haende und Gesichtsrahmen (und bei Bedarf die Personensuche) in EINEM
// VNImageRequestHandler, dann das Landmarkenmodell, alles auf einer eigenen seriellen Warteschlange pro
// Instanz. Danach die Lippen nur fuer das Gesicht der gewaehlten Person (und, falls im ganzen Bild keins
// passt, eine zweite Suche im Kopfausschnitt). Eine Instanz pro Kamera, damit die Kameras parallel rechnen.
// Ist die Warteschlange beschaeftigt, wird ein neues Bild verworfen (kein Stau).
//
// Ohne Modell gibt es keine Koerpererkennung: laesst es sich nicht laden, steht der Grund in
// `landmarkerError`, und die Bilder kommen ohne Person zurueck.

public final class CameraPoseDetector: PoseDetector, @unchecked Sendable {
    /** Einstellungen der Erkennung. */
    public struct Options: Sendable {
        /** Landmarkenmodell von MediaPipe (.mlpackage oder .mlmodelc), siehe scripts/mediapipe-coreml */
        public var landmarkerModel: URL
        /** Hoechstens so viele Haende */
        public var maximumHandCount: Int
        /** Glaettung wie MediaPipe im Video-Modus (nur fuer Vergleiche abschalten) */
        public var landmarkerSmoothing = true

        public init(landmarkerModel: URL, maximumHandCount: Int = 2) {
            self.landmarkerModel = landmarkerModel
            self.maximumHandCount = maximumHandCount
        }
    }

    /** Hoechster Abstand (Bildhoehen) zur letzten Person, damit sie nach einem Verlust wiedergefunden wird */
    static let trackDistance = 0.25

    public let options: Options
    private let queue: DispatchQueue
    private let lock = NSLock()
    // Geschuetzt durch `lock`
    private var busy = false
    private var droppedCount = 0
    /** Zaehlt reset(); Ergebnisse aus einer frueheren Generation werden verworfen */
    private var generation = 0

    // Nur auf `queue` benutzt
    private var landmarker: MediaPipeLandmarker?
    private let smoother = MediaPipeSmoother()
    private var landmarkerTried = false
    /** Ausschnitt fuer das naechste Bild und die Generation, zu der er gehoert */
    private var roi: PoseROI?
    private var roiGeneration = -1
    /** Letzte Person, um nach einem Verlust dieselbe wiederzufinden */
    private var lastBody: [Landmark]?

    public init(label: String = "detection", options: Options) {
        self.options = options
        queue = DispatchQueue(label: "splattwin.detection.\(label)", qos: .userInitiated)
    }

    /** Fehler beim Laden des Landmarkenmodells: dann gibt es keine Koerpererkennung */
    public private(set) var landmarkerError: String? {
        get { lock.lock(); defer { lock.unlock() }; return _landmarkerError }
        set { lock.lock(); _landmarkerError = newValue; lock.unlock() }
    }
    private var _landmarkerError: String?

    /** Verworfene Bilder (Erkennung war beschaeftigt) */
    public var dropped: Int {
        lock.lock()
        defer { lock.unlock() }
        return droppedCount
    }

    /**
     * Neue Quelle (Kamera gewechselt oder neu verbunden): Ausschnitt und letzte Person vergessen. Laufende
     * Erkennungen der alten Quelle liefern danach nichts mehr ab (submit ruft completion nicht auf).
     */
    public func reset() {
        lock.lock()
        generation += 1
        lock.unlock()
    }

    /**
     * Erkennung im Hintergrund. Ist die Erkennung beschaeftigt, wird das Bild verworfen (completion wird
     * nicht aufgerufen); ebenso, wenn waehrenddessen reset() aufgerufen wurde.
     */
    public func submit(jpeg: Data, stamp: Double, wantHands: Bool, wantFace: Bool,
                       completion: @escaping @Sendable (PoseFrame) -> Void) {
        lock.lock()
        if busy {
            droppedCount += 1
            lock.unlock()
            return
        }
        busy = true
        let gen = generation
        lock.unlock()
        queue.async { [self] in
            let frame = detect(jpeg: jpeg, stamp: stamp, wantHands: wantHands, wantFace: wantFace, generation: gen)
            lock.lock()
            busy = false
            let current = generation == gen
            lock.unlock()
            if current { completion(frame) }
        }
    }

    /** Erkennung synchron auf dem aufrufenden Strang (fuer Tests und Benchmarks). */
    public func detectNow(jpeg: Data, stamp: Double, wantHands: Bool, wantFace: Bool) -> PoseFrame {
        let gen = currentGeneration()
        return queue.sync { detect(jpeg: jpeg, stamp: stamp, wantHands: wantHands, wantFace: wantFace, generation: gen) }
    }

    private func currentGeneration() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return generation
    }

    // MARK: - Erkennung

    private func detect(jpeg: Data, stamp: Double, wantHands: Bool, wantFace: Bool, generation gen: Int) -> PoseFrame {
        let start = CFAbsoluteTimeGetCurrent()
        guard let decoded = Self.decode(jpeg) else {
            return PoseFrame(stamp: stamp, width: 0, height: 0, image: nil, world: nil,
                             duration: CFAbsoluteTimeGetCurrent() - start)
        }
        guard let landmarker = loadLandmarker() else {
            return PoseFrame(stamp: stamp, width: decoded.width, height: decoded.height, image: nil, world: nil,
                             duration: CFAbsoluteTimeGetCurrent() - start)
        }
        return detectBody(decoded, landmarker: landmarker, stamp: stamp, wantHands: wantHands,
                          wantFace: wantFace, generation: gen, start: start)
    }

    private func loadLandmarker() -> MediaPipeLandmarker? {
        let url = options.landmarkerModel
        if !landmarkerTried {
            landmarkerTried = true
            do {
                landmarker = try MediaPipeLandmarker(modelURL: url)
            } catch {
                landmarkerError = "Modell der Körpererkennung nicht geladen (\(url.lastPathComponent)): \(error.localizedDescription)"
            }
        }
        return landmarker
    }

    private func detectBody(_ decoded: Decoded, landmarker: MediaPipeLandmarker, stamp: Double, wantHands: Bool,
                            wantFace: Bool, generation gen: Int, start: CFAbsoluteTime) -> PoseFrame {
        let width = decoded.width, height = decoded.height
        let aspect = Double(width) / Double(max(height, 1))
        if roiGeneration != gen {
            roi = nil
            lastBody = nil
            smoother.reset()
            roiGeneration = gen
        }
        let upright = Self.upright(decoded)
        let handler = VNImageRequestHandler(cgImage: decoded.image, orientation: decoded.orientation, options: [:])

        // Haende und Gesichtsrahmen im selben Handler; die Personensuche nur, wenn kein Ausschnitt da ist
        var requests: [VNRequest] = []
        var hands: VNDetectHumanHandPoseRequest?
        if wantHands {
            let r = VNDetectHumanHandPoseRequest()
            r.maximumHandCount = options.maximumHandCount
            hands = r
            requests.append(r)
        }
        var faceRects: VNDetectFaceRectanglesRequest?
        if wantFace {
            let rects = Self.faceRectanglesRequest()
            faceRects = rects
            requests.append(rects)
        }
        var body2D: VNDetectHumanBodyPoseRequest?
        if roi == nil {
            body2D = VNDetectHumanBodyPoseRequest()
            requests.append(body2D!)
        }
        if !requests.isEmpty { try? handler.perform(requests) }

        /** Ausschnitt aus Vision-2D: die Person, die der letzten am naechsten ist, sonst die groesste */
        func visionROI() -> PoseROI? {
            if body2D == nil {
                let r = VNDetectHumanBodyPoseRequest()
                try? handler.perform([r])
                body2D = r
            }
            let candidates = VisionMapping.bodyImages(body2D?.results ?? [])
            let person = lastBody.flatMap {
                VisionMapping.nearestBody(to: $0, in: candidates, aspect: aspect, maxDistance: Self.trackDistance)
            } ?? candidates.first
            return person.flatMap { PoseROI.fromBody($0, width: width, height: height) }
        }

        var result: LandmarkerResult?
        let tracked = roi != nil
        var refound = !tracked
        if let r = roi ?? visionROI() {
            result = landmarker.run(upright, width: width, height: height, roi: r)
        }
        // Person im verfolgten Ausschnitt verloren: einmal mit Vision im ganzen Bild nachsuchen
        if tracked, (result?.score ?? 0) < MediaPipeLandmarker.minScore, let r = visionROI() {
            result = landmarker.run(upright, width: width, height: height, roi: r)
            refound = true
        }

        var image: [Landmark]?
        var world: [Landmark]?
        if let raw = result, raw.score >= MediaPipeLandmarker.minScore {
            // Neu gefunden (Ausschnitt von Vision): Filter von vorn, sonst zieht er von der alten Stelle her
            if refound { smoother.reset() }
            let result = options.landmarkerSmoothing
                ? smoother.apply(raw, auxPixels: raw.aux, time: stamp, width: width, height: height) : raw
            image = result.image
            world = result.world
            roi = result.next
            lastBody = result.image
        } else {
            roi = nil
        }

        var handDetections: [HandDetection] = []
        if let obs = hands?.results {
            handDetections = obs.compactMap { VisionMapping.hand($0, width: width, height: height) }
        }

        var facePose: FacePose?
        if let faceRects, let image {
            // Gesicht der gewaehlten Person. Ist es im ganzen Bild nicht zu finden (ab etwa 2 m zu klein),
            // nochmals nur im Kopfausschnitt suchen (siehe headRegion).
            var face = VisionMapping.faceOfBody(faceRects.results ?? [], image: image)
            if face == nil, let crop = VisionMapping.headRegion(image, width: width, height: height),
               let roi = VisionMapping.regionOfInterest(crop, width: width, height: height) {
                let rects = Self.faceRectanglesRequest()
                rects.regionOfInterest = roi
                try? handler.perform([rects])
                face = VisionMapping.faceOfBody(rects.results ?? [], image: image)
            }
            if let face {
                // Lippen nur fuer dieses Gesicht
                let marks = VNDetectFaceLandmarksRequest()
                marks.revision = VNDetectFaceLandmarksRequestRevision3
                marks.inputFaceObservations = [face]
                try? handler.perform([marks])
                facePose = VisionMapping.facePose(face, lips: marks.results?.first)
            }
        }

        return PoseFrame(stamp: stamp, width: width, height: height, image: image, world: world,
                         hands: handDetections, face: facePose, duration: CFAbsoluteTimeGetCurrent() - start)
    }

    /** Aufrechtes Bild mit Ausdehnung (0, 0, width, height) */
    static func upright(_ decoded: Decoded) -> CIImage {
        let image = CIImage(cgImage: decoded.image).oriented(decoded.orientation)
        let e = image.extent
        return image.transformed(by: CGAffineTransform(translationX: -e.origin.x, y: -e.origin.y))
    }

    /** Revision 3 liefert stufenlose yaw/pitch/roll */
    private static func faceRectanglesRequest() -> VNDetectFaceRectanglesRequest {
        let r = VNDetectFaceRectanglesRequest()
        r.revision = VNDetectFaceRectanglesRequestRevision3
        return r
    }

    // MARK: - JPEG

    struct Decoded: @unchecked Sendable {
        var image: CGImage
        var orientation: CGImagePropertyOrientation
        /** Groesse nach Drehung */
        var width: Int
        var height: Int
    }

    static func decode(_ jpeg: Data) -> Decoded? {
        guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
              let cg = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        else { return nil }
        var orientation = CGImagePropertyOrientation.up
        if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let raw = props[kCGImagePropertyOrientation] as? UInt32,
           let o = CGImagePropertyOrientation(rawValue: raw) {
            orientation = o
        }
        let swapped = [.left, .leftMirrored, .right, .rightMirrored].contains(orientation)
        return Decoded(image: cg, orientation: orientation,
                       width: swapped ? cg.height : cg.width, height: swapped ? cg.width : cg.height)
    }
}
