import Foundation

// Gemeinsame Typen fuer das Live-Tracking in der App (Entscheidung 0012). Bewusst wie die Ausgabe von
// MediaPipe im Browser-Prototyp (web/src/core/landmarks.ts, core/hands.ts, core/face.ts), damit die
// portierte Logik aus web/src/core 1:1 uebernommen werden kann, egal welcher Detektor die Punkte liefert.

/** Ein Punkt wie bei MediaPipe. Bild: x, y in 0…1 (bezogen auf Breite, Hoehe), z relativ.
 *  Welt: Meter, Ursprung Mitte der Huefte, x rechts im Bild, y nach unten, z von der Kamera weg. */
public struct Landmark: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var z: Double
    /** 0…1, wie sicher der Punkt sichtbar ist (MediaPipe visibility) */
    public var visibility: Double

    public init(x: Double, y: Double, z: Double = 0, visibility: Double = 1) {
        self.x = x
        self.y = y
        self.z = z
        self.visibility = visibility
    }
}

/** Wer den Koerper erkennt (Haende und Gesicht rechnet immer Apple Vision). */
public enum BodyModel: String, CaseIterable, Codable, Sendable {
    /** Landmarkenmodell von MediaPipe auf einem Ausschnitt um die Person (33 Punkte mit Fuessen) */
    case mediaPipe
    /** Apple Vision im ganzen Bild (19 Punkte, Weltpunkte aus der langsamen 3D-Erkennung) */
    case vision

    public var title: String { self == .mediaPipe ? "MediaPipe (Ausschnitt)" : "Apple Vision" }
}

public enum PoseIndex {
    /** Anzahl Koerperpunkte wie MediaPipe Pose */
    public static let count = 33
    /** Anzahl Handpunkte wie MediaPipe Hands (0 Handgelenk, dann je 4 pro Finger) */
    public static let handCount = 21
}

/** Eine Hand wie bei MediaPipe Hands. */
public struct HandDetection: Codable, Equatable, Sendable {
    /** "Left" oder "Right" aus Sicht der Person */
    public var handedness: String
    public var score: Double
    /** 21 Punkte im Bild (0…1) */
    public var image: [Landmark]
    /** 21 Punkte in Metern um die Hand herum (MediaPipe-Weltachsen) */
    public var world: [Landmark]

    public init(handedness: String, score: Double, image: [Landmark], world: [Landmark]) {
        self.handedness = handedness
        self.score = score
        self.image = image
        self.world = world
    }
}

/** Kopf: Drehung als Quaternion (x, y, z, w) in Avatar-Achsen (x links der Person, y oben, z zum
 *  Betrachter; Blick in die Kamera = keine Drehung) und Mund offen 0…1, wie FacePose in core/face.ts. */
public struct FacePose: Codable, Equatable, Sendable {
    public var q: [Double]
    public var jaw: Double

    public init(q: [Double], jaw: Double) {
        self.q = q
        self.jaw = jaw
    }
}

/** Ergebnis der Erkennung fuer ein Bild einer Kamera. */
public struct PoseFrame: Sendable {
    /** Aufnahmezeit des Bildes auf der Mac-Uhr (Clock.now, Sekunden) */
    public var stamp: Double
    /** Bildgroesse in Pixeln (nach Drehung) */
    public var width: Int
    public var height: Int
    /** 33 Bildpunkte oder nil, wenn keine Person; einzelne Gelenke ohne Messung mit visibility 0 */
    public var image: [Landmark]?
    /** 33 Weltpunkte oder nil */
    public var world: [Landmark]?
    public var hands: [HandDetection]
    public var face: FacePose?
    /** Rechenzeit der Erkennung in Sekunden */
    public var duration: Double

    public init(stamp: Double, width: Int, height: Int, image: [Landmark]?, world: [Landmark]?,
                hands: [HandDetection] = [], face: FacePose? = nil, duration: Double = 0) {
        self.stamp = stamp
        self.width = width
        self.height = height
        self.image = image
        self.world = world
        self.hands = hands
        self.face = face
        self.duration = duration
    }
}

/** Liefert PoseFrames fuer Bilder einer Kamera. Eine Instanz pro Kamera; Aufrufe duerfen von einem
 *  beliebigen Strang kommen, die Instanz arbeitet auf ihrer eigenen Warteschlange (parallel zu anderen). */
public protocol PoseDetector: AnyObject, Sendable {
    /** JPEG eines Livebilds mit Aufnahmezeit. Ist die Erkennung noch beschaeftigt, wird das Bild
     *  verworfen (kein Stau). Ergebnis kommt ueber den Rueckruf, auf beliebigem Strang. */
    func submit(jpeg: Data, stamp: Double, wantHands: Bool, wantFace: Bool, completion: @escaping @Sendable (PoseFrame) -> Void)
}
