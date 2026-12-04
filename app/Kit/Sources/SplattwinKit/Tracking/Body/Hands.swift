import Foundation

// Port von hands.ts aus dem Browser-Prototyp (Git-Tag browser-prototyp) (1:1, gleiche Zahlen bei gleichen Eingaben).
// Haende der Koerperseite zuordnen: ueber den Abstand zum Handgelenk der Koerperpose
// (robuster als das Links/Rechts-Label des Handmodells).

/** Je Seite ein Wert oder nil, wie Hands<T> in core/hands.ts. */
public struct HandPair<T> {
    public var left: T?
    public var right: T?

    public init(left: T? = nil, right: T? = nil) {
        self.left = left
        self.right = right
    }

    public subscript(_ side: HandSide) -> T? {
        get { side == .left ? left : right }
        set { if side == .left { left = newValue } else { right = newValue } }
    }
}

extension HandPair: Equatable where T: Equatable {}
extension HandPair: Sendable where T: Sendable {}

/** Abstand Handgelenk (Hand) zu Handgelenk (Koerper) im Bild */
private let maxHandDistance = 0.15

/** MediaPipe-Weltachsen -> Achsen des Avatars (wie toThree in core/landmarks.ts). */
@inline(__always) private func handToThree(_ l: Landmark) -> Vec3 { Vec3(l.x, -l.y, -l.z) }

/**
 * Ordnet erkannte Haende der linken bzw. rechten Koerperseite zu. img: 33 Bildpunkte der Pose.
 * Liefert je Seite die 21 Weltpunkte der Hand in Avatar-Achsen. Das Label handedness wird bewusst ignoriert.
 */
public func assignHands(_ hands: [HandDetection]?, img: [Landmark]?) -> HandPair<[Vec3]> {
    var out = HandPair<[Vec3]>()
    guard let hands, let img else { return out }
    let wrists: [HandSide: Landmark] = [.left: img[BodyJoint.lWr], .right: img[BodyJoint.rWr]]
    var candidates: [(h: Int, side: HandSide, d: Double)] = []
    for (h, hand) in hands.enumerated() {
        guard let w = hand.image.first else { continue }
        for side in HandSide.allCases {
            let d = hypot(w.x - wrists[side]!.x, w.y - wrists[side]!.y)
            candidates.append((h, side, d))
        }
    }
    // Stabil sortieren wie Array.sort in JS (bei gleichem Abstand gilt die Einfuegereihenfolge).
    let sorted = candidates.enumerated().sorted { a, b in
        a.element.d != b.element.d ? a.element.d < b.element.d : a.offset < b.offset
    }.map(\.element)
    var used = Set<Int>()
    for (h, side, d) in sorted {
        if out[side] != nil || used.contains(h) || d > maxHandDistance { continue }
        out[side] = hands[h].world.map(handToThree)
        used.insert(h)
    }
    return out
}
