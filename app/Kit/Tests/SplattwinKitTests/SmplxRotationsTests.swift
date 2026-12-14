import Foundation
import simd
import XCTest
@testable import SplattwinKit

/// Gelenkwinkel von SMPL-X aus GVHMR fuer die Buehne (Entscheidung 0020).
final class SmplxRotationsTests: XCTestCase {
    /** Gleiche Drehung, auch mit umgekehrtem Vorzeichen */
    private func assertSameRotation(_ a: SIMD4<Double>, _ b: [Double], _ message: String) {
        let dot = abs(a.x * b[0] + a.y * b[1] + a.z * b[2] + a.w * b[3])
        XCTAssertEqual(dot, 1, accuracy: 1e-4, message)
    }

    func testPersonFacingCameraIsRestPose() throws {
        // Aufrecht mit Blick zur Kamera: in Kameraachsen 180 Grad um x, in Avatar-Achsen keine Drehung
        let rot = try XCTUnwrap(SmplxRotations.world(globalOrient: [Double.pi, 0, 0], bodyPose: Array(repeating: 0, count: 63)))
        XCTAssertEqual(rot.count, 22)
        for (j, q) in rot.enumerated() { assertSameRotation(q, [0, 0, 0, 1], "Gelenk \(j)") }
        XCTAssertTrue(rot.allSatisfy { $0.w >= 0 })
    }

    func testMatchesScipyOnRealGvhmrFrame() throws {
        // Bild 300 aus data/gvhmr/beni/posen_d10.npz (incam), erwartet: scipy, Vorwaertskinematik, diag(1, -1, -1) * R
        let go = [-0.05563, 0.06300, 3.12094]
        let body = [
            -0.00830, 0.05949, 0.05236, -0.09128, -0.07942, -0.09747, 0.14041, 0.01554, 0.00636, 0.01110, -0.15070,
            -0.02179, 0.23367, -0.02157, 0.00538, -0.07581, -0.00876, 0.01274, -0.18436, 0.11522, 0.01198, -0.10335,
            -0.28113, 0.01520, 0.06669, -0.00582, 0.00970, -0.00464, -0.01620, 0.02833, -0.01021, 0.00500, 0.04356,
            0.01325, 0.12335, -0.02132, -0.06712, 0.03961, -0.20611, -0.03739, -0.02569, 0.18620, -0.08519, 0.19090,
            0.01278, -0.01471, -0.11048, -0.53853, 0.05591, 0.01832, 0.52133, -0.07223, -0.45005, 0.04985, -0.11161,
            0.52743, -0.07951, -0.05912, -0.12485, -0.09733, -0.08209, 0.09996, 0.18521,
        ]
        let rot = try XCTUnwrap(SmplxRotations.world(globalOrient: go, bodyPose: body))
        let expected: [Int: [Double]] = [
            0: [-0.00976, 0.99959, -0.02018, -0.01782],
            7: [0.00934, 0.99712, 0.06947, -0.02907],
            15: [0.01631, 0.98354, -0.05010, -0.17286],
            18: [-0.33250, 0.91885, 0.09023, 0.19238],
            20: [-0.37603, 0.88475, 0.12842, 0.24355],
        ]
        for (j, q) in expected { assertSameRotation(rot[j], q, "Gelenk \(j)") }
    }

    func testRejectsWrongInput() {
        XCTAssertNil(SmplxRotations.world(globalOrient: [0, 0], bodyPose: Array(repeating: 0, count: 63)))
        XCTAssertNil(SmplxRotations.world(globalOrient: [0, 0, 0], bodyPose: Array(repeating: 0, count: 60)))
        XCTAssertNil(SmplxRotations.world(globalOrient: [.nan, 0, 0], bodyPose: Array(repeating: 0, count: 63)))
    }

    func testServerReplyCarriesAngles() throws {
        let pts = Array(repeating: "[0, 0, 0]", count: 17).joined(separator: ",")
        let zeros = Array(repeating: "0", count: 63).joined(separator: ",")
        let text = #"{"type": "pose", "t": 5, "ms": 20, "pts": [\#(pts)], "smplx": {"global_orient": [3.14159265, 0, 0], "body_pose": [\#(zeros)], "betas": [], "transl": [0, 0, 2]}}"#
        guard case let .pose(pose) = try XCTUnwrap(GvhmrClient.parse(text)) else { return XCTFail("keine Pose") }
        let rot = try XCTUnwrap(pose.rot)
        XCTAssertEqual(rot.count, 22)
        assertSameRotation(rot[18], [0, 0, 0, 1], "Ellbogen")
        // Ohne smplx (aeltere Server): keine Winkel, Punkte wie bisher
        let old = #"{"type": "pose", "t": 5, "pts": [\#(pts)]}"#
        guard case let .pose(p2) = try XCTUnwrap(GvhmrClient.parse(old)) else { return XCTFail("keine Pose") }
        XCTAssertNil(p2.rot)
    }

    func testLiveFrameCarriesAnglesBehindFace() throws {
        var rot = Array(repeating: SIMD4<Double>(0, 0, 0, 1), count: 22)
        rot[18] = SIMD4(0.5, 0.5, 0.5, 0.5)
        let face = FacePose(q: [0, 0, 0, 1], jaw: 0.5)
        let frame = LiveFrameInput(t: 7, pts: [SIMD3(0, 0.5, 0)], face: face, rot: rot)
        let bytes = LiveProtocol.encode(frame)
        XCTAssertEqual(bytes.count, 16 + 6 + 9 + 176)
        XCTAssertEqual(bytes[1] & 32, 32)
        let back = try LiveProtocol.decode(bytes)
        XCTAssertEqual(back.face?.jaw ?? 0, 0.5, accuracy: 1 / 255)
        let q = try XCTUnwrap(back.rot?[18])
        for k in 0..<4 { XCTAssertEqual(q[k], 0.5, accuracy: 1e-4) }
        XCTAssertEqual(LiveProtocol.encode(back), bytes)
        // Unvollstaendig: weggelassen
        XCTAssertEqual(LiveProtocol.encode(LiveFrameInput(t: 7, rot: Array(rot.prefix(21)))).count, 16)
        // Gleich wie web/src/live/protocol.ts (Test dort: 16 + 6 + 9 + 176 Bytes)
        XCTAssertThrowsError(try LiveProtocol.decode(bytes.dropLast()))
    }

    // MARK: Fingerwinkel aus MANO (Entscheidung 0021)

    private static let flip = [1.0, 0, 0, 0, -1, 0, 0, 0, -1] // 180 Grad um x: Hand zur Kamera
    private static let eye = [1.0, 0, 0, 0, 1, 0, 0, 0, 1]

    func testManoFlatHandFacingCameraIsRest() throws {
        // Ohne Ausrichtung MANO -> SMPL-X (3.6 Grad), damit die Erwartungen einfach bleiben
        let rest = ManoRotations.restRight
        ManoRotations.restRight = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)
        defer { ManoRotations.restRight = rest }
        let q = try XCTUnwrap(ManoRotations.world(globalOrient: Self.flip, handPose: Array((0..<15).map { _ in Self.eye }.joined()), left: false))
        XCTAssertEqual(q.count, 16)
        for (j, r) in q.enumerated() { assertSameRotation(r, [0, 0, 0, 1], "Gelenk \(j)") }
    }

    func testManoChainsFingerJoints() throws {
        // Ohne Ausrichtung MANO -> SMPL-X (3.6 Grad), damit die Erwartungen einfach bleiben
        let rest = ManoRotations.restRight
        ManoRotations.restRight = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)
        defer { ManoRotations.restRight = rest }
        // Zeigefinger: Grundgelenk 90 Grad um z, Mittelgelenk noch einmal 90 Grad: Spitze 180 Grad
        let rz: [Double] = [0, -1, 0, 1, 0, 0, 0, 0, 1]
        var pose = Array(repeating: Self.eye, count: 15)
        pose[0] = rz
        pose[1] = rz
        let q = try XCTUnwrap(ManoRotations.world(globalOrient: Self.flip, handPose: Array(pose.joined()), left: false))
        let s = 0.5.squareRoot()
        assertSameRotation(q[1], [0, 0, s, s], "Grundglied")
        assertSameRotation(q[2], [0, 0, 1, 0], "Mittelglied")
        assertSameRotation(q[3], [0, 0, 1, 0], "Endglied folgt")
        assertSameRotation(q[4], [0, 0, 0, 1], "Mittelfinger unberuehrt")
        // Linke Hand: die Winkel kommen schon gespiegelt (wilor_video.py), gespiegelt wird nur die Ruhehaltung
        let l = try XCTUnwrap(ManoRotations.world(globalOrient: Self.flip, handPose: Array(pose.joined()), left: true))
        for j in 0..<16 { assertSameRotation(l[j], [q[j].x, q[j].y, q[j].z, q[j].w], "links \(j)") }
        XCTAssertNil(ManoRotations.world(globalOrient: Self.eye, handPose: [], left: false))
    }

    func testLiveFrameCarriesFingerAngles() throws {
        let id = SIMD4<Double>(0, 0, 0, 1)
        var right = Array(repeating: id, count: 16)
        right[5] = SIMD4(0.6, 0, 0, 0.8)
        let frame = LiveFrameInput(t: 7, pts: [SIMD3(0, 0.5, 0)], rot: Array(repeating: id, count: 22),
                                   handRot: LiveHandRot(left: nil, right: right))
        let bytes = LiveProtocol.encode(frame)
        XCTAssertEqual(bytes.count, 16 + 6 + 176 + 128) // wie web/src/live/protocol.test.ts
        XCTAssertEqual(bytes[1] & 192, 128)
        let back = try LiveProtocol.decode(bytes)
        XCTAssertNil(back.handRot?.left)
        let q = try XCTUnwrap(back.handRot?.right?[5])
        XCTAssertEqual(q.x, 0.6, accuracy: 1e-4)
        XCTAssertEqual(LiveProtocol.encode(back), bytes)
    }
}

