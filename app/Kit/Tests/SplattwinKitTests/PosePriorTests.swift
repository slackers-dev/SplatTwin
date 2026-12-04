import XCTest
@testable import SplattwinKit

/// Gelernter Posen-Prior: laesst natuerliche Posen fast in Ruhe, zieht unmenschliche zurueck und
/// ergaenzt verdeckte Glieder plausibel.
final class PosePriorTests: XCTestCase {
    private func prior() throws -> PosePrior {
        try XCTUnwrap(PosePrior.bundled, "Resources/pose-prior.json fehlt (scripts/pose-prior)")
    }

    private func angle(_ a: Vec3, _ b: Vec3) -> Double {
        acos(max(-1, min(1, a.dot(b) / (a.norm * b.norm)))) * 180 / .pi
    }

    private let allSeen = [Double](repeating: 1, count: PoseIndex.count)

    func testNaturalPoseBarelyChanges() throws {
        let P = BodyConstraintsTests.standing()
        var report = LimitReport()
        let out = try XCTUnwrap(applyPrior(P, visibility: allSeen, prior: prior(), strength: 0.5, report: &report))
        for bone in Bone.allCases {
            let (a0, b0) = bone.ends(P)!, (a1, b1) = bone.ends(out)!
            XCTAssertLessThan(angle(b0 - a0, b1 - a1), 10, "\(bone) zu stark veraendert")
        }
        XCTAssertEqual(report.prior, 0)
    }

    func testImpossibleForearmIsPulledBack() throws {
        var P = BodyConstraintsTests.standing()
        // Arm haengt, aber der Unterarm zeigt gerade nach hinten oben durch den Oberarm hindurch
        // (Ellbogen ueberstreckt um etwa 135 Grad), mit wenig Sicherheit gemessen
        let el = P[BodyJoint.lEl]!
        P[BodyJoint.lWr] = el + Vec3(0, 0.18, -0.18)
        var vis = allSeen
        vis[BodyJoint.lWr] = 0.4
        var report = LimitReport()
        let out = try XCTUnwrap(applyPrior(P, visibility: vis, prior: prior(), strength: 0.5, report: &report))
        let upper = out[BodyJoint.lEl]! - out[BodyJoint.lSh]!
        let before = angle(upper, P[BodyJoint.lWr]! - el)
        let after = angle(upper, out[BodyJoint.lWr]! - out[BodyJoint.lEl]!)
        print("Unterarm gegen Oberarm: vorher \(Int(before)) Grad, nachher \(Int(after)) Grad")
        XCTAssertLessThan(after, before - 30)
        XCTAssertGreaterThan(report.prior, 0)
    }

    func testOccludedLegFollowsTheOther() throws {
        var P = BodyConstraintsTests.standing()
        // Linker Unterschenkel unsicher und nach vorne oben verdreht, rechtes Bein steht normal
        P[BodyJoint.lAn] = P[BodyJoint.lKn]! + Vec3(0, 0.1, 0.38)
        var vis = allSeen
        vis[BodyJoint.lAn] = 0
        var report = LimitReport()
        let out = try XCTUnwrap(applyPrior(P, visibility: vis, prior: prior(), strength: 0.5, report: &report))
        let shin = out[BodyJoint.lAn]! - out[BodyJoint.lKn]!
        // Danach zeigt der Unterschenkel nach unten wie beim Stehen
        XCTAssertLessThan(shin.y, 0)
        XCTAssertLessThan(angle(shin, Vec3(0, -1, 0)), 45)
    }

    /// Ein sicher gesehener, aber unmoeglicher Unterarm: die ganze Pose wird unwahrscheinlich, der Prior greift.
    func testImpossibleButVisibleForearm() throws {
        var P = BodyConstraintsTests.standing()
        let el = P[BodyJoint.lEl]!
        P[BodyJoint.lWr] = el + Vec3(0, 0.18, -0.18)
        var report = LimitReport()
        let out = try XCTUnwrap(applyPrior(P, visibility: allSeen, prior: prior(), strength: 0.5, report: &report))
        let upper = out[BodyJoint.lEl]! - out[BodyJoint.lSh]!
        let before = angle(upper, P[BodyJoint.lWr]! - el)
        let after = angle(upper, out[BodyJoint.lWr]! - out[BodyJoint.lEl]!)
        print("Sicher gesehen: Unterarm gegen Oberarm vorher \(Int(before)) Grad, nachher \(Int(after)) Grad")
        XCTAssertLessThan(after, before - 20)
    }

    func testStrengthZeroIsOff() throws {
        var P = BodyConstraintsTests.standing()
        P[BodyJoint.lWr] = P[BodyJoint.lEl]! + Vec3(0, 0.18, -0.18)
        var report = LimitReport()
        let out = try XCTUnwrap(applyPrior(P, visibility: allSeen, prior: prior(), strength: 0, report: &report))
        XCTAssertEqual(out[BodyJoint.lWr]!, P[BodyJoint.lWr]!)
    }

    /// Auf dem Testvideo: wie stark der Prior echte Posen veraendert, und wie schnell er ist.
    func testPriorOnVideo() throws {
        guard FileManager.default.fileExists(atPath: MediaPipeTests.model.path) else { throw XCTSkip("MediaPipe-Modell fehlt") }
        let prior = try prior()
        let frames = try DetectionTests.frames(video: "aufnahme_a.mp4", start: 15, count: 90)
        let detector = CameraPoseDetector(label: "mp", options: .init(landmarkerModel: MediaPipeTests.model))
        var changes: [Double] = [], mahal: [Double] = [], times: [Double] = []
        for (i, jpeg) in frames.enumerated() {
            let f = detector.detectNow(jpeg: jpeg, stamp: Double(i) / 30, wantHands: false, wantFace: false)
            guard let world = f.world else { continue }
            let P: [Vec3?] = world.map { Landmarks.camToThree($0.vec) }
            let vis = world.map(\.visibility)
            var report = LimitReport()
            let t0 = CFAbsoluteTimeGetCurrent()
            let out = try XCTUnwrap(applyPrior(P, visibility: vis, prior: prior, strength: 0.5, report: &report))
            times.append(CFAbsoluteTimeGetCurrent() - t0)
            for bone in Bone.allCases {
                if let (a0, b0) = bone.ends(P), let (a1, b1) = bone.ends(out) { changes.append(angle(b0 - a0, b1 - a1)) }
            }
            if let R = torsoBasis(P) {
                var z: [Double] = []
                for bone in Bone.allCases {
                    let (a, b) = bone.ends(P)!
                    let d = R.mulT(b - a)
                    z += [d.x / d.norm, d.y / d.norm, d.z / d.norm]
                }
                if let r = prior.select(z, known: [Bool](repeating: true, count: 27)) { mahal.append(r.mahalanobis) }
            }
        }
        let sorted = changes.sorted()
        func pct(_ p: Double) -> Double { sorted[min(sorted.count - 1, Int(Double(sorted.count) * p))] }
        print(String(format: "Prior auf dem Video: Drehung der Knochen Median %.1f, 90%% %.1f, max %.1f Grad; "
            + "Mahalanobis Median %.0f; %.2f ms pro Bild", pct(0.5), pct(0.9), sorted.last ?? 0,
            VecMath.median(mahal), times.reduce(0, +) / Double(times.count) * 1000))
        XCTAssertLessThan(pct(0.5), 5)
        // Release etwa 0.1 ms, Debug (ohne Optimierung) etwa 20 ms
        #if DEBUG
        XCTAssertLessThan(times.reduce(0, +) / Double(times.count), 0.05)
        #else
        XCTAssertLessThan(times.reduce(0, +) / Double(times.count), 0.002)
        #endif
    }
}
