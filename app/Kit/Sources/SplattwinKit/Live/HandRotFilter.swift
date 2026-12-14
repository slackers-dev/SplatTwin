import Foundation
import simd

// Glaettung und Halten der Fingerwinkel aus WiLoR (Entscheidung 0021), je Hand ein Filter.
//
// WiLoR schaetzt jedes Bild fuer sich: In ruhigen Phasen zittern die Glieder von Bild zu Bild, und wenn eine
// Hand verdeckt oder abgewandt ist, fehlt sie ganz. Ohne Filter sprang die Hand dann auf eine andere Quelle
// (neutrale Hand oder Handpunkte) und wieder zurueck.
//
// Gerechnet wird lokal: jedes Fingerglied gegenueber seinem Elternglied, das Handgelenk gegenueber dem
// Handgelenk von SMPL-X aus GVHMR (arm). So folgt die Hand dem Arm ohne Verzoegerung, geglaettet wird nur
// die Hand selbst. Auf jedem Gelenk laeuft ein One-Euro-Filter fuer Drehungen (wie OneEuroPoint).
// Fehlt die Hand, bleiben die Finger in der letzten Haltung, und das Handgelenk geht in wristRelease
// Sekunden auf das von GVHMR zurueck. Fehlt auch GVHMR, kommt nichts (die Buehne zeigt die neutrale Hand).

public final class HandRotFilter {
    /** Auf dem Testvideo bestimmt: Zittern in Ruhe ein Drittel, hoechstens ein Bild Verzoegerung */
    public static let defaultParams = OneEuroParams(minCutoff: 1.5, beta: 0.5, dCutoff: 1)

    public var params: OneEuroParams
    /** So lange (s) braucht das Handgelenk ohne Messung zurueck auf das von GVHMR */
    public var wristRelease: Double

    private let left: Bool
    /** Lokale Drehungen der 16 Gelenke (0 = Handgelenk gegenueber arm, sonst gegenueber dem Elternglied) */
    private var local: [simd_quatd]?
    /** Geschwindigkeit je Gelenk (rad/s), geglaettet */
    private var speed = [Double](repeating: 0, count: 16)
    /** Handgelenk zu Beginn der Luecke und Zeit seither */
    private var gapStart: simd_quatd?
    private var gapAge = 0.0
    /** Ob local[0] gegenueber arm gilt (sonst in der Welt) */
    private var armBased = false

    public init(left: Bool, params: OneEuroParams = HandRotFilter.defaultParams, wristRelease: Double = 0.5) {
        self.left = left
        self.params = params
        self.wristRelease = wristRelease
    }

    public func reset() {
        local = nil
        speed = [Double](repeating: 0, count: 16)
        gapStart = nil
        gapAge = 0
    }

    /** Ruhe des Handgelenks gegenueber dem von SMPL-X (wie in ManoRotations.world) */
    private var rest: simd_quatd {
        let r = ManoRotations.restRight
        return left ? simd_quatd(ix: r.imag.x, iy: -r.imag.y, iz: -r.imag.z, r: r.real) : r
    }

    /**
     * hand: 16 Drehungen in der Welt (ManoRotations.world) oder nil, wenn WiLoR die Hand nicht hat.
     * arm: Handgelenk von SMPL-X aus GVHMR (rot[20] links, rot[21] rechts) oder nil. dt in Sekunden.
     */
    public func step(_ hand: [SIMD4<Double>]?, arm armVec: SIMD4<Double>?, dt: Double) -> [SIMD4<Double>]? {
        let arm = armVec.map { simd_quatd(vector: $0).normalized }
        if let hand, hand.count == ManoRotations.parents.count {
            if (arm != nil) != armBased { reset() }
            armBased = arm != nil
            let measured = Self.toLocal(hand.map { simd_quatd(vector: $0).normalized }, arm: arm)
            gapStart = nil
            gapAge = 0
            guard var state = local, dt > 0 else {
                local = measured
                return Self.toWorld(measured, arm: arm)
            }
            let aD = oneEuroAlpha(params.dCutoff, dt)
            for j in 0..<state.count {
                var x = measured[j]
                if simd_dot(x.vector, state[j].vector) < 0 { x = simd_quatd(vector: -x.vector) }
                let angle = Self.angle(state[j], x)
                speed[j] += aD * (angle / dt - speed[j])
                let a = oneEuroAlpha(params.minCutoff + params.beta * speed[j], dt)
                state[j] = simd_slerp(state[j], x, a).normalized
            }
            local = state
            return Self.toWorld(state, arm: arm)
        }
        // Keine Hand: halten, solange GVHMR den Arm hat.
        guard var state = local, armBased, let arm else {
            reset()
            return nil
        }
        if gapStart == nil { gapStart = state[0] }
        gapAge += max(0, dt)
        let k = wristRelease > 0 ? min(1, gapAge / wristRelease) : 1
        state[0] = simd_slerp(gapStart!, rest, k).normalized
        local = state
        speed = [Double](repeating: 0, count: 16)
        return Self.toWorld(state, arm: arm)
    }

    private static func angle(_ a: simd_quatd, _ b: simd_quatd) -> Double {
        2 * acos(min(1, abs(simd_dot(a.vector, b.vector))))
    }

    private static func toLocal(_ world: [simd_quatd], arm: simd_quatd?) -> [simd_quatd] {
        world.enumerated().map { j, w in
            let p = ManoRotations.parents[j]
            if p < 0 { return arm.map { ($0.inverse * w).normalized } ?? w }
            return (world[p].inverse * w).normalized
        }
    }

    private static func toWorld(_ local: [simd_quatd], arm: simd_quatd?) -> [SIMD4<Double>] {
        var world = [simd_quatd](repeating: simd_quatd(ix: 0, iy: 0, iz: 0, r: 1), count: local.count)
        for (j, l) in local.enumerated() {
            let p = ManoRotations.parents[j]
            world[j] = (p < 0 ? (arm.map { $0 * l } ?? l) : world[p] * l).normalized
        }
        return world.map { q in q.real < 0 ? -q.vector : q.vector }
    }
}
