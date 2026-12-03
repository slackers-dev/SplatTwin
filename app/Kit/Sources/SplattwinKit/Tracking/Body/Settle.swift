import Foundation

// Port von settle.ts aus dem Browser-Prototyp (Git-Tag browser-prototyp) (1:1, gleiche Zahlen bei gleichen Eingaben).
// Bezugspunkt erst festlegen, wenn die Messung ruhig ist.
//
// Die ersten Bilder einer Person, die ins Bild laeuft, sind oft nur halb erkannt und liegen weit daneben
// (Entfernung 15 m statt 3 m). Wer dort den Nullpunkt setzt, schiebt den Avatar fuer immer weg, z. B.
// hinter die Kamera. Settle liefert erst einen Punkt, wenn die letzten `frames` Messungen in jeder Achse
// hoechstens `spread` auseinanderliegen, und dann deren Mittel.

public final class Settle {
    public let frames: Int
    public let spread: Double
    private var recent: [Vec3] = []

    public init(frames: Int = 8, spread: Double = 0.15) {
        self.frames = frames
        self.spread = spread
    }

    public func reset() {
        recent = []
    }

    /** Neue Messung; liefert den Bezugspunkt, sobald die Messung ruhig ist, sonst nil. */
    public func step(_ p: Vec3?) -> Vec3? {
        guard let p else { return nil }
        recent.append(p)
        if recent.count > frames { recent.removeFirst() }
        if recent.count < frames { return nil }
        var mean = Vec3(0, 0, 0)
        for k in 0..<3 {
            let v = recent.map { $0[k] }
            if v.max()! - v.min()! > spread { return nil }
            // Summe von links wie reduce in JS, damit die Zahlen gleich sind
            mean[k] = v.reduce(0, +) / Double(v.count)
        }
        return mean
    }
}
