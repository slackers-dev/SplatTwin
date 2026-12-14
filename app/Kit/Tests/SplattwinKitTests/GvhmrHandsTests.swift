import Foundation
import XCTest
@testable import SplattwinKit

// Hand-Ausschnitte fuer WiLoR im GVHMR-Strom (Entscheidung 0021, contracts/gvhmr-stream).
final class GvhmrHandsTests: XCTestCase {
    /** 33 Bildpunkte, nur Arme gesetzt: linke Hand der Person bei x 0.7, rechte bei 0.3 (Bild 1000 x 1000) */
    private func pose(handVisibility: Double = 0.9) -> [Landmark] {
        var p = [Landmark](repeating: Landmark(x: 0.5, y: 0.5, z: 0, visibility: 0.9), count: 33)
        for (o, x) in [(0, 0.7), (1, 0.3)] {
            p[13 + o] = Landmark(x: x, y: 0.3, z: 0, visibility: 0.9) // Ellbogen
            p[15 + o] = Landmark(x: x, y: 0.5, z: 0, visibility: handVisibility) // Handgelenk
            p[17 + o] = Landmark(x: x - 0.02, y: 0.56, z: 0, visibility: handVisibility) // kleiner Finger
            p[19 + o] = Landmark(x: x + 0.02, y: 0.56, z: 0, visibility: handVisibility) // Zeigefinger
        }
        return p
    }

    func testHandBoxesFromArmPoints() {
        let boxes = GvhmrClient.handBoxes(pose(), width: 1000, height: 1000)
        XCTAssertEqual(boxes.map(\.right), [false, true])
        let left = boxes[0].box
        XCTAssertEqual(left[0], 700, accuracy: 1e-9)
        XCTAssertEqual(left[1], 560, accuracy: 1e-9)
        // Unterarm 200 px, Hand 60 px: (0.8 * 200 + 2.5 * 60) / 2
        XCTAssertEqual(left[2], 155, accuracy: 1e-9)
    }

    func testNoBoxForUncertainHands() {
        XCTAssertTrue(GvhmrClient.handBoxes(pose(handVisibility: 0.3), width: 1000, height: 1000).isEmpty)
    }

    func testRequestAppendsHandCropsAfterPerson() throws {
        let person = Data([1, 2, 3]), left = Data([4, 5]), right = Data([6, 7, 8, 9])
        let data = GvhmrClient.request(t: 5, box: [1, 2, 3], focal: nil, width: 10, height: 20, jpeg: person,
                                       hands: [(false, [7, 8, 9], left), (true, [1, 1, 1], right)])
        let n = Int(data.prefix(4).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).littleEndian })
        let header = try XCTUnwrap(JSONSerialization.jsonObject(with: data.subdata(in: 4 ..< 4 + n)) as? [String: Any])
        let hands = try XCTUnwrap(header["hands"] as? [[String: Any]])
        XCTAssertEqual(hands.map { $0["side"] as? String }, ["left", "right"])
        XCTAssertEqual(hands.map { $0["bytes"] as? Int }, [2, 4])
        XCTAssertEqual(data.suffix(from: 4 + n), person + left + right)
        // ohne Haende wie bisher: kein Feld hands
        let plain = GvhmrClient.request(t: 5, box: [1, 2, 3], focal: nil, width: 10, height: 20, jpeg: person)
        XCTAssertFalse(String(decoding: plain, as: UTF8.self).contains("hands"))
    }

    func testPoseWithManoBecomesFingerAngles() throws {
        let identity = [1.0, 0, 0, 0, 1, 0, 0, 0, 1]
        let mano: [String: Any] = ["left": NSNull(), "right": ["global_orient": identity, "hand_pose": Array(repeating: identity, count: 15).flatMap { $0 }]]
        let obj: [String: Any] = ["type": "pose", "t": 1, "pts": Array(repeating: [0, 0, 0], count: 17), "ms": 3, "mano": mano]
        let text = String(decoding: try JSONSerialization.data(withJSONObject: obj), as: UTF8.self)
        guard case let .pose(p) = GvhmrClient.parse(text) else { return XCTFail("keine Pose") }
        let hr = try XCTUnwrap(p.handRot)
        XCTAssertNil(hr.left)
        XCTAssertEqual(hr.right?.count, 16)
        // ohne mano keine Fingerwinkel
        let plain = String(decoding: try JSONSerialization.data(withJSONObject: obj.filter { $0.key != "mano" }), as: UTF8.self)
        guard case let .pose(q) = GvhmrClient.parse(plain) else { return XCTFail("keine Pose") }
        XCTAssertNil(q.handRot)
    }
}
