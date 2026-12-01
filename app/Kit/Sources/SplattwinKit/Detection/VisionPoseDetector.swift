import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Vision

// Native Erkennung mit Apple Vision (Entscheidung 0012). Liefert Koerper, Haende und Kopf im Format von
// MediaPipe (siehe TrackingTypes.swift und web/src/core/landmarks.ts), damit die portierte Logik aus
// web/src/core nicht wissen muss, welcher Detektor die Punkte liefert.
//
// Ablauf pro Bild: JPEG dekodieren, dann 2D-Koerper, Haende und Gesichtsrahmen in EINEM
// VNImageRequestHandler, auf einer eigenen seriellen Warteschlange pro Instanz. Danach die Lippen nur
// fuer das Gesicht der gewaehlten Person (und, falls im ganzen Bild keins passt, eine zweite Suche im
// Kopfausschnitt). Eine Instanz pro Kamera, damit die Kameras parallel rechnen. Ist die Warteschlange
// beschaeftigt, wird ein neues Bild verworfen (kein Stau).
//
// 3D-Koerper (Weltpunkte): VNDetectHumanBodyPose3DRequest braucht auf dem Entwicklungs-Mac etwa
// 90-130 ms pro Bild (2D allein etwa 10 ms), also weit ueber dem Ziel von 60 ms. Entscheidung: 3D laeuft
// standardmaessig auf einer zweiten Warteschlange neben der 2D-Erkennung (Modus .async), mit eigenem
// Handler, so oft es eben geht (etwa 8-10 Mal pro Sekunde). Jedes 2D-Bild fuehrt die letzte 3D-Pose
// mit seinen 2D-Punkten weiter (x, y folgen dem Bild sofort, die Tiefe z kommt aus der letzten
// 3D-Messung, siehe VisionMapping.carryWorld). So bleibt die Latenz der 2D-Punkte bei etwa 10-25 ms.
// Die Modi .everyFrame (alles in einem Handler) und .everyNth bleiben fuer Vergleiche und Tests.
//
// Personen: 2D kann mehrere Personen liefern (auch Spiegelungen), 3D nur eine. Gewaehlt wird die
// 2D-Person, deren Rumpf zur 3D-Person passt (pointInImage), zwischen zwei 3D-Messungen die, die zur
// letzten passt; nur ohne 3D die groesste.
//
// Mit MediaPipe (Options.landmarkerModel gesetzt): Den Koerper rechnet das Landmarkenmodell von MediaPipe
// auf einem Ausschnitt um die Person (MediaPipeLandmarker), Bild- und Weltpunkte kommen beide daher, 3D
// von Vision faellt weg. Der Ausschnitt folgt der Person von Bild zu Bild; Vision-2D laeuft nur, wenn sie
// verloren ist (dann die Person, die der letzten am naechsten ist, sonst die groesste). Haende und Gesicht
// bleiben bei Vision. Laesst sich das Modell nicht laden, rechnet der Detektor wie ohne MediaPipe.

public final class VisionPoseDetector: PoseDetector, @unchecked Sendable {
    /** Wann die 3D-Koerperpose gerechnet wird */
    public enum BodyPose3D: Sendable, Equatable {
        /** nie: world = nil */
        case off
        /** in jedem Bild, im selben Handler wie 2D (langsam, etwa 100 ms) */
        case everyFrame
        /** jedes n-te Bild im selben Handler, dazwischen weitergefuehrt */
        case everyNth(Int)
        /** auf eigener Warteschlange neben 2D, so oft sie frei ist (Standard) */
        case async
    }

    /** Einstellungen der Erkennung. */
    public struct Options: Sendable {
        public var bodyPose3D: BodyPose3D
        /** Hoechstens so viele Haende */
        public var maximumHandCount: Int
        /** Aelter darf die letzte 3D-Messung nicht sein, sonst world = nil (Sekunden, Aufnahmezeit) */
        public var maximumWorldAge: Double
        /** Landmarkenmodell von MediaPipe (.mlpackage oder .mlmodelc); nil = Koerper mit Vision */
        public var landmarkerModel: URL?
        /** Glaettung wie MediaPipe im Video-Modus (nur fuer Vergleiche abschalten) */
        public var landmarkerSmoothing = true

        public init(bodyPose3D: BodyPose3D = .async, maximumHandCount: Int = 2, maximumWorldAge: Double = 1.0,
                    landmarkerModel: URL? = nil) {
            self.bodyPose3D = bodyPose3D
            self.maximumHandCount = maximumHandCount
            self.maximumWorldAge = maximumWorldAge
            self.landmarkerModel = landmarkerModel
        }
    }

    /** Hoechster Abstand (Bildhoehen) der Rumpfpunkte von 2D- und 3D-Person im selben Bild */
    static let match3DDistance = 0.1
    /** Hoechster Abstand (Bildhoehen) zur Person der letzten 3D-Messung, damit sie weitergefuehrt wird */
    static let trackDistance = 0.25

    public let options: Options
    private let queue: DispatchQueue
    private let queue3D: DispatchQueue
    private let lock = NSLock()
    // Geschuetzt durch `lock`
    private var busy = false
    private var busy3D = false
    private var droppedCount = 0
    private var last3D: Measured3D?
    /** Zaehlt reset(); Ergebnisse aus einer frueheren Generation werden verworfen */
    private var generation = 0

    // Nur auf `queue` benutzt
    private var frameIndex = 0
    private var landmarker: MediaPipeLandmarker?
    private let smoother = MediaPipeSmoother()
    private var landmarkerTried = false
    /** Ausschnitt fuer das naechste Bild und die Generation, zu der er gehoert */
    private var roi: PoseROI?
    private var roiGeneration = -1
    /** Letzte Person (MediaPipe), um nach einem Verlust dieselbe wiederzufinden */
    private var lastBody: [Landmark]?

    /** Letzte 3D-Messung mit den 2D-Punkten desselben Bildes */
    private struct Measured3D {
        var stamp: Double
        var world: [Landmark]
        var image: [Landmark]
    }

    public init(label: String = "detection", options: Options = Options()) {
        self.options = options
        queue = DispatchQueue(label: "splattwin.detection.\(label)", qos: .userInitiated)
        queue3D = DispatchQueue(label: "splattwin.detection3d.\(label)", qos: .userInitiated)
    }

    /** Fehler beim Laden des MediaPipe-Modells (dann rechnet Vision den Koerper) */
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
     * Neue Quelle (Kamera gewechselt oder neu verbunden): letzte 3D-Messung vergessen. Laufende
     * Erkennungen der alten Quelle liefern danach nichts mehr ab (submit ruft completion nicht auf,
     * eine laufende 3D-Messung wird nicht gespeichert).
     */
    public func reset() {
        lock.lock()
        last3D = nil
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

    /** Wartet, bis eine laufende 3D-Messung fertig ist (fuer Tests). */
    public func waitFor3D() {
        queue3D.sync {}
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
        let width = decoded.width, height = decoded.height
        let aspect = Double(width) / Double(max(height, 1))

        if let landmarker = loadLandmarker() {
            return detectMediaPipe(decoded, landmarker: landmarker, stamp: stamp, wantHands: wantHands,
                                   wantFace: wantFace, generation: gen, start: start)
        }

        let body2D = VNDetectHumanBodyPoseRequest()
        var requests: [VNRequest] = [body2D]
        var inline3D: VNDetectHumanBodyPose3DRequest?
        switch options.bodyPose3D {
        case .everyFrame:
            inline3D = VNDetectHumanBodyPose3DRequest()
        case let .everyNth(n) where n > 0 && frameIndex % n == 0:
            inline3D = VNDetectHumanBodyPose3DRequest()
        default:
            break
        }
        frameIndex += 1
        if let inline3D { requests.append(inline3D) }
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

        let handler = VNImageRequestHandler(cgImage: decoded.image, orientation: decoded.orientation, options: [:])
        do {
            try handler.perform(requests)
        } catch {
            // 3D kann auf manchen Geraeten fehlschlagen: dann ohne 3D nochmals versuchen
            if inline3D != nil {
                inline3D = nil
                try? handler.perform(requests.filter { !($0 is VNDetectHumanBodyPose3DRequest) })
            }
        }

        // Person waehlen: zur 3D-Messung dieses Bildes passend, sonst zur letzten, sonst die groesste.
        // So kommen Bild- und Weltpunkte von derselben Person, auch wenn eine Spiegelung, ein Poster oder
        // eine zweite Person im Bild groesser erscheint.
        let candidates = VisionMapping.bodyImages(body2D.results ?? [])
        let fresh = inline3D?.results?.first.flatMap { obs in VisionMapping.imageReference(obs).map { (obs: obs, ref: $0) } }
        let last = usable3D(at: stamp)
        var image: [Landmark]?
        if let fresh {
            image = VisionMapping.nearestBody(to: fresh.ref, in: candidates, aspect: aspect,
                                              maxDistance: Self.match3DDistance, allowSwap: true)
        }
        if image == nil, let last {
            image = VisionMapping.nearestBody(to: last.image, in: candidates, aspect: aspect, maxDistance: Self.trackDistance)
        }
        if image == nil { image = candidates.first }

        var world: [Landmark]?
        if let img = image {
            // Frische 3D-Messung nur, wenn ihre Seiten zum Bild passen (nicht gespiegelt)
            if let fresh, VisionMapping.coreDistance(img, fresh.ref, aspect: aspect) <= Self.match3DDistance,
               let w = VisionMapping.bodyWorld(fresh.obs, image: img) {
                world = w
                store3D(Measured3D(stamp: stamp, world: w, image: img), generation: gen)
            } else if let last, VisionMapping.coreDistance(img, last.image, aspect: aspect) <= Self.trackDistance {
                world = VisionMapping.carryWorld(last: last.world, lastImage: last.image, image: img, aspect: aspect)
            }
            if options.bodyPose3D == .async { start3D(decoded, stamp: stamp, generation: gen) }
        }
        if candidates.isEmpty { clear3D() }

        var handDetections: [HandDetection] = []
        if let obs = hands?.results {
            handDetections = obs.compactMap { VisionMapping.hand($0, width: width, height: height) }
            if var img = image {
                VisionMapping.fillHandPoints(&img, hands: handDetections)
                image = img
            }
        }

        var facePose: FacePose?
        if let faceRects, let image {
            // Gesicht der gewaehlten Person. Ist es im ganzen Bild nicht zu finden (ab etwa 2 m zu klein),
            // nochmals nur im Kopfausschnitt suchen (wie core/face headCrop im Web, siehe headRegion).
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

    // MARK: - Koerper mit MediaPipe

    private func loadLandmarker() -> MediaPipeLandmarker? {
        guard let url = options.landmarkerModel else { return nil }
        if !landmarkerTried {
            landmarkerTried = true
            do {
                landmarker = try MediaPipeLandmarker(modelURL: url)
            } catch {
                landmarkerError = "MediaPipe-Modell nicht geladen (\(url.lastPathComponent)): \(error.localizedDescription)"
            }
        }
        return landmarker
    }

    private func detectMediaPipe(_ decoded: Decoded, landmarker: MediaPipeLandmarker, stamp: Double, wantHands: Bool,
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

        // Haende und Gesichtsrahmen im selben Handler; Vision-2D nur, wenn kein Ausschnitt da ist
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
            var face = VisionMapping.faceOfBody(faceRects.results ?? [], image: image)
            if face == nil, let crop = VisionMapping.headRegion(image, width: width, height: height),
               let roi = VisionMapping.regionOfInterest(crop, width: width, height: height) {
                let rects = Self.faceRectanglesRequest()
                rects.regionOfInterest = roi
                try? handler.perform([rects])
                face = VisionMapping.faceOfBody(rects.results ?? [], image: image)
            }
            if let face {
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

    // MARK: - 3D auf eigener Warteschlange

    /**
     * Letzte 3D-Messung, wenn sie zum Bild mit Aufnahmezeit `stamp` passt. Liegt sie mehr als
     * maximumWorldAge in der Zukunft, ist die Zeitachse zurueckgesprungen (z. B. Geraetezeit vor dem
     * Uhrabgleich, danach Mac-Zeit): dann wird sie verworfen, sonst blockierte sie alle neuen Messungen.
     */
    private func usable3D(at stamp: Double) -> Measured3D? {
        lock.lock()
        defer { lock.unlock() }
        guard let last = last3D else { return nil }
        if last.stamp - stamp > options.maximumWorldAge {
            last3D = nil
            return nil
        }
        return stamp - last.stamp <= options.maximumWorldAge ? last : nil
    }

    /** Speichert eine 3D-Messung. Eine etwas aeltere als die gespeicherte (3D-Warteschlange kommt zu
     *  spaet) wird verworfen, eine viel aeltere gilt als neue Zeitachse. Messungen von vor reset() nie. */
    private func store3D(_ m: Measured3D, generation gen: Int) {
        lock.lock()
        defer { lock.unlock() }
        guard gen == generation else { return }
        if let old = last3D, old.stamp > m.stamp, old.stamp - m.stamp <= options.maximumWorldAge { return }
        last3D = m
    }

    private func clear3D() {
        lock.lock()
        last3D = nil
        lock.unlock()
    }

    /** Startet eine 3D-Messung, wenn die 3D-Warteschlange frei ist. 2D laeuft im selben Handler mit,
     *  damit die Weltpunkte zu den Bildpunkten genau dieses Bildes und derselben Person passen. */
    private func start3D(_ decoded: Decoded, stamp: Double, generation gen: Int) {
        lock.lock()
        if busy3D {
            lock.unlock()
            return
        }
        busy3D = true
        lock.unlock()
        queue3D.async { [self] in
            defer {
                lock.lock()
                busy3D = false
                lock.unlock()
            }
            let body2D = VNDetectHumanBodyPoseRequest()
            let body3D = VNDetectHumanBodyPose3DRequest()
            let handler = VNImageRequestHandler(cgImage: decoded.image, orientation: decoded.orientation, options: [:])
            let aspect = Double(decoded.width) / Double(max(decoded.height, 1))
            guard (try? handler.perform([body2D, body3D])) != nil,
                  let obs = body3D.results?.first,
                  let ref = VisionMapping.imageReference(obs),
                  let image = VisionMapping.nearestBody(to: ref, in: VisionMapping.bodyImages(body2D.results ?? []),
                                                        aspect: aspect, maxDistance: Self.match3DDistance),
                  let world = VisionMapping.bodyWorld(obs, image: image)
            else { return }
            store3D(Measured3D(stamp: stamp, world: world, image: image), generation: gen)
        }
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
