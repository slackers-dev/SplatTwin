import Foundation

// Von den Punkten der Koerpererkennung zur 3D-Messung, die der Filter bekommt.
// Port von web/src/core/measure.ts.
//
// Eine Kamera:   3D-Pose direkt aus MediaPipe, Position im Raum aus dem Lochkamera-Modell.
// Zwei Kameras:  Gelenke, die beide sehen, werden trianguliert (gemessene Tiefe), die uebrigen
//                kommen aus der Einzelschaetzung und werden an die triangulierten Punkte gehaengt.

/** Was ueber eine Kamera bekannt ist. */
public struct CameraModel: Sendable {
    /** Bildbreite / Bildhoehe */
    public var aspect: Double
    /** Brennweite in Bildhoehen */
    public var focal: Double
    /** MediaPipe-Bildpunkt (0..1) -> normierte, entzerrte Bildkoordinaten */
    public var normalize: @Sendable (Landmark) -> Vec2

    public init(aspect: Double, focal: Double, normalize: @escaping @Sendable (Landmark) -> Vec2) {
        self.aspect = aspect
        self.focal = focal
        self.normalize = normalize
    }

    /** Lochkamera ohne Verzeichnung (wie normalizePoint in stereo.ts). */
    public static func pinhole(aspect: Double, focal: Double) -> CameraModel {
        CameraModel(aspect: aspect, focal: focal) { Stereo.normalizePoint($0, aspect: aspect, focal: focal) }
    }

    /**
     * Kalibrierte Kamera wie CameraSetup.normalize in web/src/tracking/cameras.ts:
     * fx, fy, cx, cy bezogen auf Bildbreite bzw. -hoehe (0..1), dist = OpenCV k1, k2, p1, p2, k3.
     * Brennweite in Bildhoehen = fy.
     */
    public static func calibrated(aspect: Double, fx: Double, fy: Double, cx: Double, cy: Double, dist: [Double]) -> CameraModel {
        CameraModel(aspect: aspect, focal: fy) { p in
            Stereo.undistort((p.x - cx) / fx, (p.y - cy) / fy, dist)
        }
    }
}

/** Messung fuer den Filter (Measurement in measure.ts; umbenannt wegen Foundation.Measurement). */
public struct PoseMeasurement: Sendable {
    /** Gelenke relativ zur Huefte, Achsen des Avatars */
    public var pts: [Vec3?]
    /** Sichtbarkeit je Gelenk */
    public var vis: [Double]
    /** Position der Huefte im Raum (x, y, z), Achsen des Avatars, nil wenn unbekannt */
    public var root: Vec3?
    /** Anzahl triangulierter Gelenke (nur Stereo) */
    public var nTri: Int
    /** Stereo: Gelenke in Koordinaten von Kamera A, Startwerte fuer den EKF */
    public var abs: [Vec3?]?

    public init(pts: [Vec3?], vis: [Double], root: Vec3?, nTri: Int, abs: [Vec3?]? = nil) {
        self.pts = pts
        self.vis = vis
        self.root = root
        self.nTri = nTri
        self.abs = abs
    }
}

public enum Measure {
    public static let minVisibility = 0.5
    /** Gelenke fuer die Stereo-Kalibrierung: Kopf, Arme, Huefte, Beine. */
    public static let calibJoints = [0, 11, 12, 13, 14, 15, 16, 23, 24, 25, 26, 27, 28]

    private static let poseCount = PoseIndex.count

    public static func inFrame(_ p: Landmark) -> Bool { p.x > -0.02 && p.x < 1.02 && p.y > -0.02 && p.y < 1.02 }

    /** Gelenk i sicher gesehen? Gelenke ausserhalb des Bildes raet das Modell nur. */
    public static func okJoint(_ world: [Landmark]?, _ img: [Landmark]?, _ i: Int, min: Double = minVisibility) -> Bool {
        guard let world, let img else { return false }
        return inFrame(img[i]) && world[i].visibility >= min
    }

    // Strecken mit bekannter realer Laenge fuer den Massstab: Rumpf, sonst Schultern und Kopf.
    private static let torsoPairs = [(LM.lSh, LM.rSh), (LM.lHip, LM.rHip), (LM.lSh, LM.lHip), (LM.rSh, LM.rHip), (LM.lSh, LM.rHip), (LM.rSh, LM.lHip)]
    private static let headPairs = [(LM.lSh, LM.rSh), (LM.lEar, LM.rEar), (LM.lSh, LM.lEar), (LM.rSh, LM.rEar)]

    /**
     * Position der Huefte vor der Kamera aus dem Lochkamera-Modell, in den Achsen des Avatars (x, y oben, -Tiefe).
     *
     * Tiefe Z = f * (reale Laenge) / (Laenge im Bild). Als Massstab dienen Rumpfstrecken, deren reale Laenge
     * parallel zur Bildebene aus den 3D-Landmarks bekannt ist. Sieht die Kamera die Huefte nicht (Laptop,
     * nur Oberkoerper im Bild), reichen Schultern und Ohren.
     * Die Huefte selbst: Jeder sichere Ankerpunkt (Schultern, Huefte) liegt im Bild auf einem Sehstrahl;
     * in Tiefe Z ergibt das seinen Ort im Raum, minus seine Lage relativ zur Huefte (Weltpunkte von MediaPipe,
     * Achsen wie die Kamera). So bleibt die Hoehe beim Vorbeugen gleich und sinkt nur, wenn die Person
     * wirklich tiefer geht (in die Knie). Die Hoehe ist relativ zur Bildmitte: nur Aenderungen zaehlen.
     */
    public static func estimateRoot(_ img: [Landmark], _ world: [Landmark], aspect: Double, focal: Double) -> Vec3? {
        func sure(_ i: Int) -> Bool { inFrame(img[i]) && img[i].visibility >= minVisibility }
        if !sure(LM.lSh) || !sure(LM.rSh) { return nil }
        let hips = sure(LM.lHip) && sure(LM.rHip)
        // Zusaetzlich muss der Weltpunkt bekannt sein: Apple Vision liefert z.B. die Ohren nur im Bild,
        // in der Welt liegen sie mit visibility 0 auf der Kopfmitte (Abstand 0 verfaelschte den Massstab).
        // Bei MediaPipe haben Bild und Welt dieselbe visibility, dort aendert sich nichts.
        func known(_ i: Int) -> Bool { sure(i) && world[i].visibility > 0 }
        let pairs = (hips ? torsoPairs : headPairs).filter { known($0.0) && known($0.1) }
        var metric = 0.0, pixels = 0.0
        for (i, j) in pairs {
            metric += hypot(world[i].x - world[j].x, world[i].y - world[j].y)
            pixels += hypot((img[i].x - img[j].x) * aspect, img[i].y - img[j].y)
        }
        if pixels < 1e-4 { return nil }
        let Z = (focal * metric) / pixels
        let anchors = hips ? [LM.lSh, LM.rSh, LM.lHip, LM.rHip] : [LM.lSh, LM.rSh]
        var x = 0.0, y = 0.0, z = 0.0
        for i in anchors {
            x += ((img[i].x - 0.5) * aspect * Z) / focal - world[i].x
            y += ((img[i].y - 0.5) * Z) / focal - world[i].y
            z += Z - world[i].z
        }
        let n = Double(anchors.count)
        return Vec3(x / n, -y / n, -z / n)
    }

    public static func estimateRoot(_ img: [Landmark], _ world: [Landmark], cam: CameraModel) -> Vec3? {
        estimateRoot(img, world, aspect: cam.aspect, focal: cam.focal)
    }

    /** Eine Kamera: 3D-Pose direkt aus MediaPipe (Tiefe ist nur geschaetzt). */
    public static func measureMono(_ world: [Landmark]?, _ img: [Landmark]?, cam: CameraModel) -> PoseMeasurement {
        var pts = [Vec3?](repeating: nil, count: poseCount)
        var vis = [Double](repeating: 0, count: poseCount)
        if let world {
            for i in 0..<poseCount where okJoint(world, img, i) {
                pts[i] = Landmarks.toThree(world[i])
                vis[i] = world[i].visibility
            }
        }
        var root: Vec3?
        if let world, let img { root = estimateRoot(img, world, cam: cam) }
        return PoseMeasurement(pts: pts, vis: vis, root: root, nTri: 0)
    }

    /** Zwei Kameras: Triangulation, wo beide das Gelenk sehen. nil, wenn weniger als 4 Gelenke gelingen. */
    public static func measureStereo(
        _ worldA: [Landmark], _ imgA: [Landmark], _ worldB: [Landmark], _ imgB: [Landmark],
        pose: StereoPose, camA: CameraModel, camB: CameraModel
    ) -> PoseMeasurement? {
        let R = pose.R, T = pose.T
        func monoA(_ i: Int) -> Vec3 { worldA[i].vec }
        func monoB(_ i: Int) -> Vec3 { R.mulT(worldB[i].vec) }

        var tri = [Vec3?](repeating: nil, count: poseCount)
        var offA = Vec3(0, 0, 0), offB = Vec3(0, 0, 0)
        var n = 0
        for i in 0..<poseCount {
            if !okJoint(worldA, imgA, i) || !okJoint(worldB, imgB, i) { continue }
            guard let X = Stereo.triangulate(camA.normalize(imgA[i]), camB.normalize(imgB[i]), R: R, T: T) else { continue }
            tri[i] = X
            offA = offA + (X - monoA(i))
            offB = offB + (X - monoB(i))
            n += 1
        }
        if n < 4 { return nil }
        offA = offA * (1 / Double(n)) // = Position der Huefte in Kamera A
        offB = offB * (1 / Double(n))

        var pts = [Vec3?](repeating: nil, count: poseCount)
        var abs = [Vec3?](repeating: nil, count: poseCount)
        var vis = [Double](repeating: 0, count: poseCount)
        var nTri = 0
        for i in 0..<poseCount {
            let a = okJoint(worldA, imgA, i), b = okJoint(worldB, imgB, i)
            var P: Vec3?
            if let Ti = tri[i] {
                // Grobe Ausreisser (z.B. links/rechts vertauscht) verwerfen.
                let guess = monoA(i) + offA
                if (Ti - guess).norm < 0.4 {
                    P = Ti
                    nTri += 1
                } else {
                    P = guess
                }
            } else if a {
                P = monoA(i) + offA
            } else if b {
                P = monoB(i) + offB
            }
            guard let P else { continue }
            abs[i] = P
            pts[i] = Landmarks.camToThree(P - offA)
            vis[i] = max(a ? worldA[i].visibility : 0, b ? worldB[i].visibility : 0)
        }
        return PoseMeasurement(pts: pts, vis: vis, root: Vec3(offA.x, -offA.y, -offA.z), nTri: nTri, abs: abs)
    }

    /**
     * Beobachtungen einer Kamera fuer den EKF: entzerrter Bildpunkt und die 3D-Einzelschaetzung
     * relativ zur Huefte, ausgedrueckt in den Achsen von Kamera A. R: Drehung von A nach dieser
     * Kamera, nil fuer Kamera A selbst.
     */
    public static func buildObs(_ world: [Landmark]?, _ img: [Landmark]?, cam: CameraModel, R: Mat3?) -> [JointObservation?] {
        var obs = [JointObservation?](repeating: nil, count: poseCount)
        guard let world, let img else { return obs }
        for i in 0..<poseCount where okJoint(world, img, i) {
            let w = world[i].vec
            obs[i] = JointObservation(n: cam.normalize(img[i]), vis: world[i].visibility, mono: R.map { $0.mulT(w) } ?? w)
        }
        return obs
    }

    /** Ein Bild fuer die Stereo-Kalibrierung: Gelenke, die beide Kameras sicher sehen (mindestens 6). */
    public static func calibrationFrame(
        _ worldA: [Landmark], _ imgA: [Landmark], _ worldB: [Landmark], _ imgB: [Landmark],
        camA: CameraModel, camB: CameraModel
    ) -> CalibrationFrame? {
        var frame = CalibrationFrame()
        for i in calibJoints {
            if !okJoint(worldA, imgA, i, min: 0.6) || !okJoint(worldB, imgB, i, min: 0.6) { continue }
            frame.nA.append(camA.normalize(imgA[i]))
            frame.nB.append(camB.normalize(imgB[i]))
            frame.WA.append(worldA[i].vec)
            frame.WB.append(worldB[i].vec)
        }
        return frame.nA.count >= 6 ? frame : nil
    }
}
