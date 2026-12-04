import Foundation

// Port von height.ts aus dem Browser-Prototyp (Git-Tag browser-prototyp) (1:1, gleiche Zahlen bei gleichen Eingaben).
// Hoehe der Huefte relativ zum aufrechten Stehen: negativ in der Hocke, positiv im Sprung.
//
// Die Kamera misst die Hoehe nur relativ zu ihrer Bildmitte, und niemand weiss, wo sie steht. Bezug
// ist deshalb das Stehen beim Start:
// - Erst wenn die Messung eine Weile ruhig ist (settleFrames Bilder innerhalb von settleSpread), gilt sie
//   als Bezug. Die ersten Bilder einer Person, die ins Bild kommt, sind oft nur halb und liegen weit daneben.
// - Liegt die Huefte laenger als raiseSeconds deutlich ueber dem Bezug, ist das das neue Stehen (die
//   Person kam gebueckt ins Bild oder sass beim Start). Ein Sprung ist kuerzer und bleibt ein Sprung.
// - Ist die Person laenger als lostSeconds weg, beginnt alles neu.
// Bis ein Bezug steht, ist die Hoehe unbekannt (nil).

public final class StandingHeight {
    private static let raiseAbove = 0.04 // m ueber dem Bezug, ab dann zaehlt die Zeit
    private static let raiseSeconds = 1.2
    private static let settleFrames = 8
    private static let settleSpread = 0.06 // m
    private static let lostSeconds = 1.0

    private var ref: Double?
    private var above = 0.0
    private var lost = 0.0
    private var settle: [Double] = []

    public init() {}

    public func reset() {
        ref = nil
        above = 0
        lost = 0
        settle = []
    }

    /** y: Hoehe der Huefte (Achsen des Avatars, m), dt in s. Liefert die Hoehe relativ zum Stehen. */
    public func step(_ y: Double?, dt: Double) -> Double? {
        guard let y, y.isFinite else {
            lost += dt
            if lost > Self.lostSeconds { reset() }
            return nil
        }
        lost = 0
        if ref == nil {
            settle.append(y)
            if settle.count > Self.settleFrames { settle.removeFirst() }
            if settle.count < Self.settleFrames || settle.max()! - settle.min()! > Self.settleSpread { return nil }
            ref = settle.reduce(0, +) / Double(Self.settleFrames)
        }
        if y - ref! > Self.raiseAbove {
            above += dt
            if above > Self.raiseSeconds {
                ref = y
                above = 0
            }
        } else {
            above = 0
        }
        return y - ref!
    }
}
