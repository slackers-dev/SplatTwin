import Foundation
import XCTest
@testable import SplattwinKit

// Tests fuer Tracking/Core: die Tests des Browser-Prototyps nach XCTest portiert, dazu Golden-Tests
// gegen Ergebnisse seines TypeScript-Codes (Fixtures/core-math/core-math.json). Der Prototyp und der
// Generator der Fixtures liegen im Git-Tag browser-prototyp, siehe Tests/fixtures-gen/README.md.

// MARK: - Hilfen wie testing.ts im Prototyp

/** Zufallszahlen mit festem Startwert (mulberry32), gleiche Folge wie testing.ts. */
struct Mulberry32 {
    private var a: UInt32
    init(seed: UInt32 = 1) { a = seed }
    mutating func next() -> Double {
        a = a &+ 0x6d2b_79f5
        var t = (a ^ (a >> 15)) &* (1 | a)
        t = (t &+ ((t ^ (t >> 7)) &* (61 | t))) ^ t
        return Double(t ^ (t >> 14)) / 4_294_967_296
    }
}

enum CoreTesting {
    /** Drehung um die y-Achse */
    static func yaw(_ deg: Double) -> Mat3 {
        let a = (deg * Double.pi) / 180
        return Mat3([cos(a), 0, sin(a), 0, 1, 0, -sin(a), 0, cos(a)])
    }

    static func project(_ p: Vec3) -> Vec2 { Vec2(p.x / p.z, p.y / p.z) }

    static func toB(_ p: Vec3, _ R: Mat3, _ T: Vec3) -> Vec3 { R.mul(p) + T }

    /** Grobes Skelett: 33 Gelenke relativ zur Huefte, Achsen von MediaPipe (y unten), Meter. */
    static func skeleton() -> [Vec3] {
        var pts = (0..<33).map { i -> Vec3 in
            let d = Double(i)
            return Vec3(0.02 * sin(d), -0.5 + 0.01 * d, 0.03 * cos(d))
        }
        pts[0] = Vec3(0, -0.65, -0.08)
        pts[7] = Vec3(0.07, -0.66, 0); pts[8] = Vec3(-0.07, -0.66, 0)
        pts[11] = Vec3(0.19, -0.45, 0); pts[12] = Vec3(-0.19, -0.45, 0)
        pts[13] = Vec3(0.3, -0.22, 0.02); pts[14] = Vec3(-0.3, -0.22, -0.02)
        pts[15] = Vec3(0.36, 0.02, -0.05); pts[16] = Vec3(-0.36, 0.02, 0.05)
        pts[23] = Vec3(0.1, 0, 0); pts[24] = Vec3(-0.1, 0, 0)
        pts[25] = Vec3(0.11, 0.42, 0.03); pts[26] = Vec3(-0.11, 0.42, -0.03)
        pts[27] = Vec3(0.12, 0.82, 0); pts[28] = Vec3(-0.12, 0.82, 0)
        return pts
    }

    static func landmark(_ p: Vec3, _ visibility: Double = 1) -> Landmark {
        Landmark(x: p.x, y: p.y, z: p.z, visibility: visibility)
    }
}

private func hyp(_ v: Vec3) -> Double { v.norm }

// MARK: - Portierte Unit-Tests

final class CoreMathTests: XCTestCase {
    typealias CT = CoreTesting

    // linalg.test.ts
    func testLinalgInverseTimesMatrixIsIdentity() throws {
        let M: LinAlg.Matrix = [[4, 1, 0], [1, 3, 1], [0, 1, 2]]
        let I = LinAlg.mul(try XCTUnwrap(LinAlg.inverse(M)), M)
        for i in 0..<3 { for j in 0..<3 { XCTAssertEqual(I[i][j], i == j ? 1 : 0, accuracy: 1e-12) } }
    }

    func testLinalgSolve() throws {
        let M: LinAlg.Matrix = [[4, 1, 0], [1, 3, 1], [0, 1, 2]]
        let x = try XCTUnwrap(LinAlg.solve(M, [1, 2, 3]))
        let b = LinAlg.mul(M, x.map { [$0] })
        for i in 0..<3 { XCTAssertEqual(b[i][0], [1, 2, 3][i], accuracy: 1e-12) }
    }

    func testLinalgSingular() {
        XCTAssertNil(LinAlg.inverse([[1, 2], [2, 4]]))
        XCTAssertNil(LinAlg.solve([[1, 2], [2, 4]], [1, 1]))
    }

    // kalman.test.ts
    func testKalmanNilUntilMeasured() {
        XCTAssertNil(KalmanPoint().step(nil, dt: 1 / 30, sigmaA: 8, sigmaZ: 0.02))
    }

    func testKalmanFollowsConstantVelocity() throws {
        let f = KalmanPoint()
        var p: Vec3?
        for k in 0...90 { p = f.step(Vec3(Double(k) / 30, 1, 0), dt: 1 / 30, sigmaA: 8, sigmaZ: 0.02) }
        XCTAssertEqual(try XCTUnwrap(p).x, 3, accuracy: 0.005)
        XCTAssertEqual(f.v.x, 1, accuracy: 0.05)
    }

    func testKalmanSmoothsNoise() {
        let f = KalmanPoint()
        var worst = 0.0
        for k in 0..<200 {
            let noise = k % 2 == 1 ? 0.02 : -0.02
            let p = f.step(Vec3(0, noise, 0), dt: 1 / 30, sigmaA: 1, sigmaZ: 0.02)
            if k > 50 { worst = max(worst, abs(p?.y ?? 1)) }
        }
        XCTAssertLessThan(worst, 0.01)
    }

    func testKalmanPredictsAndSlowsDown() throws {
        let f = KalmanPoint()
        for k in 0...30 { f.step(Vec3(Double(k) / 30, 0, 0), dt: 1 / 30, sigmaA: 8, sigmaZ: 0.02) }
        let before = f.v.x
        let p = try XCTUnwrap(f.step(nil, dt: 1 / 30, sigmaA: 8, sigmaZ: 0.02))
        XCTAssertGreaterThan(p.x, 1)
        XCTAssertEqual(f.v.x, before * 0.85, accuracy: 5e-6)
    }

    func testKalmanRestartsAfterReset() {
        let f = KalmanPoint()
        f.step(Vec3(1, 1, 1), dt: 1 / 30, sigmaA: 8, sigmaZ: 0.02)
        f.reset()
        XCTAssertEqual(f.step(Vec3(5, 5, 5), dt: 1 / 30, sigmaA: 8, sigmaZ: 0.02), Vec3(5, 5, 5))
    }

    // one-euro.test.ts
    private func spread(_ xs: ArraySlice<Double>) -> Double {
        let m = xs.reduce(0, +) / Double(xs.count)
        return (xs.reduce(0) { $0 + ($1 - m) * ($1 - m) } / Double(xs.count)).squareRoot()
    }

    func testOneEuroRemovesJitter() throws {
        var rnd = Mulberry32(seed: 2)
        let f = OneEuroPoint()
        let params = try XCTUnwrap(OneEuroParams.smoothing(0.6))
        var raw: [Double] = [], out: [Double] = []
        for _ in 0..<300 {
            let x = (rnd.next() - 0.5) * 0.04
            raw.append(x)
            out.append(try XCTUnwrap(f.step(Vec3(x, 0, 0), dt: 1 / 30, params: params)).x)
        }
        XCTAssertLessThan(spread(out[50...]), spread(raw[...]) / 3)
    }

    func testOneEuroFollowsFastMotion() throws {
        let f = OneEuroPoint()
        let params = try XCTUnwrap(OneEuroParams.smoothing(0.6))
        var p: Vec3?
        for k in 0...30 { p = f.step(Vec3(2 * Double(k) / 30, 0, 0), dt: 1 / 30, params: params) }
        XCTAssertLessThan(2 - (try XCTUnwrap(p)).x, 0.15)
    }

    func testOneEuroStrongerIsCalmer() throws {
        let a = try XCTUnwrap(OneEuroParams.smoothing(0.2)), b = try XCTUnwrap(OneEuroParams.smoothing(0.9))
        XCTAssertLessThan(b.minCutoff, a.minCutoff)
        XCTAssertNil(OneEuroParams.smoothing(0))
    }

    func testOneEuroGroupPassesGaps() throws {
        let g = OneEuroGroup(count: 2)
        let params = OneEuroParams.smoothing(0.5)
        g.step([Vec3(0, 0, 0), Vec3(1, 1, 1)], dt: 1 / 30, params: params)
        let out = try XCTUnwrap(g.step([Vec3(0.01, 0, 0), nil], dt: 1 / 30, params: params))
        XCTAssertNil(out[1])
        let x = try XCTUnwrap(out[0]).x
        XCTAssertGreaterThan(x, 0)
        XCTAssertLessThan(x, 0.01)
    }

    // stereo.test.ts
    private let sR = CT.yaw(-35)
    private let sT = Vec3(1.1, 0.05, 0.3)

    func testStereoTriangulatesExactly() throws {
        let X = Vec3(0.2, -0.3, 2.5)
        let got = try XCTUnwrap(Stereo.triangulate(CT.project(X), CT.project(CT.toB(X, sR, sT)), R: sR, T: sT))
        for i in 0..<3 { XCTAssertEqual(got[i], X[i], accuracy: 1e-9) }
    }

    func testStereoNilBehindCamera() {
        let X = Vec3(0.2, -0.3, -2.5)
        XCTAssertNil(Stereo.triangulate(CT.project(X), CT.project(CT.toB(X, sR, sT)), R: sR, T: sT))
    }

    func testStereoUndistort() {
        let dist = [0.1, -0.2, 0.001, -0.002, 0.05]
        let x = 0.3, y = -0.2
        let r2 = x * x + y * y
        let radial = 1 + dist[0] * r2 + dist[1] * r2 * r2 + dist[4] * pow(r2, 3)
        let xd = x * radial + 2 * dist[2] * x * y + dist[3] * (r2 + 2 * x * x)
        let yd = y * radial + dist[2] * (r2 + 2 * y * y) + 2 * dist[3] * x * y
        let u = Stereo.undistort(xd, yd, dist)
        XCTAssertEqual(u.x, x, accuracy: 1e-8)
        XCTAssertEqual(u.y, y, accuracy: 1e-8)
    }

    func testStereoRodriguesIsRotation() {
        let Q = Stereo.rodrigues(Vec3(0.3, -0.2, 0.5))
        let QtQ = Q.transposed.mul(Q)
        for i in 0..<9 { XCTAssertEqual(QtQ[i], Mat3.identity[i], accuracy: 1e-12) }
    }

    func testStereoHornFindsRotation() {
        let a = CT.skeleton()
        let got = Stereo.hornRotation(a, a.map { sR.mul($0) })
        for i in 0..<9 { XCTAssertEqual(got[i], sR[i], accuracy: 1e-6) }
    }

    func testStereoCalibratesFromJoints() throws {
        var rnd = Mulberry32(seed: 3)
        let body = CT.skeleton()
        var frames: [CalibrationFrame] = []
        for _ in 0..<40 {
            let hip = Vec3((rnd.next() - 0.5) * 1.2, (rnd.next() - 0.5) * 0.3, 3 + rnd.next() * 1.5)
            let turn = CT.yaw((rnd.next() - 0.5) * 60)
            let WA = Measure.calibJoints.map { turn.mul(body[$0]) }
            let XA = WA.map { hip + $0 }
            frames.append(CalibrationFrame(nA: XA.map(CT.project), nB: XA.map { CT.project(CT.toB($0, sR, sT)) },
                                           WA: WA, WB: WA.map { sR.mul($0) }))
        }
        let c = try Stereo.calibrate(frames)
        for i in 0..<9 { XCTAssertEqual(c.R[i], sR[i], accuracy: 5e-4) }
        XCTAssertEqual(c.baseline, sT.norm, accuracy: 5e-3)
        XCTAssertLessThan((c.T - sT).norm, 0.02)
        XCTAssertLessThan(c.rms, 1e-4)
    }

    func testStereoRejectsTooFewFrames() {
        XCTAssertThrowsError(try Stereo.calibrate([])) { error in
            XCTAssertEqual(error as? StereoCalibrationError, .tooFewFrames)
            XCTAssertTrue(error.localizedDescription.hasPrefix("Zu wenige"))
        }
    }

    // measure.test.ts
    private let aspect = 16.0 / 9
    private let focal = 1.2
    private var cam: CameraModel { .pinhole(aspect: aspect, focal: focal) }

    private func toImage(_ p: Vec3) -> Landmark {
        let n = CT.project(p)
        return CT.landmark(Vec3((n.x * focal) / aspect + 0.5, n.y * focal + 0.5, 0))
    }

    func testMeasureDistanceFromPinhole() throws {
        let body = CT.skeleton()
        let world = body.map { CT.landmark($0) }
        let hip = Vec3(0.4, 0, 3.2)
        let img = body.map { toImage(hip + $0) }
        let root = try XCTUnwrap(Measure.estimateRoot(img, world, cam: cam))
        XCTAssertEqual(-root.z, 3.2, accuracy: 0.05)
        XCTAssertEqual(root.x, 0.4, accuracy: 0.05)
    }

    private func height(_ hip: Vec3, _ pose: [Vec3]? = nil, crop: Double = 1.01) -> Double {
        let pose = pose ?? CT.skeleton()
        let img = pose.map { toImage(hip + $0) }.map { l -> Landmark in
            var l = l
            if l.y > crop { l.y = 2 }
            return l
        }
        return Measure.estimateRoot(img, pose.map { CT.landmark($0) }, cam: cam)!.y
    }

    func testMeasureSquatLowersHip() {
        let stand = height(Vec3(0.1, 0.2, 3))
        let squat = height(Vec3(0.1, 0.6, 3))
        XCTAssertEqual(stand - squat, 0.4, accuracy: 0.005)
    }

    func testMeasureBowKeepsHeight() {
        let bow = CT.skeleton().map { p in p.y < -0.2 ? Vec3(p.x, p.y * 0.6, p.z - 0.3) : p }
        XCTAssertLessThan(abs(height(Vec3(0, 0.2, 3), bow) - height(Vec3(0, 0.2, 3))), 0.015)
    }

    func testMeasureHeightWithoutHips() {
        let stand = height(Vec3(0, 0.6, 2), crop: 0.8)
        let squat = height(Vec3(0, 0.9, 2), crop: 0.8)
        XCTAssertEqual(stand - squat, 0.3, accuracy: 0.005)
    }

    func testMeasureIgnoresJointsOutsideImage() {
        let body = CT.skeleton()
        let world = body.map { CT.landmark($0) }
        let img = body.map { _ in CT.landmark(Vec3(1.5, 0.5, 0)) }
        XCTAssertFalse(Measure.okJoint(world, img, LM.lWr))
        XCTAssertTrue(Measure.measureMono(world, img, cam: cam).pts.allSatisfy { $0 == nil })
    }

    func testMeasureStereoTriangulates() throws {
        let body = CT.skeleton()
        let world = body.map { CT.landmark($0) }
        let R = CT.yaw(-30)
        let T = Vec3(1, 0, 0.2)
        let hip = Vec3(0.2, 0.1, 3)
        let XA = body.map { hip + $0 }
        let imgA = XA.map(toImage)
        let imgB = XA.map { toImage(CT.toB($0, R, T)) }
        let worldB = body.map { CT.landmark(R.mul($0)) }
        let m = try XCTUnwrap(Measure.measureStereo(world, imgA, worldB, imgB, pose: StereoPose(R: R, T: T), camA: cam, camB: cam))
        XCTAssertGreaterThan(m.nTri, 20)
        let root = try XCTUnwrap(m.root)
        XCTAssertEqual(root.x, 0.2, accuracy: 5e-7)
        XCTAssertEqual(-root.z, 3, accuracy: 5e-7)
        XCTAssertEqual(try XCTUnwrap(m.pts[LM.nose]).y, 0.65, accuracy: 5e-7)
    }

    // ekf.test.ts
    private let eR = CT.yaw(-30)
    private let eT = Vec3(1, 0, 0.2)
    private let eParams = EKFParams(sigmaA: 2, sigmaZ: 0.01)
    private func pos(_ t: Double) -> Vec3 { Vec3(0.3 * sin(t / 800), -0.2, 3 + 0.2 * cos(t / 800)) }
    private func obs(_ n: Vec2) -> [JointObservation?] { [JointObservation(n: n, vis: 1, mono: Vec3(0, 0, 0))] }

    private func track(_ ekf: SkeletonEKF, _ steps: Int) -> Double {
        var t = 0.0
        for k in 0..<steps {
            t += 33
            if k % 2 == 0 {
                let p = pos(t)
                ekf.updateCamera(t: t, obs: obs(CT.project(p)), R: .identity, T: .zero,
                                 params: EKFParams(sigmaA: 2, sigmaZ: 0.01, initial: { _ in p }))
            } else {
                ekf.updateCamera(t: t + 7, obs: obs(CT.project(CT.toB(pos(t + 7), eR, eT))), R: eR, T: eT, params: eParams)
            }
        }
        return t
    }

    func testEKFFollowsJointFromAlternatingCameras() throws {
        let ekf = SkeletonEKF(count: 33)
        let t = track(ekf, 201)
        XCTAssertLessThan(hyp(try XCTUnwrap(ekf.positions()[0]) - pos(t)), 0.02)
    }

    func testEKFRejectsOutlier() throws {
        let ekf = SkeletonEKF(count: 33)
        let t = track(ekf, 201)
        let before = try XCTUnwrap(ekf.positions()[0])
        let n = CT.project(CT.toB(before, eR, eT))
        ekf.updateCamera(t: t + 1, obs: obs(Vec2(n.x + 0.5, n.y)), R: eR, T: eT, params: eParams)
        XCTAssertEqual(ekf.rejected, 1)
        XCTAssertLessThan(hyp(try XCTUnwrap(ekf.positions()[0]) - before), 0.01)
    }

    func testEKFForgetsLostJoint() {
        let ekf = SkeletonEKF(count: 33)
        ekf.updateCamera(t: 0, obs: obs(Vec2(0, 0)), R: .identity, T: .zero,
                         params: EKFParams(sigmaA: 2, sigmaZ: 0.01, initial: { _ in Vec3(0, 0, 3) }))
        ekf.updateCamera(t: 500, obs: [], R: .identity, T: .zero, params: eParams)
        XCTAssertNotNil(ekf.positions()[0])
        ekf.updateCamera(t: 1500, obs: [], R: .identity, T: .zero, params: eParams)
        XCTAssertNil(ekf.positions()[0])
    }

    // testing.ts selbst: gleiche Zufallsfolge wie mulberry32 in TypeScript
    func testMulberryMatchesTypeScript() {
        var r = Mulberry32(seed: 1)
        // Werte aus: node -e "random(1)" (testing.ts)
        XCTAssertEqual(r.next(), 0.6270739405881613, accuracy: 1e-15)
        XCTAssertEqual(r.next(), 0.002735721180215478, accuracy: 1e-15)
    }

    func testVecBasics() {
        let a = Vec3(1, 2, 3), b = Vec3(-2, 0.5, 4)
        XCTAssertEqual(a.dot(b), 11)
        XCTAssertEqual(a.cross(b), Vec3(6.5, -10, 4.5))
        XCTAssertEqual(VecMath.median([3, 1, 2, 4]), 3)
        XCTAssertEqual(VecMath.median([]), 0)
        let R = CT.yaw(30)
        XCTAssertEqual(R.mulT(R.mul(a)).x, a.x, accuracy: 1e-12)
        XCTAssertEqual(Landmarks.poseBones.count, 16)
        XCTAssertEqual(Landmarks.toThree(Landmark(x: 1, y: 2, z: 3)), Vec3(1, -2, -3))
    }
}

// MARK: - Golden-Tests gegen TypeScript

final class CoreMathGoldenTests: XCTestCase {
    private static let fixtures: [String: Any] = {
        guard let url = Bundle.module.url(forResource: "core-math", withExtension: "json", subdirectory: "Fixtures/core-math"),
              let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [:] }
        return obj
    }()

    private func section(_ name: String) throws -> [String: Any] {
        try XCTUnwrap(Self.fixtures[name] as? [String: Any], "Fixture \(name) fehlt")
    }

    // --- Umwandlung aus JSON
    private func num(_ a: Any?) -> Double { (a as? NSNumber)?.doubleValue ?? .nan }
    private func nums(_ a: Any?) -> [Double] { (a as? [Any] ?? []).map(num) }
    private func vec3(_ a: Any?) -> Vec3? {
        guard let v = a as? [Any], v.count == 3 else { return nil }
        return Vec3(num(v[0]), num(v[1]), num(v[2]))
    }
    private func vec2(_ a: Any?) -> Vec2? {
        guard let v = a as? [Any], v.count == 2 else { return nil }
        return Vec2(num(v[0]), num(v[1]))
    }
    private func vec3s(_ a: Any?) -> [Vec3?] { (a as? [Any] ?? []).map(vec3) }
    private func mat3(_ a: Any?) -> Mat3 { Mat3(nums(a)) }
    private func landmarks(_ a: Any?) -> [Landmark] {
        (a as? [[String: Any]] ?? []).map { Landmark(x: num($0["x"]), y: num($0["y"]), z: num($0["z"]), visibility: num($0["visibility"])) }
    }
    private func pinhole(_ a: Any?) -> CameraModel {
        let d = a as? [String: Any] ?? [:]
        return .pinhole(aspect: num(d["aspect"]), focal: num(d["focal"]))
    }
    private func calibrated(_ a: Any?) -> CameraModel {
        let d = a as? [String: Any] ?? [:]
        return .calibrated(aspect: num(d["aspect"]), fx: num(d["fx"]), fy: num(d["fy"]), cx: num(d["cx"]), cy: num(d["cy"]), dist: nums(d["dist"]))
    }

    // --- Vergleiche
    private func close(_ got: Double, _ want: Double, _ tol: Double, _ what: @autoclosure () -> String,
                       file: StaticString = #filePath, line: UInt = #line) {
        if !(abs(got - want) <= tol) { XCTFail("\(what()): \(got) statt \(want)", file: file, line: line) }
    }
    private func close(_ got: Vec3?, _ want: Vec3?, _ tol: Double, _ what: @autoclosure () -> String,
                       file: StaticString = #filePath, line: UInt = #line) {
        switch (got, want) {
        case (nil, nil): return
        case let (g?, w?):
            for i in 0..<3 where !(abs(g[i] - w[i]) <= tol) {
                XCTFail("\(what())[\(i)]: \(g[i]) statt \(w[i])", file: file, line: line)
            }
        default: XCTFail("\(what()): \(String(describing: got)) statt \(String(describing: want))", file: file, line: line)
        }
    }
    private func close(_ got: Vec2?, _ want: Vec2?, _ tol: Double, _ what: @autoclosure () -> String,
                       file: StaticString = #filePath, line: UInt = #line) {
        close(got.map { Vec3($0.x, $0.y, 0) }, want.map { Vec3($0.x, $0.y, 0) }, tol, what(), file: file, line: line)
    }
    private func close(_ got: [Double], _ want: [Double], _ tol: Double, _ what: @autoclosure () -> String,
                       file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(got.count, want.count, "\(what()) Anzahl", file: file, line: line)
        for i in 0..<min(got.count, want.count) { close(got[i], want[i], tol, "\(what())[\(i)]", file: file, line: line) }
    }
    private func close(_ got: [Vec3?], _ want: [Vec3?], _ tol: Double, _ what: @autoclosure () -> String,
                       file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(got.count, want.count, "\(what()) Anzahl", file: file, line: line)
        for i in 0..<min(got.count, want.count) { close(got[i], want[i], tol, "\(what())[\(i)]", file: file, line: line) }
    }

    func testFixturesLoaded() {
        XCTAssertFalse(Self.fixtures.isEmpty, "core-math.json nicht gefunden: Generator laufen lassen")
    }

    func testGoldenLinalg() throws {
        let d = try section("linalg")
        let M = (d["M"] as? [Any] ?? []).map(nums)
        let inv = try XCTUnwrap(LinAlg.inverse(M))
        let want = (d["inverse"] as? [Any] ?? []).map(nums)
        for i in 0..<want.count { close(inv[i], want[i], 1e-9, "inverse[\(i)]") }
        close(try XCTUnwrap(LinAlg.solve(M, nums(d["b"]))), nums(d["solve"]), 1e-9, "solve")
    }

    func testGoldenKalman() throws {
        let d = try section("kalman")
        let zs = vec3s(d["zs"]), dts = nums(d["dts"])
        let steps = try XCTUnwrap(d["steps"] as? [[String: Any]])
        let f = KalmanPoint()
        for (k, z) in zs.enumerated() {
            let p = f.step(z, dt: dts[k], sigmaA: num(d["sigmaA"]), sigmaZ: num(d["sigmaZ"]))
            close(p, vec3(steps[k]["p"]), 1e-9, "p \(k)")
            close(f.v, vec3(steps[k]["v"]), 1e-9, "v \(k)")
            close(f.P, nums(steps[k]["P"]), 1e-9, "P \(k)")
        }
    }

    func testGoldenOneEuro() throws {
        let d = try section("oneEuro")
        for lv in try XCTUnwrap(d["levels"] as? [[String: Any]]) {
            let got = OneEuroParams.smoothing(num(lv["level"]))
            if let want = lv["params"] as? [String: Any] {
                let g = try XCTUnwrap(got)
                close(g.minCutoff, num(want["minCutoff"]), 1e-12, "minCutoff")
                close(g.beta, num(want["beta"]), 1e-12, "beta")
                close(g.dCutoff, num(want["dCutoff"]), 1e-12, "dCutoff")
            } else {
                XCTAssertNil(got)
            }
        }
        let pd = try XCTUnwrap(d["params"] as? [String: Any])
        let params = OneEuroParams(minCutoff: num(pd["minCutoff"]), beta: num(pd["beta"]), dCutoff: num(pd["dCutoff"]))
        let ps = vec3s(d["ps"]), dts = nums(d["dts"]), want = vec3s(d["out"])
        let f = OneEuroPoint()
        for (k, p) in ps.enumerated() { close(f.step(p, dt: dts[k], params: params), want[k], 1e-9, "Punkt \(k)") }

        let g = OneEuroGroup(count: 3)
        let gp = OneEuroParams.smoothing(num(d["groupLevel"]))
        let groupIn = try XCTUnwrap(d["groupIn"] as? [Any])
        let groupOut = try XCTUnwrap(d["groupOut"] as? [Any])
        for k in 0..<groupIn.count {
            let input: [Vec3?]? = groupIn[k] is NSNull ? nil : vec3s(groupIn[k])
            let got = g.step(input, dt: dts[k], params: gp)
            if groupOut[k] is NSNull { XCTAssertNil(got, "Gruppe \(k)") } else { close(try XCTUnwrap(got), vec3s(groupOut[k]), 1e-9, "Gruppe \(k)") }
        }
    }

    func testGoldenStereoParts() throws {
        let d = try section("stereoParts")
        let R = mat3(d["R"]), T = try XCTUnwrap(vec3(d["T"]))
        for (k, c) in (try XCTUnwrap(d["triangulate"] as? [[String: Any]])).enumerated() {
            let got = Stereo.triangulate(try XCTUnwrap(vec2(c["nA"])), try XCTUnwrap(vec2(c["nB"])), R: R, T: T)
            close(got, vec3(c["X"]), 1e-9, "triangulate \(k)")
        }
        for c in try XCTUnwrap(d["rodrigues"] as? [[String: Any]]) {
            close(Stereo.rodrigues(try XCTUnwrap(vec3(c["w"]))).e, nums(c["R"]), 1e-12, "rodrigues")
        }
        for c in try XCTUnwrap(d["undistort"] as? [[String: Any]]) {
            close(Stereo.undistort(num(c["xd"]), num(c["yd"]), nums(c["dist"])), vec2(c["n"]), 1e-12, "undistort")
        }
        let horn = try XCTUnwrap(d["horn"] as? [String: Any])
        let got = Stereo.hornRotation(vec3s(horn["a"]).map { $0! }, vec3s(horn["b"]).map { $0! })
        close(got.e, nums(horn["R"]), 1e-9, "horn")
        let st = try XCTUnwrap(d["solveTranslation"] as? [String: Any])
        let W = vec3s(st["W"]).map { $0! }
        let n = (st["n"] as? [Any] ?? []).map { vec2($0)! }
        close(Stereo.solveTranslation(W, n), vec3(st["t"]), 1e-9, "solveTranslation")
        for c in try XCTUnwrap(d["focalFromFov"] as? [[String: Any]]) {
            close(Stereo.focalFromFov(num(c["fov"])), num(c["focal"]), 1e-12, "focalFromFov")
        }
    }

    func testGoldenEstimateRootAndMeasureMono() throws {
        let d = try section("mono")
        let cam = pinhole(d["cam"])
        for (k, c) in (try XCTUnwrap(d["cases"] as? [[String: Any]])).enumerated() {
            let world = landmarks(c["world"]), img = landmarks(c["img"])
            close(Measure.estimateRoot(img, world, cam: cam), vec3(c["root"]), 1e-9, "estimateRoot \(k)")
            let m = Measure.measureMono(world, img, cam: cam)
            let want = try XCTUnwrap(c["mono"] as? [String: Any])
            close(m.pts, vec3s(want["pts"]), 1e-9, "mono pts \(k)")
            close(m.vis, nums(want["vis"]), 1e-12, "mono vis \(k)")
            close(m.root, vec3(want["root"]), 1e-9, "mono root \(k)")
            XCTAssertEqual(m.nTri, 0)
        }
    }

    private func checkCalibrationFrame(_ got: CalibrationFrame?, _ want: Any?, _ k: Int) {
        guard let w = want as? [String: Any] else {
            XCTAssertNil(got, "calibrationFrame \(k)")
            return
        }
        guard let got else { return XCTFail("calibrationFrame \(k) fehlt") }
        let nA = (w["nA"] as? [Any] ?? []).map(vec2), nB = (w["nB"] as? [Any] ?? []).map(vec2)
        XCTAssertEqual(got.nA.count, nA.count)
        for i in 0..<min(got.nA.count, nA.count) {
            close(got.nA[i], nA[i], 1e-9, "cf nA \(k)/\(i)")
            close(got.nB[i], nB[i], 1e-9, "cf nB \(k)/\(i)")
        }
        close(got.WA.map { $0 }, vec3s(w["WA"]), 1e-12, "cf WA \(k)")
        close(got.WB.map { $0 }, vec3s(w["WB"]), 1e-12, "cf WB \(k)")
    }

    func testGoldenMeasureStereoAndCalibrationFrame() throws {
        let d = try section("stereo")
        let camA = pinhole(d["camA"]), camB = calibrated(d["camB"])
        let pose = StereoPose(R: mat3(d["R"]), T: try XCTUnwrap(vec3(d["T"])))
        for (k, c) in (try XCTUnwrap(d["cases"] as? [[String: Any]])).enumerated() {
            let wA = landmarks(c["worldA"]), iA = landmarks(c["imgA"]), wB = landmarks(c["worldB"]), iB = landmarks(c["imgB"])
            let m = Measure.measureStereo(wA, iA, wB, iB, pose: pose, camA: camA, camB: camB)
            if let want = c["measurement"] as? [String: Any] {
                let m = try XCTUnwrap(m)
                close(m.pts, vec3s(want["pts"]), 1e-9, "stereo pts \(k)")
                close(try XCTUnwrap(m.abs), vec3s(want["abs"]), 1e-9, "stereo abs \(k)")
                close(m.vis, nums(want["vis"]), 1e-12, "stereo vis \(k)")
                close(m.root, vec3(want["root"]), 1e-9, "stereo root \(k)")
                XCTAssertEqual(m.nTri, Int(num(want["nTri"])), "nTri \(k)")
            } else {
                XCTAssertNil(m)
            }
            checkCalibrationFrame(Measure.calibrationFrame(wA, iA, wB, iB, camA: camA, camB: camB), c["calibrationFrame"], k)
        }
    }

    func testGoldenCalibrate() throws {
        let d = try section("calibrate")
        let frames = try XCTUnwrap(d["frames"] as? [[String: Any]]).map { f in
            CalibrationFrame(nA: (f["nA"] as? [Any] ?? []).map { vec2($0)! }, nB: (f["nB"] as? [Any] ?? []).map { vec2($0)! },
                             WA: vec3s(f["WA"]).map { $0! }, WB: vec3s(f["WB"]).map { $0! })
        }
        let c = try Stereo.calibrate(frames)
        let want = try XCTUnwrap(d["result"] as? [String: Any])
        close(c.R.e, nums(want["R"]), 1e-6, "R")
        close(c.T, vec3(want["T"]), 1e-6, "T")
        close(c.rms, num(want["rms"]), 1e-6, "rms")
        close(c.baseline, num(want["baseline"]), 1e-6, "baseline")
        XCTAssertEqual(c.pairs, Int(num(want["pairs"])))
        XCTAssertEqual(c.frames, Int(num(want["frames"])))
    }

    func testGoldenEKFSixtyFramesTwoCameras() throws {
        let d = try section("ekf")
        let camA = pinhole(d["camA"]), camB = calibrated(d["camB"])
        let R = mat3(d["R"]), T = try XCTUnwrap(vec3(d["T"]))
        let pd = try XCTUnwrap(d["params"] as? [String: Any])
        let sigmaA = num(pd["sigmaA"]), sigmaZ = num(pd["sigmaZ"])
        let frames = try XCTUnwrap(d["frames"] as? [[String: Any]])
        XCTAssertEqual(frames.count, 60)
        let ekf = SkeletonEKF(count: 33)
        var initial: [Vec3?]?

        func check(_ want: Any?, _ what: String) throws {
            let w = try XCTUnwrap(want as? [String: Any])
            close(ekf.positions(), vec3s(w["positions"]), 1e-9, "\(what) positions")
            XCTAssertEqual(ekf.rejected, Int(num(w["rejected"])), "\(what) rejected")
            close(ekf.offset, vec3(w["offset"]), 1e-9, "\(what) offset")
        }

        for (k, f) in frames.enumerated() {
            let wA = landmarks(f["worldA"]), iA = landmarks(f["imgA"]), wB = landmarks(f["worldB"]), iB = landmarks(f["imgB"])
            if k == 0 {
                initial = Measure.measureStereo(wA, iA, wB, iB, pose: StereoPose(R: R, T: T), camA: camA, camB: camB)?.abs
            }
            let initFn: ((Int) -> Vec3?)? = initial.map { arr in { i in arr[i] } }
            ekf.updateCamera(t: num(f["tA"]), obs: Measure.buildObs(wA, iA, cam: camA, R: nil), R: .identity, T: .zero,
                             params: EKFParams(sigmaA: sigmaA, sigmaZ: sigmaZ, initial: initFn))
            try check(f["afterA"], "Bild \(k) A")
            ekf.updateCamera(t: num(f["tB"]), obs: Measure.buildObs(wB, iB, cam: camB, R: R), R: R, T: T,
                             params: EKFParams(sigmaA: sigmaA, sigmaZ: sigmaZ))
            try check(f["afterB"], "Bild \(k) B")
        }
    }
}
