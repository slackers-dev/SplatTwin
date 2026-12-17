import Foundation

// One-Euro-Filter (Casiez, Roussel, Vogel 2012): adaptive Glaettung fuer zitternde Messpunkte,
// Port von one-euro.ts aus dem Browser-Prototyp (Git-Tag browser-prototyp).
//
// Ein Tiefpass, dessen Grenzfrequenz mit der Geschwindigkeit steigt:
//   cutoff = minCutoff + beta * |Geschwindigkeit|
// In Ruhe glaettet er stark (kein Zittern), bei schneller Bewegung kaum (wenig Verzoegerung).
// Hier laeuft er als letzte Stufe nach dem Kalman-Filter.

public struct OneEuroParams: Equatable, Sendable, Codable {
    /** Grenzfrequenz in Ruhe (Hz): kleiner = ruhiger, aber traeger */
    public var minCutoff: Double
    /** wie stark die Grenzfrequenz mit der Geschwindigkeit (m/s) steigt */
    public var beta: Double
    /** Grenzfrequenz fuer die Geschwindigkeitsschaetzung (Hz) */
    public var dCutoff: Double

    public init(minCutoff: Double, beta: Double, dCutoff: Double = 1) {
        self.minCutoff = minCutoff
        self.beta = beta
        self.dCutoff = dCutoff
    }

    /** Glaettung von 0 (aus) bis 1 (sehr ruhig) -> Parameter (smoothingParams). Werte durch Ausprobieren gewaehlt. */
    public static func smoothing(_ level: Double) -> OneEuroParams? {
        if level <= 0 { return nil }
        let l = min(1, level)
        // minCutoff von 4 Hz (kaum) bis 0.3 Hz (stark), logarithmisch. beta sinkt mit: bei starker
        // Glaettung reagiert der Filter erst auf deutlichere Bewegung.
        let minCutoff = 4 * pow(0.3 / 4, l)
        return OneEuroParams(minCutoff: minCutoff, beta: 4 - 3 * l, dCutoff: 1)
    }
}

/** Glaettungsfaktor eines Tiefpasses erster Ordnung fuer Grenzfrequenz fc und Zeitschritt dt. */
@inlinable func oneEuroAlpha(_ fc: Double, _ dt: Double) -> Double {
    let tau = 1 / (2 * Double.pi * fc)
    return 1 / (1 + tau / dt)
}

public final class OneEuroPoint {
    private var x: Vec3?
    private var dx = Vec3(0, 0, 0)

    public init() {}

    public func reset() {
        x = nil
        dx = Vec3(0, 0, 0)
    }

    /** p: neuer Punkt oder nil (dann wird der Filter zurueckgesetzt). dt in Sekunden. */
    @discardableResult
    public func step(_ p: Vec3?, dt: Double, params: OneEuroParams) -> Vec3? {
        guard let p else {
            reset()
            return nil
        }
        guard let prev = x, dt > 0 else {
            x = p
            return p
        }
        // Geschwindigkeit geglaettet schaetzen, ihre Laenge steuert die Grenzfrequenz.
        let aD = oneEuroAlpha(params.dCutoff, dt)
        dx = dx + aD * ((p - prev) / dt - dx)
        let speed = dx.norm
        let a = oneEuroAlpha(params.minCutoff + params.beta * speed, dt)
        let next = prev + a * (p - prev)
        x = next
        return next
    }
}

/** Eine Gruppe von Punkten (Skelett oder Hand) mit je einem Filter. */
public final class OneEuroGroup {
    private let filters: [OneEuroPoint]

    public init(count: Int) {
        filters = (0..<count).map { _ in OneEuroPoint() }
    }

    public func reset() {
        filters.forEach { $0.reset() }
    }

    @discardableResult
    public func step(_ points: [Vec3?]?, dt: Double, params: OneEuroParams?) -> [Vec3?]? {
        guard let points else {
            reset()
            return nil
        }
        guard let params else { return points }
        return points.enumerated().map { i, p in filters[i].step(p, dt: dt, params: params) }
    }
}
