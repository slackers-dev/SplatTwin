import Foundation

// Koerperpunkte von MediaPipe Pose (33) und Hands (21) und die Umrechnung in die Achsen des Avatars,
// Port von landmarks.ts aus dem Browser-Prototyp (Git-Tag browser-prototyp). Landmark und PoseIndex stehen in TrackingTypes.swift.

/** Indizes von MediaPipe Pose, die im Projekt gebraucht werden (LM in landmarks.ts). */
public enum LM {
    public static let nose = 0, lEar = 7, rEar = 8
    public static let lSh = 11, rSh = 12, lEl = 13, rEl = 14, lWr = 15, rWr = 16
    public static let lHip = 23, rHip = 24, lKn = 25, rKn = 26, lAn = 27, rAn = 28, lToe = 31, rToe = 32
}

public enum Landmarks {
    /** POSE_COUNT */
    public static let poseCount = PoseIndex.count
    /** HAND_COUNT */
    public static let handCount = PoseIndex.handCount

    /** Knochen des Kontroll-Skeletts (Paare von Indizes), POSE_BONES. */
    public static let poseBones: [(Int, Int)] = [
        (11, 12), (11, 13), (13, 15), (12, 14), (14, 16), (11, 23), (12, 24), (23, 24),
        (23, 25), (25, 27), (27, 31), (24, 26), (26, 28), (28, 32), (7, 0), (8, 0),
    ]

    /**
     * MediaPipe-Weltkoordinaten (y nach unten, z von der Kamera weg) -> Achsen des Avatars wie in three.js
     * (x = links der Person, y oben, z zum Betrachter).
     */
    @inlinable public static func toThree(_ l: Landmark) -> Vec3 { Vec3(l.x, -l.y, -l.z) }

    /** Kamerakoordinaten (x rechts, y unten, z in Blickrichtung) -> Achsen des Avatars. */
    @inlinable public static func camToThree(_ p: Vec3) -> Vec3 { Vec3(p.x, -p.y, -p.z) }
}

extension Landmark {
    /** (x, y, z) als Vektor, ohne Achsenwechsel */
    @inlinable public var vec: Vec3 { Vec3(x, y, z) }
    /** Bildpunkt (x, y) */
    @inlinable public var vec2: Vec2 { Vec2(x, y) }
}
