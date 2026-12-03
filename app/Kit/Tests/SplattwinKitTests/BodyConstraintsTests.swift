import XCTest
@testable import SplattwinKit

/// Koerperregeln (BodyConstraints): Knochenlaengen, Gelenkwinkel, Kopf, Sprungsperre, vertauschte Seiten.
final class BodyConstraintsTests: XCTestCase {
    /// Stehende Person in Avatar-Achsen (x rechts im Bild, y oben, z zum Betrachter), relativ zur Huefte,
    /// frontal zur Kamera: die linke Seite der Person liegt im Bild rechts (+x).
    static func standing() -> [Vec3?] {
        var P = [Vec3?](repeating: nil, count: PoseIndex.count)
        P[0] = Vec3(0, 0.62, 0.08)
        for i in 1...6 { P[i] = Vec3(i <= 3 ? 0.03 : -0.03, 0.65, 0.07) }
        P[BodyJoint.lEar] = Vec3(0.07, 0.62, 0)
        P[BodyJoint.rEar] = Vec3(-0.07, 0.62, 0)
        P[9] = Vec3(0.02, 0.58, 0.07)
        P[10] = Vec3(-0.02, 0.58, 0.07)
        P[BodyJoint.lSh] = Vec3(0.18, 0.5, 0)
        P[BodyJoint.rSh] = Vec3(-0.18, 0.5, 0)
        P[BodyJoint.lEl] = Vec3(0.2, 0.22, 0)
        P[BodyJoint.rEl] = Vec3(-0.2, 0.22, 0)
        P[BodyJoint.lWr] = Vec3(0.21, -0.03, 0.02)
        P[BodyJoint.rWr] = Vec3(-0.21, -0.03, 0.02)
        for i in [17, 19, 21] { P[i] = Vec3(0.21, -0.1, 0.03) }
        for i in [18, 20, 22] { P[i] = Vec3(-0.21, -0.1, 0.03) }
        P[BodyJoint.lHip] = Vec3(0.1, 0, 0)
        P[BodyJoint.rHip] = Vec3(-0.1, 0, 0)
        P[BodyJoint.lKn] = Vec3(0.1, -0.42, 0.02)
        P[BodyJoint.rKn] = Vec3(-0.1, -0.42, 0.02)
        P[BodyJoint.lAn] = Vec3(0.1, -0.82, 0)
        P[BodyJoint.rAn] = Vec3(-0.1, -0.82, 0)
        P[29] = Vec3(0.1, -0.86, -0.04)
        P[30] = Vec3(-0.1, -0.86, -0.04)
        P[31] = Vec3(0.1, -0.88, 0.12)
        P[32] = Vec3(-0.1, -0.88, 0.12)
        return P
    }

    func testTorsoBasisFacesCamera() throws {
        let R = try XCTUnwrap(torsoBasis(Self.standing()))
        // x links der Person = +x im Bild, z vorne = zur Kamera = +z in Avatar-Achsen
        XCTAssertGreaterThan(R[0], 0.9)
        XCTAssertGreaterThan(R[8], 0.9)
    }

    func testRatiosFromRig() throws {
        let rig: [String: [Double]] = [
            "lEar": [0.07, 1.7, 0], "rEar": [-0.07, 1.7, 0],
            "lSh": [0.18, 1.5, 0], "rSh": [-0.18, 1.5, 0], "lEl": [0.2, 1.2, 0], "rEl": [-0.2, 1.2, 0],
            "lWr": [0.2, 0.95, 0], "rWr": [-0.2, 0.95, 0], "lHip": [0.1, 1.0, 0], "rHip": [-0.1, 1.0, 0],
            "lKn": [0.1, 0.55, 0], "rKn": [-0.1, 0.55, 0], "lAn": [0.1, 0.1, 0], "rAn": [-0.1, 0.1, 0],
        ]
        let r = try XCTUnwrap(BodyProportions.ratios(rig: rig))
        // Rumpfhoehe 0.5: Unterschenkel 0.45 -> 0.9, Oberarm ~0.3007 -> ~0.6
        XCTAssertEqual(r[.lShin]!, 0.9, accuracy: 1e-9)
        XCTAssertEqual(r[.lUpperArm]!, hypot(0.02, 0.3) / 0.5, accuracy: 1e-9)
        XCTAssertEqual(r[.neck]!, 0.4, accuracy: 1e-9)
    }

    func testRatiosFromRealRig() throws {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0 ..< 5 { url.deleteLastPathComponent() }
        let file = url.appendingPathComponent("data/runs/lhm-beni/rig.json")
        guard let data = try? Data(contentsOf: file) else { throw XCTSkip("rig.json fehlt: \(file.path)") }
        struct Rig: Decodable { var joints: [String: [Double]] }
        let r = try XCTUnwrap(BodyProportions.ratios(rig: JSONDecoder().decode(Rig.self, from: data).joints))
        print("Proportionen lhm-beni: " + Bone.allCases.map { "\($0.rawValue) \(String(format: "%.2f", r[$0]!))" }.joined(separator: ", "))
        // Menschliche Proportionen: Oberschenkel und Unterschenkel etwa so lang wie der Rumpf
        XCTAssertEqual(r[.lThigh]!, 0.9, accuracy: 0.35)
        XCTAssertEqual(r[.lShin]!, 0.85, accuracy: 0.35)
    }

    func testBoneLengthsFromModel() throws {
        let p = BodyProportions(model: Dictionary(uniqueKeysWithValues: Bone.allCases.map { ($0, 0.5) }))
        for _ in 0 ..< BodyProportions.minSamples { p.observe(Self.standing()) }
        var P = Self.standing()
        P[BodyJoint.lWr] = Vec3(0.21, -0.4, 0.02) // Unterarm viel zu lang
        var report = LimitReport()
        let out = try XCTUnwrap(constrainBody(P, proportions: p, report: &report))
        // Rumpfhoehe 0.5 -> Unterarm 0.25
        XCTAssertEqual((out[BodyJoint.lWr]! - out[BodyJoint.lEl]!).norm, 0.25, accuracy: 1e-6)
        XCTAssertGreaterThan(report.lengths, 0)
        // Finger wandern mit dem Handgelenk
        XCTAssertEqual(out[19]!.y - out[BodyJoint.lWr]!.y, P[19]!.y - P[BodyJoint.lWr]!.y, accuracy: 1e-9)
    }

    func testLearnedLengthsWithoutModel() {
        let p = BodyProportions()
        XCTAssertNil(p.length(.lForearm))
        for _ in 0 ..< BodyProportions.minSamples { p.observe(Self.standing()) }
        let expected = (Self.standing()[BodyJoint.lWr]! - Self.standing()[BodyJoint.lEl]!).norm
        XCTAssertEqual(p.length(.lForearm)!, expected, accuracy: 1e-9)
    }

    func testElbowCannotFoldCompletely() throws {
        var P = Self.standing()
        // Unterarm genau zurueck auf den Oberarm gefaltet (180 Grad Beugung)
        P[BodyJoint.lWr] = P[BodyJoint.lEl]! + (P[BodyJoint.lSh]! - P[BodyJoint.lEl]!) * 0.9 + Vec3(0, 0, 0.001)
        var report = LimitReport()
        let out = try XCTUnwrap(constrainBody(P, proportions: BodyProportions(), report: &report))
        let u = out[BodyJoint.lEl]! - out[BodyJoint.lSh]!, f = out[BodyJoint.lWr]! - out[BodyJoint.lEl]!
        let bend = acos(u.dot(f) / (u.norm * f.norm)) * 180 / .pi
        XCTAssertEqual(bend, JointRange.elbowFlexion, accuracy: 0.5)
        XCTAssertGreaterThan(report.angles, 0)
    }

    func testThighCannotGoFarBehind() throws {
        var P = Self.standing()
        // Linkes Knie weit hinter dem Koerper (-z = weg von der Kamera = hinten bei frontaler Person)
        P[BodyJoint.lKn] = Vec3(0.1, -0.2, -0.37)
        var report = LimitReport()
        let out = try XCTUnwrap(constrainBody(P, proportions: BodyProportions(), report: &report))
        let d = out[BodyJoint.lKn]! - out[BodyJoint.lHip]!
        let back = atan2(-d.z, -d.y) * 180 / .pi
        XCTAssertEqual(back, JointRange.hipExtension, accuracy: 0.5)
    }

    func testNaturalPoseIsUntouched() throws {
        let P = Self.standing()
        var report = LimitReport()
        let out = try XCTUnwrap(constrainBody(P, proportions: BodyProportions(), report: &report))
        XCTAssertEqual(report.angles, 0)
        for i in 0 ..< PoseIndex.count { XCTAssertEqual((out[i]! - P[i]!).norm, 0, accuracy: 1e-9, "Punkt \(i)") }
    }

    func testFaceLimits() {
        func q(yaw: Double) -> FacePose { FacePose(q: [0, sin(yaw / 2), 0, cos(yaw / 2)], jaw: 0.3) }
        var report = LimitReport()
        let small = q(yaw: 0.5)
        XCTAssertEqual(limitFace(small, report: &report), small)
        XCTAssertEqual(report.angles, 0)
        let out = limitFace(q(yaw: 2.5), report: &report)!
        let yaw = 2 * atan2(out.q[1], out.q[3])
        XCTAssertEqual(yaw, HeadRange.yaw * .pi / 180, accuracy: 1e-6)
        XCTAssertEqual(out.jaw, 0.3)
        XCTAssertEqual(report.angles, 1)
    }

    func testGateRejectsJumpAndResyncs() {
        let gate = MeasurementGate()
        var report = LimitReport()
        var vis = [Double](repeating: 1, count: PoseIndex.count)
        var P = Self.standing()
        gate.step(&P, &vis, time: 0, report: &report)
        // Hand springt in 33 ms um 60 cm: verworfen
        var Q = Self.standing()
        Q[BodyJoint.lWr] = Q[BodyJoint.lWr]! + Vec3(0.6, 0, 0)
        gate.step(&Q, &vis, time: 0.033, report: &report)
        XCTAssertNil(Q[BodyJoint.lWr])
        XCTAssertEqual(vis[BodyJoint.lWr], 0)
        XCTAssertEqual(report.jumps, 1)
        // Dieselbe Stelle nach 0.1 s: 8 m/s * 0.1 s + 0.08 > 0.6, also echt
        var S = Self.standing()
        S[BodyJoint.lWr] = S[BodyJoint.lWr]! + Vec3(0.6, 0, 0)
        gate.step(&S, &vis, time: 0.1, report: &report)
        XCTAssertNotNil(S[BodyJoint.lWr])
    }

    func testGateSwapsLegsBack() {
        let gate = MeasurementGate()
        var report = LimitReport()
        var vis = [Double](repeating: 1, count: PoseIndex.count)
        var P = Self.standing()
        // Beine leicht gegraetscht, damit links und rechts weit auseinander liegen
        for i in [25, 27, 29, 31] { P[i] = P[i]! + Vec3(0.15, 0, 0) }
        for i in [26, 28, 30, 32] { P[i] = P[i]! - Vec3(0.15, 0, 0) }
        var first = P
        gate.step(&first, &vis, time: 0, report: &report)
        var swapped = P
        for (l, r) in MeasurementGate.legPairs { swapped.swapAt(l, r) }
        gate.step(&swapped, &vis, time: 0.033, report: &report)
        XCTAssertEqual(report.swaps, 1)
        XCTAssertEqual(swapped[BodyJoint.lKn]!.x, P[BodyJoint.lKn]!.x, accuracy: 1e-9)
        XCTAssertEqual(report.jumps, 0)
    }

    /// Auf dem Testvideo (MediaPipe): die Regeln greifen bei normaler Bewegung selten ein.
    func testRulesOnVideo() throws {
        guard FileManager.default.fileExists(atPath: MediaPipeTests.model.path) else {
            throw XCTSkip("MediaPipe-Modell fehlt")
        }
        let frames = try DetectionTests.frames(video: "aufnahme_a.mp4", start: 15, count: 90)
        let detector = CameraPoseDetector(label: "mp", options: .init(landmarkerModel: MediaPipeTests.model))
        let tracker = LiveTracker()
        var total = LimitReport(), seen = 0
        for (i, jpeg) in frames.enumerated() {
            let stamp = Double(i) / 30
            let f = detector.detectNow(jpeg: jpeg, stamp: stamp, wantHands: false, wantFace: false)
            let out = tracker.stepA(f, now: stamp, settings: TrackSettings())
            guard out.personSeen else { continue }
            seen += 1
            total.lengths += out.limits.lengths
            total.angles += out.limits.angles
            total.jumps += out.limits.jumps
            total.swaps += out.limits.swaps
        }
        print("Regeln auf dem Video (\(seen) Bilder): Laengen \(total.lengths), Winkel \(total.angles), "
            + "Spruenge \(total.jumps), Seiten getauscht \(total.swaps)")
        XCTAssertGreaterThan(seen, 80)
        XCTAssertLessThan(total.jumps, seen * 33 / 10) // weniger als 10 % der Gelenke pro Bild
        XCTAssertLessThan(total.angles, seen / 2)
        XCTAssertLessThanOrEqual(total.swaps, 2)
    }
}
