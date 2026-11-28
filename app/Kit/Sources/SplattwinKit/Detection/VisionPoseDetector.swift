import CoreGraphics
import Foundation
import ImageIO
import Vision

// Native Erkennung mit Apple Vision (Entscheidung 0012). Liefert Koerper, Haende und Kopf im Format von
// MediaPipe (siehe TrackingTypes.swift und web/src/core/landmarks.ts), damit die portierte Logik aus
// web/src/core nicht wissen muss, welcher Detektor die Punkte liefert.
//
// Ablauf pro Bild: JPEG dekodieren, dann 2D-Koerper, Haende und Gesicht in EINEM VNImageRequestHandler,
// auf einer eigenen seriellen Warteschlange pro Instanz. Eine Instanz pro Kamera, damit die Kameras
// parallel rechnen. Ist die Warteschlange beschaeftigt, wird ein neues Bild verworfen (kein Stau).
//
// 3D-Koerper (Weltpunkte): VNDetectHumanBodyPose3DRequest braucht auf dem Entwicklungs-Mac etwa
// 90-130 ms pro Bild (2D allein etwa 10 ms), also weit ueber dem Ziel von 60 ms. Entscheidung: 3D laeuft
// standardmaessig auf einer zweiten Warteschlange neben der 2D-Erkennung (Modus .async), mit eigenem
// Handler, so oft es eben geht (etwa 8-10 Mal pro Sekunde). Jedes 2D-Bild fuehrt die letzte 3D-Pose
// mit seinen 2D-Punkten weiter (x, y folgen dem Bild sofort, die Tiefe z kommt aus der letzten
// 3D-Messung, siehe VisionMapping.carryWorld). So bleibt die Latenz der 2D-Punkte bei etwa 10-25 ms.
// Die Modi .everyFrame (alles in einem Handler) und .everyNth bleiben fuer Vergleiche und Tests.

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

        public init(bodyPose3D: BodyPose3D = .async, maximumHandCount: Int = 2, maximumWorldAge: Double = 1.0) {
            self.bodyPose3D = bodyPose3D
            self.maximumHandCount = maximumHandCount
            self.maximumWorldAge = maximumWorldAge
        }
    }

    public let options: Options
    private let queue: DispatchQueue
    private let queue3D: DispatchQueue
    private let lock = NSLock()
    // Geschuetzt durch `lock`
    private var busy = false
    private var busy3D = false
    private var droppedCount = 0
    private var last3D: Measured3D?

    // Nur auf `queue` benutzt
    private var frameIndex = 0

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

    /** Verworfene Bilder (Erkennung war beschaeftigt) */
    public var dropped: Int {
        lock.lock()
        defer { lock.unlock() }
        return droppedCount
    }

    public func submit(jpeg: Data, stamp: Double, wantHands: Bool, wantFace: Bool,
                       completion: @escaping @Sendable (PoseFrame) -> Void) {
        lock.lock()
        if busy {
            droppedCount += 1
            lock.unlock()
            return
        }
        busy = true
        lock.unlock()
        queue.async { [self] in
            let frame = detect(jpeg: jpeg, stamp: stamp, wantHands: wantHands, wantFace: wantFace)
            lock.lock()
            busy = false
            lock.unlock()
            completion(frame)
        }
    }

    /** Erkennung synchron auf dem aufrufenden Strang (fuer Tests und Benchmarks). */
    public func detectNow(jpeg: Data, stamp: Double, wantHands: Bool, wantFace: Bool) -> PoseFrame {
        queue.sync { detect(jpeg: jpeg, stamp: stamp, wantHands: wantHands, wantFace: wantFace) }
    }

    /** Wartet, bis eine laufende 3D-Messung fertig ist (fuer Tests). */
    public func waitFor3D() {
        queue3D.sync {}
    }

    // MARK: - Erkennung

    private func detect(jpeg: Data, stamp: Double, wantHands: Bool, wantFace: Bool) -> PoseFrame {
        let start = CFAbsoluteTimeGetCurrent()
        guard let decoded = Self.decode(jpeg) else {
            return PoseFrame(stamp: stamp, width: 0, height: 0, image: nil, world: nil,
                             duration: CFAbsoluteTimeGetCurrent() - start)
        }
        let width = decoded.width, height = decoded.height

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
        var faceMarks: VNDetectFaceLandmarksRequest?
        if wantFace {
            // Revision 3 liefert stufenlose yaw/pitch/roll; Landmarken fuer die Lippen
            let rects = VNDetectFaceRectanglesRequest()
            rects.revision = VNDetectFaceRectanglesRequestRevision3
            let marks = VNDetectFaceLandmarksRequest()
            marks.revision = VNDetectFaceLandmarksRequestRevision3
            faceRects = rects
            faceMarks = marks
            requests += [rects, marks]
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

        var image: [Landmark]? = VisionMapping.largestBody(body2D.results ?? []).flatMap(VisionMapping.bodyImage)

        var handDetections: [HandDetection] = []
        if let obs = hands?.results {
            handDetections = obs.compactMap { VisionMapping.hand($0, width: width, height: height) }
            if var img = image {
                VisionMapping.fillHandPoints(&img, hands: handDetections)
                image = img
            }
        }

        var world: [Landmark]?
        if let image {
            if let obs = inline3D?.results?.first, let w = VisionMapping.bodyWorld(obs, image: image) {
                world = w
                store3D(Measured3D(stamp: stamp, world: w, image: image))
            } else {
                if options.bodyPose3D == .async { start3D(decoded, stamp: stamp) }
                if let last = latest3D(), stamp - last.stamp <= options.maximumWorldAge, last.stamp <= stamp {
                    let aspect = Double(width) / Double(max(height, 1))
                    world = VisionMapping.carryWorld(last: last.world, lastImage: last.image, image: image, aspect: aspect)
                }
            }
        } else {
            store3D(nil)
        }

        var facePose: FacePose?
        if let faces = faceRects?.results, let biggest = faces.max(by: { VisionMapping.area($0.boundingBox) < VisionMapping.area($1.boundingBox) }) {
            let lips = VisionMapping.matchingFace(biggest, in: faceMarks?.results ?? [])
            facePose = VisionMapping.facePose(biggest, lips: lips)
        }

        return PoseFrame(stamp: stamp, width: width, height: height, image: image, world: world,
                         hands: handDetections, face: facePose, duration: CFAbsoluteTimeGetCurrent() - start)
    }

    // MARK: - 3D auf eigener Warteschlange

    private func latest3D() -> Measured3D? {
        lock.lock()
        defer { lock.unlock() }
        return last3D
    }

    private func store3D(_ m: Measured3D?) {
        lock.lock()
        if let m, let old = last3D, old.stamp > m.stamp {
            // aeltere Messung kommt zu spaet: verwerfen
        } else {
            last3D = m
        }
        lock.unlock()
    }

    /** Startet eine 3D-Messung, wenn die 3D-Warteschlange frei ist. 2D laeuft im selben Handler mit,
     *  damit die Weltpunkte zu den Bildpunkten genau dieses Bildes passen. */
    private func start3D(_ decoded: Decoded, stamp: Double) {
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
            guard (try? handler.perform([body2D, body3D])) != nil,
                  let image = VisionMapping.largestBody(body2D.results ?? []).flatMap(VisionMapping.bodyImage),
                  let obs = body3D.results?.first,
                  let world = VisionMapping.bodyWorld(obs, image: image)
            else { return }
            store3D(Measured3D(stamp: stamp, world: world, image: image))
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
