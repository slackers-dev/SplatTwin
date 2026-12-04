import XCTest
@testable import SplattwinKit

/// Regeln fuer die Haende (HandRules): Seite der Handflaeche, Tiefe aus der Laenge, Gelenkgrenzen,
/// ganze Hand nicht in Rumpf und Kopf, Haende nicht ineinander.
final class HandRulesTests: XCTestCase {
    /// Offene rechte Hand in 2D (z = 0), Handflaeche zur Kamera, Finger nach oben. Rechte Hand der Person:
    /// Daumen und Zeigefinger aussen, im Bild links (-x).
    static func openRight() -> [Vec3] {
        [
            Vec3(0, 0, 0),
            Vec3(-0.025, 0.02, 0), Vec3(-0.04, 0.04, 0), Vec3(-0.05, 0.06, 0), Vec3(-0.055, 0.08, 0),
            Vec3(-0.02, 0.08, 0), Vec3(-0.022, 0.12, 0), Vec3(-0.023, 0.145, 0), Vec3(-0.024, 0.165, 0),
            Vec3(0, 0.085, 0), Vec3(0, 0.13, 0), Vec3(0, 0.158, 0), Vec3(0, 0.18, 0),
            Vec3(0.018, 0.08, 0), Vec3(0.02, 0.122, 0), Vec3(0.021, 0.148, 0), Vec3(0.022, 0.168, 0),
            Vec3(0.035, 0.07, 0), Vec3(0.04, 0.1, 0), Vec3(0.043, 0.12, 0), Vec3(0.045, 0.135, 0),
        ]
    }

    static func mirrored(_ H: [Vec3]) -> [Vec3] { H.map { Vec3(-$0.x, $0.y, $0.z) } }

    /// Wie openRight, aber nicht ganz flach: dann rechnen die Regeln keine Tiefe, nur Grenzen.
    static func open3D() -> [Vec3] {
        var H = openRight()
        H[0].z = 0.001
        return H
    }

    /** Dieselbe Hand ein paar Bilder lang (Hysterese), Ergebnis des letzten; report nur vom letzten. */
    private func warm(_ H: [Vec3], side: HandSide = .right, report: inout LimitReport) throws -> [Vec3] {
        let rules = HandRules()
        var ignore = LimitReport()
        for _ in 0..<5 { _ = rules.fingers(H, side: side, report: &ignore) }
        return try XCTUnwrap(rules.fingers(H, side: side, report: &report))
    }

    /** apply nach ein paar gleichen Bildern (Hysterese der Finger); report nur vom letzten. */
    private func applyWarm(body: inout [Vec3?]?, hands: inout HandPair<[Vec3]>, report: inout LimitReport) {
        let rules = HandRules()
        for _ in 0..<3 {
            var b = body, h = hands, ignore = LimitReport()
            rules.apply(body: &b, hands: &h, report: &ignore)
        }
        rules.apply(body: &body, hands: &hands, report: &report)
    }

    func testEdgeOnHandBecomesNeutral() {
        let rules = HandRules()
        var report = LimitReport()
        // Finger erst nach 3 sicheren Bildern
        for k in 0..<5 { XCTAssertEqual(rules.fingers(Self.openRight(), side: .right, report: &report) == nil, k < 2) }
        // Hand seitlich zur Kamera: alle Punkte fast auf einer Linie
        let edge = Self.openRight().map { Vec3($0.x * 0.02, $0.y, 0) }
        // Erst nach 5 unsicheren Bildern neutral (nil), danach erst nach 3 sicheren wieder Finger
        for k in 0..<5 { XCTAssertEqual(rules.fingers(edge, side: .right, report: &report) == nil, k == 4) }
        for k in 0..<3 { XCTAssertEqual(rules.fingers(Self.openRight(), side: .right, report: &report) != nil, k == 2) }
    }

    func testPalmSide() throws {
        XCTAssertGreaterThan(try XCTUnwrap(palmSide(Self.openRight(), side: .right)).z, 0.9)
        XCTAssertGreaterThan(try XCTUnwrap(palmSide(Self.mirrored(Self.openRight()), side: .left)).z, 0.9)
        // Rechte Hand mit dem Handruecken zur Kamera: Daumen im Bild rechts
        XCTAssertLessThan(try XCTUnwrap(palmSide(Self.mirrored(Self.openRight()), side: .right)).z, -0.9)
    }

    func testShortFingerCurlsTowardPalm() throws {
        let rules = HandRules()
        var report = LimitReport()
        for _ in 0..<10 { _ = rules.fingers(Self.openRight(), side: .right, report: &report) }
        // Zeigefinger im Bild halb so lang: er beugt sich zur Kamera (Handflaeche zur Kamera)
        var H = Self.openRight()
        for i in 6...8 { H[i] = H[5] + (H[i] - H[5]) * 0.5 }
        let out = try XCTUnwrap(rules.fingers(H, side: .right, report: &report))
        XCTAssertGreaterThan(out[8].z, 0.02)
        XCTAssertEqual((out[6] - out[5]).norm, (Self.openRight()[6] - Self.openRight()[5]).norm, accuracy: 0.002)
        // Die anderen Finger bleiben in der Ebene
        XCTAssertEqual(out[12].z, 0, accuracy: 1e-9)
    }

    func testPalmAwayCurlsAwayFromCamera() throws {
        let rules = HandRules()
        var report = LimitReport()
        let back = Self.mirrored(Self.openRight()) // rechte Hand, Handruecken zur Kamera
        for _ in 0..<10 { _ = rules.fingers(back, side: .right, report: &report) }
        var H = back
        for i in 10...12 { H[i] = H[9] + (H[i] - H[9]) * 0.4 }
        XCTAssertLessThan(try XCTUnwrap(rules.fingers(H, side: .right, report: &report))[12].z, -0.02)
    }

    func testBentBackwardIsLimited() throws {
        var H = Self.open3D()
        H[8] = H[7] + Vec3(0, 0.006, -0.019) // Endglied stark nach hinten (weg von der Handflaeche)
        let palmar = try XCTUnwrap(palmSide(H, side: .right))
        XCTAssertGreaterThan(HandCheck.violations(H, palmar: palmar, tolerance: 0), 0)
        var report = LimitReport()
        let out = try warm(H, report: &report)
        XCTAssertEqual(HandCheck.violations(out, palmar: palmar, tolerance: 1e-6), 0)
        XCTAssertGreaterThan(report.fingers, 0)
        XCTAssertEqual((out[8] - out[7]).norm, (H[8] - H[7]).norm, accuracy: 1e-9)
    }

    func testSidewaysIsLimited() throws {
        var H = Self.open3D()
        // Mittelglied des Mittelfingers 60 Grad zur Seite, Endglied haengt mit
        let len = (H[11] - H[10]).norm, tip = H[12] - H[11]
        H[11] = H[10] + Vec3(sin(60 * .pi / 180), cos(60 * .pi / 180), 0) * len
        H[12] = H[11] + tip
        let palmar = try XCTUnwrap(palmSide(H, side: .right))
        XCTAssertGreaterThan(HandCheck.violations(H, palmar: palmar, tolerance: 0), 0)
        var report = LimitReport()
        let out = try warm(H, report: &report)
        XCTAssertEqual(HandCheck.violations(out, palmar: palmar, tolerance: 1e-6), 0)
    }

    func testNormalFingersStay() throws {
        let H = Self.open3D()
        var report = LimitReport()
        let out = try warm(H, report: &report)
        XCTAssertEqual(report.fingers, 0)
        for (a, b) in zip(H, out) { XCTAssertEqual((a - b).norm, 0, accuracy: 1e-9) }
    }

    func testHandOutOfTorso() throws {
        var body: [Vec3?]? = BodyConstraintsTests.standing()
        body![BodyJoint.rWr] = Vec3(-0.08, 0.25, 0.16) // vor dem Bauch
        // Finger zeigen in den Bauch hinein (-z)
        var hands = HandPair<[Vec3]>(right: Self.open3D().map { Vec3($0.x, -0.2 * $0.y, -$0.y) })
        var before = HandCheck()
        before.count(body: body, hands: hands)
        XCTAssertEqual(before.inside, 1)
        var report = LimitReport()
        applyWarm(body: &body, hands: &hands, report: &report)
        var after = HandCheck()
        after.count(body: body, hands: hands)
        XCTAssertEqual(after.inside, 0)
        XCTAssertEqual(report.handsPushed, 1)
        XCTAssertGreaterThan(try XCTUnwrap(body![BodyJoint.rWr]).z, 0.16)
    }

    func testHandsDoNotOverlap() {
        var body: [Vec3?]? = BodyConstraintsTests.standing()
        // Zwei gleich geformte Haende hintereinander, nur 5 mm Abstand (die linke ragt in die rechte)
        body![BodyJoint.rWr] = Vec3(0, 0.3, 0.45)
        body![BodyJoint.lWr] = Vec3(0.001, 0.3, 0.455)
        var hands = HandPair<[Vec3]>(left: Self.open3D(), right: Self.open3D())
        var before = HandCheck()
        before.count(body: body, hands: hands)
        XCTAssertEqual(before.overlap, 1)
        var report = LimitReport()
        applyWarm(body: &body, hands: &hands, report: &report)
        var after = HandCheck()
        after.count(body: body, hands: hands)
        XCTAssertEqual(after.overlap, 0)
    }
}
