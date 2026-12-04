import XCTest
@testable import SplattwinKit

// Tests fuer LiveTracker (Port von tracker.ts aus dem Browser-Prototyp), TrackerCameras und LiveFrameBuilder.
// Golden: dieselbe Folge synthetischer Erkennungen wie im TypeScript-Tracker, Ergebnis Bild fuer Bild
// verglichen. Prototyp und Generator der Fixtures liegen im Git-Tag browser-prototyp, siehe
// Tests/fixtures-gen/README.md.

private let tolerance = 1e-9

private func fixture() throws -> [String: Any] {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/tracker/tracker.json")
    let data = try Data(contentsOf: url)
    return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
}

private func num(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }
private func vec(_ v: Any?) -> Vec3? {
    guard let a = v as? [Any], a.count == 3, let x = num(a[0]), let y = num(a[1]), let z = num(a[2]) else { return nil }
    return Vec3(x, y, z)
}

private func cameras(_ fx: [String: Any]) -> TrackerCameras {
    let c = fx["cameras"] as! [String: Any]
    let a = c["A"] as! [String: Any], b = c["B"] as! [String: Any]
    var cams = TrackerCameras()
    cams.fov[.a] = num(a["fov"])!
    cams.setImageSize(.a, width: a["width"] as! Int, height: a["height"] as! Int)
    cams.intrinsics[.b] = LensIntrinsics(fx: num(b["fx"])!, fy: num(b["fy"])!, cx: num(b["cx"])!, cy: num(b["cy"])!,
                                         dist: (b["dist"] as! [Any]).map { num($0)! },
                                         width: b["width"] as! Int, height: b["height"] as! Int, source: "device")
    return cams
}

private func input(_ d: [String: Any]) -> TrackerInput {
    var image: [Landmark]?, world: [Landmark]?
    if let lm = d["lm"] as? [[Any]] {
        let l = lm.map { $0.map { num($0)! } }
        image = l.map { Landmark(x: $0[0], y: $0[1], z: 0, visibility: $0[5]) }
        world = l.map { Landmark(x: $0[2], y: $0[3], z: $0[4], visibility: $0[5]) }
    }
    var hands: [HandDetection]?
    if let hs = d["hands"] as? [[String: Any]] {
        hands = hs.map { h in
            let img = (h["img"] as! [[String: Any]]).map { Landmark(x: num($0["x"])!, y: num($0["y"])!, z: 0, visibility: 1) }
            let w = (h["world"] as! [[Any]]).map { a in Landmark(x: num(a[0])!, y: num(a[1])!, z: num(a[2])!, visibility: 1) }
            return HandDetection(handedness: "", score: 1, image: img, world: w)
        }
    }
    var face: FacePose?
    if let f = d["face"] as? [String: Any] {
        face = FacePose(q: (f["q"] as! [Any]).map { num($0)! }, jaw: num(f["jaw"])!)
    }
    return TrackerInput(t: num(d["t"])!, stamp: num(d["stamp"])!, width: d["width"] as! Int, height: d["height"] as! Int,
                        image: image, world: world, hands: hands, face: face)
}

private func settings(_ s: [String: Any]) -> TrackSettings {
    TrackSettings(sigmaA: num(s["sigmaA"])!, sigmaZ: num(s["sigmaZ"])!, fingers: s["fingers"] as! Bool,
                  face: s["face"] as! Bool, smoothing: num(s["smoothing"])!)
}

final class TrackerTests: XCTestCase {
    private func close(_ a: Double?, _ b: Double?, _ what: @autoclosure () -> String, file: StaticString = #filePath, line: UInt = #line) {
        switch (a, b) {
        case (nil, nil): return
        case let (x?, y?):
            if abs(x - y) > tolerance * max(1, abs(y)) { XCTFail("\(what()): \(x) != \(y)", file: file, line: line) }
        default: XCTFail("\(what()): \(String(describing: a)) != \(String(describing: b))", file: file, line: line)
        }
    }

    private func close(_ a: Vec3?, _ b: Any?, _ what: @autoclosure () -> String, file: StaticString = #filePath, line: UInt = #line) {
        let e = vec(b)
        if (a == nil) != (e == nil) { return XCTFail("\(what()): \(String(describing: a)) != \(String(describing: e))", file: file, line: line) }
        guard let a, let e else { return }
        for k in 0..<3 { close(a[k], e[k], "\(what())[\(k)]", file: file, line: line) }
    }

    private func closeList(_ a: [Vec3?]?, _ b: Any?, _ what: String) {
        let e = b as? [Any]
        XCTAssertEqual(a == nil, e == nil, what)
        guard let a, let e else { return }
        XCTAssertEqual(a.count, e.count, what)
        for (i, p) in a.enumerated() where i < e.count { close(p, e[i] is NSNull ? nil : e[i], "\(what)[\(i)]") }
    }

    private func sum(_ pts: [Vec3?]) -> Vec3 { pts.reduce(Vec3(0, 0, 0)) { acc, p in p.map { acc + $0 } ?? acc } }

    /** Laesst die Folge aus der Fixture durch den Swift-Tracker laufen und vergleicht jedes Bild. */
    func testGoldenSequence() throws {
        let fx = try fixture()
        let baseline = num(fx["baseline"])!
        let tracker = LiveTracker(cameras: cameras(fx), measuredBaseline: { baseline })
        tracker.bodyRules = false // der Prototyp kennt die Koerperregeln nicht (BodyConstraintsTests)
        let events = fx["events"] as! [[String: Any]]
        let outputs = fx["outputs"] as! [[String: Any]]
        var o = 0
        var nA = 0, stereoFrames = 0, done = 0, failed = 0
        for e in events {
            let kind = e["kind"] as! String
            switch kind {
            case "startCalibration": tracker.startCalibration(now: num(e["now"])!)
            case "recenter": tracker.recenter()
            case "B":
                let b = tracker.stepB(input(e["det"] as! [String: Any]), settings: settings(e["settings"] as! [String: Any]))
                let exp = outputs[o]
                o += 1
                XCTAssertEqual(exp["kind"] as? String, "B")
                XCTAssertEqual(b.handsImg.count, (exp["handsImg"] as? Int) ?? 0, "B handsImg \(o)")
            case "A":
                let f = tracker.stepA(input(e["det"] as! [String: Any]), settings: settings(e["settings"] as! [String: Any]))
                let x = outputs[o]
                o += 1
                let w = "A#\(nA)"
                nA += 1
                XCTAssertEqual(x["kind"] as? String, "A")
                XCTAssertEqual(f.personSeen, x["personSeen"] as? Bool, w)
                XCTAssertEqual(f.mode.rawValue, x["mode"] as? String, w)
                if f.mode == .stereo { stereoFrames += 1 }
                XCTAssertEqual(f.nTri, x["nTri"] as? Int, w)
                XCTAssertEqual(f.modeSwitches, x["modeSwitches"] as? Int, w)
                XCTAssertEqual(f.fused, x["fused"] as? Int, w)
                XCTAssertEqual(f.rejected, x["rejected"] as? Int, w)
                close(f.lagB, num(x["lagB"]), "\(w) lagB")
                close(f.fps, num(x["fps"]), "\(w) fps")
                close(f.rawRoot, x["rawRoot"], "\(w) rawRoot")
                close(f.root, x["root"], "\(w) root")
                close(f.origin, x["origin"], "\(w) origin")
                close(f.height, num(x["height"]), "\(w) height")
                let lim = x["limits"] as! [String: Any]
                XCTAssertEqual(f.limits, LimitReport(pushed: lim["pushed"] as! Int, knees: lim["knees"] as! Int), w)
                if let ef = x["face"] as? [String: Any] {
                    let q = (ef["q"] as! [Any]).map { num($0)! }
                    XCTAssertNotNil(f.face, w)
                    if let face = f.face {
                        for k in 0..<4 { close(face.q[k], q[k], "\(w) face.q[\(k)]") }
                        close(face.jaw, num(ef["jaw"]), "\(w) jaw")
                    }
                } else {
                    XCTAssertNil(f.face, w)
                }
                close(sum(f.raw), x["sumRaw"], "\(w) sumRaw")
                close(sum(f.filtered), x["sumFiltered"], "\(w) sumFiltered")
                XCTAssertEqual(f.filtered.compactMap { $0 }.count, x["nFiltered"] as? Int, w)
                let hf = x["handsFiltered"] as! [String: Any]
                XCTAssertEqual(f.filteredHands.left?.count, hf["Left"] as? Int, "\(w) Left")
                XCTAssertEqual(f.filteredHands.right?.count, hf["Right"] as? Int, "\(w) Right")
                if x["raw"] != nil {
                    closeList(f.raw, x["raw"], "\(w) raw")
                    closeList(f.filtered, x["filtered"], "\(w) filtered")
                    for side in HandSide.allCases {
                        closeList(f.rawHands[side], (x["rawHands"] as! [String: Any])[side.rawValue], "\(w) rawHands \(side)")
                        closeList(f.filteredHands[side], (x["filteredHands"] as! [String: Any])[side.rawValue], "\(w) filteredHands \(side)")
                    }
                }
                let c = x["calibration"] as? [String: Any]
                switch f.calibration {
                case nil: XCTAssertNil(c, w)
                case let .collecting(left, frames)?:
                    XCTAssertEqual(c?["state"] as? String, "collecting", w)
                    close(left, num(c?["left"]), "\(w) left")
                    XCTAssertEqual(frames, c?["frames"] as? Int, w)
                case let .done(r)?:
                    done += 1
                    XCTAssertEqual(c?["state"] as? String, "done", w)
                    let R = (c?["R"] as? [Any])?.map { num($0)! } ?? []
                    for k in 0..<9 { close(r.R[k], R.count == 9 ? R[k] : nil, "\(w) R[\(k)]") }
                    close(r.T, c?["T"], "\(w) T")
                    close(r.rms, num(c?["rms"]), "\(w) rms")
                    close(r.baseline, num(c?["baseline"]), "\(w) baseline")
                    XCTAssertEqual(r.pairs, c?["pairs"] as? Int, w)
                    XCTAssertEqual(r.frames, c?["frames"] as? Int, w)
                case let .failed(msg)?:
                    failed += 1
                    XCTAssertEqual(c?["state"] as? String, "failed", w)
                    // TypeScript ohne Umlaute, Swift fuer Benutzer mit: nur die Art vergleichen
                    XCTAssertEqual(msg.prefix(10), (c?["error"] as? String ?? "").prefix(10), w)
                }
            default: XCTFail("unbekanntes Ereignis \(kind)")
            }
        }
        XCTAssertEqual(o, outputs.count)
        XCTAssertEqual(done, 1)
        XCTAssertEqual(failed, 1)
        XCTAssertGreaterThan(stereoFrames, 100)
    }

    // MARK: Verhaltenstests mit einfacher Szene

    /** Person 3 m vor A, B seitlich; liefert Erkennungen beider Kameras ohne Rauschen. */
    private struct Scene {
        let R = Mat3([cos(0.6), 0, sin(0.6), 0, 1, 0, -sin(0.6), 0, cos(0.6)])
        var T: Vec3 { R.mul(Vec3(1.6, 0, 0.6)) * -1 }
        let cams: TrackerCameras = {
            var c = TrackerCameras()
            c.fov = [.a: 50, .b: 50]
            return c
        }()

        func skeleton() -> [Vec3] {
            (0..<33).map { i in
                let side = i % 2 == 1 ? 1.0 : -1.0
                return Vec3(side * (0.1 + 0.01 * Double(i % 5)), -0.6 + 0.045 * Double(i), 0.02 * sin(Double(i)))
            }
        }

        func input(_ cam: TrackCamera, t: Double, stamp: Double) -> TrackerInput {
            let model = cams.model(cam)
            var img: [Landmark] = [], world: [Landmark] = []
            for p in skeleton() {
                let XA = p + Vec3(0, 0.1, 3)
                let X = cam == .a ? XA : R.mul(XA) + T
                let w = cam == .a ? p : R.mul(p)
                img.append(Landmark(x: 0.5 + X.x / X.z * model.focal / model.aspect, y: 0.5 + X.y / X.z * model.focal, z: 0, visibility: 0.95))
                world.append(Landmark(x: w.x, y: w.y, z: w.z, visibility: 0.95))
            }
            return TrackerInput(t: t, stamp: stamp, width: 1600, height: 900, image: img, world: world, hands: [])
        }
    }

    private func stereoTracker(_ scene: Scene) -> LiveTracker {
        let tracker = LiveTracker(cameras: scene.cams)
        tracker.stereo = StereoPose(R: scene.R, T: scene.T)
        return tracker
    }

    func testStereoHoldsThroughShortDropout() {
        let scene = Scene()
        let tracker = stereoTracker(scene)
        let s = TrackSettings()
        var t = 1000.0
        for _ in 0..<10 {
            tracker.stepB(scene.input(.b, t: t, stamp: t - 20), settings: s)
            XCTAssertEqual(tracker.stepA(scene.input(.a, t: t, stamp: t - 20), settings: s).mode, .stereo)
            t += 33
        }
        // B faellt 1 s aus: weiter Stereo (Halten), kein Wechsel
        var f: TrackFrame?
        for _ in 0..<30 {
            f = tracker.stepA(scene.input(.a, t: t, stamp: t - 20), settings: s)
            t += 33
        }
        XCTAssertEqual(f?.mode, .stereo)
        XCTAssertEqual(f?.modeSwitches, 1)
        // Laenger als stereoHoldMs (B galt noch staleMs nach dem letzten Bild als frisch): eine Kamera
        for _ in 0..<25 {
            f = tracker.stepA(scene.input(.a, t: t, stamp: t - 20), settings: s)
            t += 33
        }
        XCTAssertEqual(f?.mode, .mono)
        XCTAssertEqual(f?.modeSwitches, 2)
    }

    func testLagGateFallsBackToMono() {
        let scene = Scene()
        let tracker = stereoTracker(scene)
        let s = TrackSettings()
        var t = 1000.0
        var f: TrackFrame?
        for _ in 0..<10 {
            tracker.stepB(scene.input(.b, t: t, stamp: t - 20), settings: s)
            f = tracker.stepA(scene.input(.a, t: t, stamp: t - 20), settings: s)
            t += 33
        }
        XCTAssertEqual(f?.mode, .stereo)
        XCTAssertGreaterThan(f?.nTri ?? 0, 4)
        // B kommt frisch an, ist aber 400 ms aelter aufgenommen: nicht mehr verwenden
        for _ in 0..<60 {
            tracker.stepB(scene.input(.b, t: t, stamp: t - 420), settings: s)
            f = tracker.stepA(scene.input(.a, t: t, stamp: t - 20), settings: s)
            t += 33
        }
        XCTAssertEqual(f?.mode, .mono)
        XCTAssertEqual(f?.lagB ?? 0, 400, accuracy: 1e-9)
        // B wieder puenktlich: zurueck zu Stereo
        for _ in 0..<3 {
            tracker.stepB(scene.input(.b, t: t, stamp: t - 20), settings: s)
            f = tracker.stepA(scene.input(.a, t: t, stamp: t - 20), settings: s)
            t += 33
        }
        XCTAssertEqual(f?.mode, .stereo)
        XCTAssertEqual(f?.modeSwitches, 3)
    }

    /** Bild B mit Stempel weit in der Zukunft (Geraetezeit vor dem Uhrabgleich): nicht frisch, EKF bleibt heil. */
    func testFutureStampOfBIsNotFresh() {
        let scene = Scene()
        let tracker = stereoTracker(scene)
        let s = TrackSettings()
        var t = 1000.0
        var f: TrackFrame?
        for _ in 0..<10 {
            // B geht 1 h vor (t gleich, damit nur der Abstand der Aufnahmezeiten entscheidet)
            tracker.stepB(scene.input(.b, t: t, stamp: t + 3_600_000), settings: s)
            f = tracker.stepA(scene.input(.a, t: t, stamp: t - 20), settings: s)
            t += 33
        }
        XCTAssertEqual(f?.mode, .mono)
        XCTAssertEqual(f?.modeSwitches, 0)
    }

    /** resetAll nach einer Pause: der erste Stand ist sauber, kein alter EKF-Zustand. */
    func testResetAllClearsFusionState() {
        let scene = Scene()
        let tracker = stereoTracker(scene)
        let s = TrackSettings()
        var t = 1000.0
        for _ in 0..<10 {
            tracker.stepB(scene.input(.b, t: t, stamp: t - 20), settings: s)
            _ = tracker.stepA(scene.input(.a, t: t, stamp: t - 20), settings: s)
            t += 33
        }
        XCTAssertEqual(tracker.mode, .stereo)
        tracker.resetAll()
        XCTAssertEqual(tracker.mode, .mono)
        XCTAssertNotNil(tracker.stereo, "die Kalibrierung bleibt")
        // eine Minute spaeter weiter
        t += 60_000
        tracker.stepB(scene.input(.b, t: t, stamp: t - 20), settings: s)
        let f = tracker.stepA(scene.input(.a, t: t, stamp: t - 20), settings: s)
        XCTAssertEqual(f.mode, .stereo)
        XCTAssertEqual(f.fused, 33, "alle Gelenke frisch aus der Triangulation, nichts verworfen")
        XCTAssertEqual(f.rejected, 0)
        XCTAssertEqual(f.lagB ?? -1, 0, accuracy: 1e-9)
    }

    func testStereoMatchesSceneGeometry() {
        let scene = Scene()
        let tracker = stereoTracker(scene)
        let s = TrackSettings(smoothing: 0)
        var t = 1000.0
        var f: TrackFrame?
        for _ in 0..<30 {
            tracker.stepB(scene.input(.b, t: t, stamp: t), settings: s)
            f = tracker.stepA(scene.input(.a, t: t, stamp: t), settings: s)
            t += 33
        }
        // Huefte bei (0, 0.1, 3) in Kamera A -> Avatar-Achsen (x, -y, -z); Mitte der Huefte aus 23/24
        let sk = scene.skeleton()
        let hip = (sk[23] + sk[24]) * 0.5 + Vec3(0, 0.1, 3)
        let root = try! XCTUnwrap(f?.root)
        XCTAssertEqual(root.x, hip.x, accuracy: 0.01)
        XCTAssertEqual(root.y, -hip.y, accuracy: 0.01)
        XCTAssertEqual(root.z, -hip.z, accuracy: 0.01)
        XCTAssertEqual(f?.nTri, 33)
    }

    func testCalibrationFromJoints() {
        let scene = Scene()
        let tracker = LiveTracker(cameras: scene.cams, measuredBaseline: { 2.0 })
        let s = TrackSettings()
        tracker.startCalibration(now: 0)
        XCTAssertTrue(tracker.calibrating)
        var t = 0.0
        var result: StereoCalibration?
        var k = 0
        while t <= 12_500 {
            // Person dreht sich und bewegt die Arme, damit die Kalibrierung genug verschiedene Posen sieht
            var inA = scene.input(.a, t: t, stamp: t), inB = scene.input(.b, t: t, stamp: t)
            let a = 0.4 * sin(Double(k) * 0.3)
            let Ry = Mat3([cos(a), 0, sin(a), 0, 1, 0, -sin(a), 0, cos(a)])
            let shift = Vec3(0.3 * sin(Double(k) * 0.1), 0, 0.2 * cos(Double(k) * 0.13))
            let pts = scene.skeleton().map { Ry.mul($0) }
            var imgA: [Landmark] = [], imgB: [Landmark] = [], wA: [Landmark] = [], wB: [Landmark] = []
            for p in pts {
                let XA = p + Vec3(0, 0.1, 3) + shift, XB = scene.R.mul(XA) + scene.T
                let mA = scene.cams.model(.a), mB = scene.cams.model(.b)
                imgA.append(Landmark(x: 0.5 + XA.x / XA.z * mA.focal / mA.aspect, y: 0.5 + XA.y / XA.z * mA.focal, z: 0, visibility: 0.95))
                imgB.append(Landmark(x: 0.5 + XB.x / XB.z * mB.focal / mB.aspect, y: 0.5 + XB.y / XB.z * mB.focal, z: 0, visibility: 0.95))
                wA.append(Landmark(x: p.x, y: p.y, z: p.z, visibility: 0.95))
                let q = scene.R.mul(p)
                wB.append(Landmark(x: q.x, y: q.y, z: q.z, visibility: 0.95))
            }
            inA.image = imgA; inA.world = wA; inB.image = imgB; inB.world = wB
            tracker.stepB(inB, settings: s)
            let f = tracker.stepA(inA, settings: s)
            if case let .done(r)? = f.calibration { result = r }
            t += 100
            k += 1
        }
        let r = try! XCTUnwrap(result)
        XCTAssertFalse(tracker.calibrating)
        XCTAssertEqual(r.baseline, 2.0, accuracy: 1e-12)
        XCTAssertEqual(r.T.norm, 2.0, accuracy: 1e-9)
        // Drehung wie in der Szene
        for i in 0..<9 { XCTAssertEqual(r.R[i], scene.R[i], accuracy: 0.02) }
        XCTAssertEqual(tracker.stereo?.R, r.R)
    }

    func testFaceHoldsThenDrops() {
        let scene = Scene()
        let tracker = LiveTracker(cameras: scene.cams)
        let s = TrackSettings(smoothing: 0)
        var t = 1000.0
        var inp = scene.input(.a, t: t, stamp: t)
        inp.face = FacePose(q: [0, 0, 0, 1], jaw: 0.5)
        XCTAssertEqual(tracker.stepA(inp, settings: s).face?.jaw, 0.5)
        inp.face = nil
        // 7 Bilder zu 50 ms = 0.35 s: der Kopf haelt seine Haltung (faceHoldS = 0.4 s)
        for _ in 0..<7 { t += 50; inp.t = t; XCTAssertEqual(tracker.stepA(inp, settings: s).face?.jaw, 0.5) }
        t += 100
        inp.t = t
        XCTAssertNil(tracker.stepA(inp, settings: s).face)
    }

    // MARK: Kameras

    func testCamerasModelAndAdopt() {
        var c = TrackerCameras()
        c.setImageSize(.a, width: 1920, height: 1080)
        XCTAssertEqual(c.model(.a).focal, Stereo.focalFromFov(50), accuracy: 1e-12)
        let app = LensIntrinsics(Intrinsics(fx: 0.8, fy: 1.4, cx: 0.5, cy: 0.5, source: "device", distortion: "corrected"), width: 1920, height: 1080)
        XCTAssertTrue(c.adopt(.a, app: app))
        XCTAssertFalse(c.adopt(.a, app: app))
        let n = c.model(.a).normalize(Landmark(x: 0.9, y: 0.2))
        XCTAssertEqual(n.x, 0.4 / 0.8, accuracy: 1e-12)
        XCTAssertEqual(n.y, -0.3 / 1.4, accuracy: 1e-12)
        // Schachbrett gleichen Seitenverhaeltnisses wird nicht von den App-Daten ueberschrieben
        let chess = LensIntrinsics(fx: 0.81, fy: 1.41, cx: 0.5, cy: 0.5, dist: [0.1, 0, 0, 0, 0], width: 1280, height: 720, views: 12, source: "chessboard")
        c.intrinsics[.a] = chess
        XCTAssertFalse(c.adopt(.a, app: app))
        XCTAssertEqual(c.intrinsics[.a], chess)
    }

    // MARK: Livebild

    private func frame(root: Vec3?, origin: Vec3?) -> TrackFrame {
        let pts: [Vec3?] = (0..<33).map { Vec3(Double($0), 0, 0) }
        let raw: [Vec3?] = (0..<33).map { Vec3(0, Double($0), 0) }
        return TrackFrame(img: nil, handsImg: [], personSeen: true, raw: raw, filtered: pts,
                          rawHands: HandPair(), filteredHands: HandPair(left: [Vec3](repeating: Vec3(1, 2, 3), count: 21)),
                          limits: LimitReport(), rawRoot: root.map { $0 + Vec3(5, 0, 5) }, root: root, origin: origin,
                          height: -0.2, face: FacePose(q: [0, 0, 0, 1], jaw: 0.3), mode: .mono, nTri: 0, modeSwitches: 0,
                          lagB: nil, fused: 0, rejected: 0, fps: 30, calibration: nil)
    }

    func testLiveFrameRoamSpeedAndOptions() throws {
        let b = LiveFrameBuilder()
        // Erstes Bild: ohne dt springt die Figur direkt hin
        var f = b.make(frame(root: Vec3(1, 0, -2), origin: Vec3(0, 0, 0)), now: 1000, settings: LiveOutputSettings())
        XCTAssertEqual(f.pos, SIMD2(1, -2))
        XCTAssertEqual(f.pts[5], Vec3(5, 0, 0))
        XCTAssertEqual(f.hands.left?.count, 21)
        XCTAssertNil(f.hands.right)
        XCTAssertEqual(f.height, -0.2)
        XCTAssertEqual(f.face?.jaw, 0.3)
        // 50 ms spaeter 2 m weiter: hoechstens 3 m/s * 0.05 s = 0.15 m
        f = b.make(frame(root: Vec3(3, 0, -2), origin: Vec3(0, 0, 0)), now: 1050, settings: LiveOutputSettings())
        XCTAssertEqual(f.pos.x, 1.15, accuracy: 1e-12)
        XCTAssertEqual(f.pos.y, -2, accuracy: 1e-12)
        // Roh: Messung und Rohposition, ohne Geschwindigkeitsgrenze
        f = b.make(frame(root: Vec3(3, 0, -2), origin: Vec3(0, 0, 0)), now: 1100,
                   settings: LiveOutputSettings(useFilter: false, height: false, face: false, mirror: true))
        XCTAssertEqual(f.pts[5], Vec3(0, 5, 0))
        XCTAssertEqual(f.pos, SIMD2(8, 3))
        XCTAssertNil(f.height)
        XCTAssertNil(f.face)
        XCTAssertTrue(f.mirror)
        // Nur Oberkoerper: Figur am Platz
        f = b.make(frame(root: Vec3(3, 0, -2), origin: Vec3(0, 0, 0)), now: 1150, settings: LiveOutputSettings(upper: true))
        XCTAssertEqual(f.pos, .zero)
        XCTAssertTrue(f.upper)
        // Kein Bezugspunkt: Position bleibt
        f = b.make(frame(root: Vec3(3, 0, -2), origin: nil), now: 1200, settings: LiveOutputSettings())
        XCTAssertEqual(f.pos, .zero)
        XCTAssertEqual(f.t, 1200)
        // Laesst sich kodieren und wieder lesen
        let back = try LiveProtocol.decode(LiveProtocol.encode(f))
        XCTAssertEqual(back.pts.count, 33)
    }
}
