import Foundation
import XCTest
@testable import SplattwinKit

// Tests fuer den Swift-Port aus dem Browser-Prototyp (pose-hold, body-limits, height, settle, face, hands, turn):
// 1. die Vitest-Tests des Prototyps, uebersetzt nach XCTest
// 2. goldene Werte: der TypeScript-Code mit festen Eingaben, Swift muss auf 1e-9 dieselben Zahlen liefern.
// Prototyp und Generator der Fixtures liegen im Git-Tag browser-prototyp, siehe Tests/fixtures-gen/README.md.

private let tolerance = 1e-9

// MARK: - Hilfen

/** Stehende Person, Blick zur Kamera (x links der Person, y oben, z nach vorne). */
private func holdBody() -> [Vec3?] {
    var P = [Vec3?](repeating: nil, count: 33)
    P[BodyJoint.lSh] = Vec3(0.18, 0.5, 0)
    P[BodyJoint.rSh] = Vec3(-0.18, 0.5, 0)
    P[BodyJoint.lHip] = Vec3(0.1, 0, 0)
    P[BodyJoint.rHip] = Vec3(-0.1, 0, 0)
    P[BodyJoint.lEl] = Vec3(0.2, 0.2, 0)
    P[BodyJoint.lWr] = Vec3(0.2, -0.05, 0.1)
    return P
}

/** Dreht alle Punkte um die senkrechte Achse. */
private func turnPoints(_ P: [Vec3?], _ a: Double) -> [Vec3?] {
    P.map { p in p.map { Vec3($0.x * cos(a) + $0.z * sin(a), $0.y, -$0.x * sin(a) + $0.z * cos(a)) } }
}

private func limitsBody() -> [Vec3?] {
    var P = [Vec3?](repeating: nil, count: 33)
    P[BodyJoint.lSh] = Vec3(0.18, 0.5, 0)
    P[BodyJoint.rSh] = Vec3(-0.18, 0.5, 0)
    P[BodyJoint.lHip] = Vec3(0.1, 0, 0)
    P[BodyJoint.rHip] = Vec3(-0.1, 0, 0)
    P[BodyJoint.lEar] = Vec3(0.07, 0.75, 0)
    P[BodyJoint.rEar] = Vec3(-0.07, 0.75, 0)
    return P
}

private func fixture(_ name: String) throws -> [String: Any] {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/core-body/\(name).json")
    let data = try Data(contentsOf: url)
    return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
}

private func num(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }
private func vec(_ v: Any?) -> Vec3? {
    guard let a = v as? [Any], a.count == 3 else { return nil }
    return Vec3(num(a[0])!, num(a[1])!, num(a[2])!)
}
private func points(_ v: Any?) -> [Vec3?]? { (v as? [Any]).map { $0.map(vec) } }
private func doubles(_ v: Any?) -> [Double]? { (v as? [Any]).map { $0.map { num($0)! } } }
private func landmark(_ v: Any?) -> Landmark {
    let d = v as! [String: Any]
    return Landmark(x: num(d["x"])!, y: num(d["y"])!, z: num(d["z"]) ?? 0, visibility: num(d["visibility"]) ?? 1)
}
private func landmarks(_ v: Any?) -> [Landmark] { (v as! [Any]).map(landmark) }
private func face(_ v: Any?) -> FacePose? {
    guard let d = v as? [String: Any] else { return nil }
    return FacePose(q: doubles(d["q"])!, jaw: num(d["jaw"])!)
}

private func assertClose(_ a: Double?, _ b: Double?, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
    switch (a, b) {
    case (nil, nil): return
    case let (x?, y?): XCTAssertEqual(x, y, accuracy: tolerance, what, file: file, line: line)
    default: XCTFail("\(what): \(String(describing: a)) != \(String(describing: b))", file: file, line: line)
    }
}

private func assertClose(_ a: Vec3?, _ b: Vec3?, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
    switch (a, b) {
    case (nil, nil): return
    case let (x?, y?): for k in 0..<3 { XCTAssertEqual(x[k], y[k], accuracy: tolerance, "\(what)[\(k)]", file: file, line: line) }
    default: XCTFail("\(what): \(String(describing: a)) != \(String(describing: b))", file: file, line: line)
    }
}

private func assertClose(_ a: [Vec3?]?, _ b: [Vec3?]?, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
    switch (a, b) {
    case (nil, nil): return
    case let (x?, y?):
        XCTAssertEqual(x.count, y.count, "\(what): Anzahl", file: file, line: line)
        for i in 0..<min(x.count, y.count) { assertClose(x[i], y[i], "\(what) #\(i)", file: file, line: line) }
    default: XCTFail("\(what): nil != Werte", file: file, line: line)
    }
}

private func assertClose(_ a: [Double]?, _ b: [Double]?, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
    switch (a, b) {
    case (nil, nil): return
    case let (x?, y?):
        XCTAssertEqual(x.count, y.count, "\(what): Anzahl", file: file, line: line)
        for i in 0..<min(x.count, y.count) { XCTAssertEqual(x[i], y[i], accuracy: tolerance, "\(what) #\(i)", file: file, line: line) }
    default: XCTFail("\(what): nil != Werte", file: file, line: line)
    }
}

final class CoreBodyTests: XCTestCase {
    // MARK: - pose-hold.test.ts

    func testHoldKeepsLostWristAtElbow() {
        let h = PoseHold()
        _ = h.step(holdBody(), dt: 1.0 / 30)
        var P = holdBody()
        P[BodyJoint.lWr] = nil
        P[BodyJoint.lEl] = Vec3(0.25, 0.2, 0) // Ellbogen bewegt sich 5 cm
        let out = h.step(P, dt: 1.0 / 30)!
        XCTAssertEqual(out[BodyJoint.lWr]!.x, 0.25, accuracy: 1e-5)
        XCTAssertEqual(out[BodyJoint.lWr]!.z, 0.1, accuracy: 1e-5)
    }

    func testHoldTurnsFrozenLimbsWithTorso() {
        let h = PoseHold()
        _ = h.step(holdBody(), dt: 1.0 / 30)
        var P = turnPoints(holdBody(), .pi / 2)
        P[BodyJoint.lWr] = nil
        P[BodyJoint.lEl] = nil
        let out = h.step(P, dt: 1.0 / 30)!
        let want = turnPoints(holdBody(), .pi / 2)[BodyJoint.lWr]!
        for k in 0..<3 { XCTAssertEqual(out[BodyJoint.lWr]![k], want[k], accuracy: 1e-5) }
    }

    func testHoldGivesUpAfterHoldTime() {
        let h = PoseHold(maxHoldS: 1)
        _ = h.step(holdBody(), dt: 1.0 / 30)
        var P = holdBody()
        P[BodyJoint.lWr] = nil
        var out: [Vec3?]?
        for _ in 0..<40 { out = h.step(P, dt: 1.0 / 30) }
        XCTAssertNil(out![BodyJoint.lWr])
    }

    func testHoldKeepsLostHandAtWrist() {
        let h = PoseHold()
        let hand = (0..<21).map { Vec3(0, -0.01 * Double($0), 0) }
        _ = h.stepHand(.left, hand: hand, wrist: Vec3(0, 0, 0), dt: 1.0 / 30)
        let held = h.stepHand(.left, hand: nil, wrist: Vec3(0.1, 0, 0), dt: 1.0 / 30)!
        XCTAssertEqual(held[0], Vec3(0.1, 0, 0))
        XCTAssertEqual(held[20].y, -0.2, accuracy: 1e-6)
    }

    func testHoldReturnsNilWithoutPerson() {
        let h = PoseHold()
        XCTAssertNil(h.step(nil, dt: 1.0 / 30))
    }

    // MARK: - body-limits.test.ts

    func testLimitsPushHandOutOfBelly() {
        var P = limitsBody()
        P[BodyJoint.lWr] = Vec3(0.02, 0.2, 0.03) // im Rumpf
        var r = LimitReport()
        let out = limitBody(P, report: &r)!
        XCTAssertEqual(r.pushed, 1)
        XCTAssertGreaterThan(out[BodyJoint.lWr]!.z, 0.1) // vor dem Bauch
        XCTAssertEqual(P[BodyJoint.lWr]!.z, 0.03) // Eingabe unveraendert
    }

    func testLimitsLeaveHandsBesideBody() {
        var P = limitsBody()
        P[BodyJoint.lWr] = Vec3(0.3, 0.1, 0)
        XCTAssertEqual(limitBody(P)![BodyJoint.lWr]!, Vec3(0.3, 0.1, 0))
    }

    func testLimitsKeepHandOutsideHead() {
        var P = limitsBody()
        P[BodyJoint.lWr] = Vec3(0.03, 0.8, 0)
        let out = limitBody(P)!
        XCTAssertGreaterThan(VecMath.norm(VecMath.sub(out[BodyJoint.lWr]!, Vec3(0, 0.75, 0))), 0.11)
    }

    func testLimitsKneeDoesNotBendForward() {
        let left = Vec3(1, 0, 0)
        let H = Vec3(0, 0, 0), K = Vec3(0, -0.45, 0)
        // Unterschenkel 30 Grad nach vorne: unmoeglich
        let bad = limitKnee(H, K, Vec3(0, -0.45 - 0.4 * cos(0.52), 0.4 * sin(0.52)), left: left)!
        XCTAssertLessThan(bad.z, 0.4 * sin(0.15))
        XCTAssertEqual(VecMath.norm(VecMath.sub(bad, K)), 0.4, accuracy: 1e-6)
        // 30 Grad nach hinten: normales Beugen
        XCTAssertNil(limitKnee(H, K, Vec3(0, -0.45 - 0.4 * cos(0.52), -0.4 * sin(0.52)), left: left))
    }

    // MARK: - height.test.ts

    private let heightDt = 1.0 / 30
    private func still(_ y: Double?, _ n: Int = 10) -> [Double?] { [Double?](repeating: y, count: n) }
    private func run(_ h: StandingHeight, _ ys: [Double?]) -> [Double?] { ys.map { h.step($0, dt: heightDt) } }

    func testHeightMeasuresSquatRelativeToStart() {
        let h = StandingHeight()
        let out = run(h, still(1.2) + [0.8, 1.2])
        XCTAssertEqual(out[out.count - 2]!, -0.4, accuracy: 0.005)
        XCTAssertEqual(out[out.count - 1]!, 0, accuracy: 0.005)
    }

    func testHeightWaitsUntilMeasurementIsCalm() {
        let h = StandingHeight()
        let out = run(h, [1.9, 0.4, 1.5, 0.9] + still(1.2))
        XCTAssertTrue(out.prefix(4).allSatisfy { $0 == nil })
        XCTAssertEqual(out.last!!, 0, accuracy: 0.005)
        XCTAssertEqual(h.step(0.9, dt: heightDt)!, -0.3, accuracy: 0.005)
    }

    func testHeightAcceptsShortJump() {
        let h = StandingHeight()
        let out = run(h, still(1) + still(1.3, 15) + [1])
        XCTAssertEqual(out[out.count - 2]!, 0.3, accuracy: 0.005)
        XCTAssertEqual(out[out.count - 1]!, 0, accuracy: 0.005)
    }

    func testHeightTakesLongerHigherStandAsNewReference() {
        let h = StandingHeight()
        let out = run(h, still(0.8) + still(1.2, 60))
        XCTAssertEqual(out.last!!, 0, accuracy: 0.005)
        XCTAssertEqual(h.step(0.8, dt: heightDt)!, -0.4, accuracy: 0.005)
    }

    func testHeightRestartsAfterPersonWasGone() {
        let h = StandingHeight()
        _ = run(h, still(1.2) + still(nil, 40))
        XCTAssertNil(h.step(0.7, dt: heightDt))
    }

    // MARK: - settle.test.ts

    func testSettleIgnoresRestlessFirstFrames() {
        let s = Settle(frames: 4, spread: 0.1)
        let seq = [Vec3(0, 0, -15), Vec3(0.5, 0, -8), Vec3(0, 0, -3), Vec3(0.02, 0, -3.02), Vec3(0, 0, -3), Vec3(0.02, 0, -2.98)]
        let out = seq.map { s.step($0) }
        XCTAssertTrue(out.prefix(5).allSatisfy { $0 == nil })
        XCTAssertEqual(out[5]!.x, 0.01, accuracy: 0.005)
        XCTAssertEqual(out[5]!.z, -3, accuracy: 0.005)
    }

    // MARK: - face.test.ts

    /** Drehung um y (Kopf dreht nach links der Person) als 4x4 spaltenweise, mit Skalierung. */
    private func yawMatrix(_ deg: Double, _ s: Double = 3) -> [Double] {
        let a = deg * .pi / 180, c = cos(a) * s, si = sin(a) * s
        return [c, 0, -si, 0, 0, s, 0, 0, si, 0, c, 0, 1, 2, -30, 1]
    }

    func testFaceReadsRotationFromMatrix() {
        let q = quatFromMatrix(yawMatrix(30))
        XCTAssertEqual(q[1], sin(.pi / 12), accuracy: 1e-5)
        XCTAssertEqual(q[3], cos(.pi / 12), accuracy: 1e-5)
        XCTAssertEqual(quatFromMatrix(yawMatrix(0)), [0, 0, 0, 1])
        // auch grosse Drehungen (anderer Zweig der Umrechnung)
        let back = quatFromMatrix(yawMatrix(170))
        XCTAssertEqual(abs(back[1]), sin(85 * .pi / 180), accuracy: 1e-4)
    }

    func testFaceMixesOnShorterPathAndJawLinearly() {
        let a = quatFromMatrix(yawMatrix(0)), b = quatFromMatrix(yawMatrix(40))
        let m = mixQuat(a, b.map { -$0 }, 0.5) // gleiche Drehung, anderes Vorzeichen
        XCTAssertEqual(m[1], sin(.pi / 18), accuracy: 0.005)
        XCTAssertEqual(mixFace(FacePose(q: a, jaw: 0), FacePose(q: b, jaw: 1), 0.25)!.jaw, 0.25, accuracy: 0.005)
        XCTAssertEqual(mixFace(nil, FacePose(q: b, jaw: 1), 0.5)!.jaw, 1)
    }

    func testFaceCropsHeadFromBodyPoints() {
        var img = [Landmark](repeating: Landmark(x: 0.5, y: 0.5), count: 33)
        img[0] = Landmark(x: 0.5, y: 0.2)
        img[7] = Landmark(x: 0.52, y: 0.19)
        img[8] = Landmark(x: 0.48, y: 0.19)
        img[11] = Landmark(x: 0.6, y: 0.3)
        img[12] = Landmark(x: 0.4, y: 0.3)
        let c = headCrop(img, width: 1000, height: 2000)!
        XCTAssertEqual(c.size, 220, accuracy: 0.005)
        XCTAssertEqual(c.x + c.size / 2, 500, accuracy: 0.005)
        img[0] = Landmark(x: 0.5, y: 0.2, visibility: 0.1)
        XCTAssertNil(headCrop(img, width: 1000, height: 2000))
    }

    // MARK: - hands.test.ts

    private func hand(_ x: Double, _ y: Double) -> [Landmark] { [Landmark](repeating: Landmark(x: x, y: y), count: 21) }

    private func handImage() -> [Landmark] {
        var img = [Landmark](repeating: Landmark(x: 0.5, y: 0.5), count: 33)
        img[BodyJoint.lWr] = Landmark(x: 0.7, y: 0.6)
        img[BodyJoint.rWr] = Landmark(x: 0.3, y: 0.6)
        return img
    }

    func testHandsAssignedToNearestWristRegardlessOfOrder() {
        let hands = [
            HandDetection(handedness: "Left", score: 1, image: hand(0.31, 0.6), world: hand(1, 0)),
            HandDetection(handedness: "Left", score: 1, image: hand(0.69, 0.61), world: hand(2, 0)),
        ]
        let out = assignHands(hands, img: handImage())
        XCTAssertEqual(out.right?[0].x, 1)
        XCTAssertEqual(out.left?[0].x, 2)
    }

    func testHandsDropHandsWithoutMatchingWrist() {
        let hands = [HandDetection(handedness: "Left", score: 1, image: hand(0.5, 0.1), world: hand(1, 0))]
        let out = assignHands(hands, img: handImage())
        XCTAssertEqual(out, HandPair<[Vec3]>())
    }

    // MARK: - turn.test.ts

    func testWrapDegreesStaysInRange() {
        XCTAssertEqual(wrapDegrees(190), -170)
        XCTAssertEqual(wrapDegrees(-190), 170)
        XCTAssertEqual(wrapDegrees(10), 10)
    }

    func testTurnCountsFullTurnIn20s() {
        let c = TurnCounter(yaw: 0, now: 0)
        var t = 33.0
        while t <= 20000 {
            c.update(yaw: wrapDegrees(t / 20000 * 360), now: t)
            t += 33
        }
        XCTAssertGreaterThan(c.fraction, 0.99)
        XCTAssertEqual(c.speed, 18, accuracy: 0.5)
    }

    func testTurnIgnoresJumpsFromSwappedShoulders() {
        let c = TurnCounter(yaw: 0, now: 0)
        c.update(yaw: 10, now: 100)
        c.update(yaw: -170, now: 200) // Sprung um 180 Grad
        c.update(yaw: -160, now: 300)
        XCTAssertEqual(c.turned, 20)
    }

    func testTurnSkipsFramesWithoutPerson() {
        let c = TurnCounter(yaw: 0, now: 0)
        c.update(yaw: nil, now: 100)
        c.update(yaw: 30, now: 200)
        XCTAssertEqual(c.turned, 30)
    }

    // MARK: - Goldene Werte aus TypeScript

    func testGoldenPoseHold() throws {
        let d = try fixture("pose-hold")
        let h = PoseHold(maxHoldS: num(d["maxHoldS"])!)
        let steps = d["steps"] as! [[String: Any]]
        XCTAssertGreaterThan(steps.count, 0)
        for (k, s) in steps.enumerated() {
            let out = h.step(points(s["input"]), dt: num(s["dt"])!)
            assertClose(out, points(s["output"]), "step \(k)")
        }
        for (k, s) in (d["handSteps"] as! [[String: Any]]).enumerated() {
            let side = HandSide(rawValue: s["side"] as! String)!
            let input = points(s["input"])?.map { $0! }
            let out = h.stepHand(side, hand: input, wrist: vec(s["wrist"]), dt: num(s["dt"])!)
            assertClose(out?.map { Optional($0) }, points(s["output"]), "hand \(k)")
        }
        for (k, c) in (d["basis"] as! [[String: Any]]).enumerated() {
            assertClose(torsoBasis(points(c["input"])!)?.e, doubles(c["output"]), "basis \(k)")
        }
    }

    func testGoldenBodyLimits() throws {
        let d = try fixture("body-limits")
        XCTAssertTrue(d["nullInput"] is NSNull)
        XCTAssertNil(limitBody(nil))
        for (k, c) in (d["cases"] as! [[String: Any]]).enumerated() {
            var r = LimitReport()
            let out = limitBody(points(c["input"]), report: &r)
            assertClose(out, points(c["output"]), "case \(k)")
            let want = c["report"] as! [String: Any]
            XCTAssertEqual(r, LimitReport(pushed: (want["pushed"] as! NSNumber).intValue, knees: (want["knees"] as! NSNumber).intValue), "report \(k)")
        }
        for (k, c) in (d["knees"] as! [[String: Any]]).enumerated() {
            let out = limitKnee(vec(c["H"])!, vec(c["K"])!, vec(c["A"])!, left: vec(c["left"])!)
            assertClose(out, vec(c["output"]), "knee \(k)")
        }
    }

    func testGoldenHeight() throws {
        let d = try fixture("height")
        let h = StandingHeight()
        for (k, s) in (d["steps"] as! [[String: Any]]).enumerated() {
            assertClose(h.step(num(s["y"]), dt: num(s["dt"])!), num(s["output"]), "step \(k)")
        }
    }

    func testGoldenSettle() throws {
        let d = try fixture("settle")
        for run in d["runs"] as! [[String: Any]] {
            let s = Settle(frames: (run["frames"] as! NSNumber).intValue, spread: num(run["spread"])!)
            for (k, st) in (run["steps"] as! [[String: Any]]).enumerated() {
                assertClose(s.step(vec(st["input"])), vec(st["output"]), "settle \(s.frames) step \(k)")
            }
        }
    }

    func testGoldenFace() throws {
        let d = try fixture("face")
        for (k, c) in (d["quats"] as! [[String: Any]]).enumerated() {
            assertClose(quatFromMatrix(doubles(c["m"])!), doubles(c["output"]), "quat \(k)")
        }
        for (k, c) in (d["mixes"] as! [[String: Any]]).enumerated() {
            assertClose(mixQuat(doubles(c["a"])!, doubles(c["b"])!, num(c["k"])!), doubles(c["output"]), "mix \(k)")
        }
        for (k, c) in (d["faces"] as! [[String: Any]]).enumerated() {
            let out = mixFace(face(c["a"]), face(c["b"]), num(c["k"])!)
            let want = face(c["output"])
            assertClose(out?.q, want?.q, "face q \(k)")
            assertClose(out?.jaw, want?.jaw, "face jaw \(k)")
        }
        for (k, c) in (d["crops"] as! [[String: Any]]).enumerated() {
            let out = headCrop(landmarks(c["img"]), width: num(c["width"])!, height: num(c["height"])!)
            let want = c["output"] as? [String: Any]
            assertClose(out.map { [$0.x, $0.y, $0.size] }, want.map { [num($0["x"])!, num($0["y"])!, num($0["size"])!] }, "crop \(k)")
        }
    }

    func testGoldenHands() throws {
        let d = try fixture("hands")
        for (k, c) in (d["cases"] as! [[String: Any]]).enumerated() {
            let hands = (c["hands"] as! [[String: Any]]).map {
                HandDetection(handedness: $0["handedness"] as! String, score: num($0["score"])!,
                              image: landmarks($0["image"]), world: landmarks($0["world"]))
            }
            let out = assignHands(hands, img: landmarks(c["img"]))
            let want = c["output"] as! [String: Any]
            assertClose(out.left?.map { Optional($0) }, points(want["Left"]), "hands \(k) links")
            assertClose(out.right?.map { Optional($0) }, points(want["Right"]), "hands \(k) rechts")
        }
    }

    func testGoldenTurn() throws {
        let d = try fixture("turn")
        for c in d["wrap"] as! [[String: Any]] {
            assertClose(wrapDegrees(num(c["deg"])!), num(c["output"]), "wrap \(num(c["deg"])!)")
        }
        for (k, c) in (d["yaws"] as! [[String: Any]]).enumerated() {
            assertClose(shoulderYaw(landmarks(c["world"])), num(c["output"]), "yaw \(k)")
        }
        let counter = d["counter"] as! [String: Any]
        let tc = TurnCounter(yaw: num(counter["yaw"]), now: num(counter["now"])!)
        for (k, s) in (counter["steps"] as! [[String: Any]]).enumerated() {
            tc.update(yaw: num(s["yaw"]), now: num(s["now"])!)
            assertClose(tc.turned, num(s["turned"]), "turned \(k)")
            assertClose(tc.speed, num(s["speed"]), "speed \(k)")
            assertClose(tc.fraction, num(s["fraction"]), "fraction \(k)")
        }
    }
}
