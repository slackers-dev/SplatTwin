import simd
import XCTest
@testable import SplattwinKit

final class HandRotFilterTests: XCTestCase {
    private let dt = 1.0 / 30

    /** Hand in der Welt aus Handgelenk (gegenueber arm) und einer Kruemmung des Zeigefingers (Glied 1) */
    private func hand(arm: simd_quatd, wrist: simd_quatd, indexCurl: Double) -> [SIMD4<Double>] {
        var local = [simd_quatd](repeating: simd_quatd(ix: 0, iy: 0, iz: 0, r: 1), count: 16)
        local[0] = wrist
        local[1] = simd_quatd(angle: indexCurl, axis: SIMD3(0, 0, 1))
        var world = local
        for j in 0..<16 {
            let p = ManoRotations.parents[j]
            world[j] = p < 0 ? arm * local[j] : world[p] * local[j]
        }
        return world.map(\.vector)
    }

    private func angle(_ a: SIMD4<Double>, _ b: SIMD4<Double>) -> Double {
        2 * acos(min(1, abs(simd_dot(a, b)))) * 180 / .pi
    }

    func testSteadyHandPassesUnchanged() {
        let f = HandRotFilter(left: false)
        let arm = simd_quatd(angle: 0.4, axis: SIMD3(0, 1, 0))
        let h = hand(arm: arm, wrist: simd_quatd(angle: 0.2, axis: SIMD3(1, 0, 0)), indexCurl: 0.6)
        var out: [SIMD4<Double>]?
        for _ in 0..<10 { out = f.step(h, arm: arm.vector, dt: dt) }
        for j in 0..<16 { XCTAssertLessThan(angle(out![j], h[j]), 0.01) }
    }

    func testJitterIsDampedButLargeMovesFollow() {
        let f = HandRotFilter(left: false)
        let arm = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)
        let w = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)
        // Zittern um 0.5 rad mit +-3 Grad
        var outs: [Double] = []
        for i in 0..<60 {
            let curl = 0.5 + (i % 2 == 0 ? 1 : -1) * 3 * .pi / 180
            let o = f.step(hand(arm: arm, wrist: w, indexCurl: curl), arm: arm.vector, dt: dt)!
            if i >= 30 { outs.append(angle(o[0], o[1])) }
        }
        let jitter = zip(outs, outs.dropFirst()).map { abs($0 - $1) }.max()!
        XCTAssertLessThan(jitter, 3, "rohes Zittern 6 Grad von Bild zu Bild")
        // Faust: 90 Grad in einem Bild, nach 5 Bildern (170 ms) fast ganz da
        var o: [SIMD4<Double>] = []
        for _ in 0..<5 { o = f.step(hand(arm: arm, wrist: w, indexCurl: 0.5 + .pi / 2), arm: arm.vector, dt: dt)! }
        XCTAssertGreaterThan(angle(o[0], o[1]), 0.9 * (0.5 * 180 / .pi + 90))
    }

    func testGapHoldsFingersAndReturnsWristToArm() {
        let f = HandRotFilter(left: false, wristRelease: 0.5)
        let arm = simd_quatd(angle: 0.3, axis: SIMD3(0, 0, 1))
        let wrist = simd_quatd(angle: 0.5, axis: SIMD3(1, 0, 0))
        let h = hand(arm: arm, wrist: wrist, indexCurl: 1.0)
        for _ in 0..<5 { _ = f.step(h, arm: arm.vector, dt: dt) }
        // Luecke von einer Sekunde, der Arm dreht sich weiter
        let moved = simd_quatd(angle: 0.8, axis: SIMD3(0, 1, 0)) * arm
        var o: [SIMD4<Double>] = []
        for _ in 0..<30 { o = f.step(nil, arm: moved.vector, dt: dt)! }
        // Handgelenk: wie GVHMR (Arm mal Ruhe), Finger in der letzten Haltung
        XCTAssertLessThan(angle(o[0], (moved * ManoRotations.restRight).vector), 0.01)
        let curl = (simd_quatd(vector: o[0]).inverse * simd_quatd(vector: o[1])).angle
        XCTAssertEqual(curl, 1.0, accuracy: 1e-6)
    }

    func testNothingWithoutHandAndArm() {
        let f = HandRotFilter(left: true)
        XCTAssertNil(f.step(nil, arm: nil, dt: dt))
        let arm = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)
        _ = f.step(hand(arm: arm, wrist: arm, indexCurl: 0.3), arm: arm.vector, dt: dt)
        XCTAssertNil(f.step(nil, arm: nil, dt: dt), "ohne GVHMR kein Halten")
        XCTAssertNil(f.step(nil, arm: arm.vector, dt: dt), "nach dem Zuruecksetzen nichts mehr zu halten")
    }
}
