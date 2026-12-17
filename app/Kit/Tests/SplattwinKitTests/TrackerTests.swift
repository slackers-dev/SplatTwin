import XCTest
@testable import SplattwinKit

// Tests fuer LiveTracker (Port von tracker.ts aus dem Browser-Prototyp), TrackerCameras und LiveFrameBuilder.
// Golden: dieselbe Folge synthetischer Erkennungen wie im TypeScript-Tracker, Ergebnis Bild fuer Bild
// verglichen (der Teil mit einer Kamera). Prototyp und Generator der Fixtures liegen im Git-Tag
// browser-prototyp, siehe Tests/fixtures-gen/README.md.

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
    let c = fx["camera"] as! [String: Any]
    var cams = TrackerCameras()
    cams.fov = num(c["fov"])!
    cams.setImageSize(width: c["width"] as! Int, height: c["height"] as! Int)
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
    return TrackerInput(t: num(d["t"])!, width: d["width"] as! Int, height: d["height"] as! Int,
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
        let tracker = LiveTracker(cameras: cameras(fx))
        tracker.bodyRules = false // der Prototyp kennt die Koerperregeln nicht (BodyConstraintsTests)
        let events = fx["events"] as! [[String: Any]]
        let outputs = fx["outputs"] as! [[String: Any]]
        var o = 0
        for e in events {
            let kind = e["kind"] as! String
            switch kind {
            case "recenter": tracker.recenter()
            case "frame":
                let f = tracker.step(input(e["det"] as! [String: Any]), settings: settings(e["settings"] as! [String: Any]))
                let x = outputs[o]
                let w = "#\(o)"
                o += 1
                XCTAssertEqual(f.personSeen, x["personSeen"] as? Bool, w)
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
            default: XCTFail("unbekanntes Ereignis \(kind)")
            }
        }
        XCTAssertEqual(o, outputs.count)
        XCTAssertGreaterThan(o, 100)
    }

    // MARK: Verhaltenstests mit einfacher Szene

    /** Person 3 m vor der Kamera; liefert Erkennungen ohne Rauschen. shift: Person seitlich versetzt (m). */
    private struct Scene {
        let cams = TrackerCameras()

        func skeleton() -> [Vec3] {
            (0..<33).map { i in
                let side = i % 2 == 1 ? 1.0 : -1.0
                return Vec3(side * (0.1 + 0.01 * Double(i % 5)), -0.6 + 0.045 * Double(i), 0.02 * sin(Double(i)))
            }
        }

        func input(t: Double, shift: Double = 0) -> TrackerInput {
            let model = cams.model
            var img: [Landmark] = [], world: [Landmark] = []
            for p in skeleton() {
                let X = p + Vec3(shift, 0.1, 3)
                img.append(Landmark(x: 0.5 + X.x / X.z * model.focal / model.aspect, y: 0.5 + X.y / X.z * model.focal, z: 0, visibility: 0.95))
                world.append(Landmark(x: p.x, y: p.y, z: p.z, visibility: 0.95))
            }
            return TrackerInput(t: t, width: 1600, height: 900, image: img, world: world, hands: [])
        }
    }

    /** resetAll nach einer Pause: der erste Stand ist sauber, die Position haengt nicht am alten Filter. */
    func testResetAllStartsClean() throws {
        let scene = Scene()
        let tracker = LiveTracker(cameras: scene.cams)
        let s = TrackSettings(smoothing: 0)
        var t = 1000.0
        for _ in 0..<10 {
            _ = tracker.step(scene.input(t: t), settings: s)
            t += 33
        }
        tracker.resetAll()
        // eine Minute spaeter steht die Person einen halben Meter daneben
        t += 60_000
        let f = tracker.step(scene.input(t: t, shift: 0.5), settings: s)
        XCTAssertEqual(f.fps, 0)
        let root = try XCTUnwrap(f.root), raw = try XCTUnwrap(f.rawRoot)
        XCTAssertEqual(root.x, raw.x, accuracy: 1e-12)
        XCTAssertEqual(raw.x, 0.5, accuracy: 0.01)
        XCTAssertEqual(-raw.z, 3, accuracy: 0.05)
    }

    func testFaceHoldsThenDrops() {
        let scene = Scene()
        let tracker = LiveTracker(cameras: scene.cams)
        let s = TrackSettings(smoothing: 0)
        var t = 1000.0
        var inp = scene.input(t: t)
        inp.face = FacePose(q: [0, 0, 0, 1], jaw: 0.5)
        XCTAssertEqual(tracker.step(inp, settings: s).face?.jaw, 0.5)
        inp.face = nil
        // 7 Bilder zu 50 ms = 0.35 s: der Kopf haelt seine Haltung (faceHoldS = 0.4 s)
        for _ in 0..<7 { t += 50; inp.t = t; XCTAssertEqual(tracker.step(inp, settings: s).face?.jaw, 0.5) }
        t += 100
        inp.t = t
        XCTAssertNil(tracker.step(inp, settings: s).face)
    }

    // MARK: Kameras

    func testCamerasModelAndAdopt() {
        var c = TrackerCameras()
        c.setImageSize(width: 1920, height: 1080)
        XCTAssertEqual(c.model.focal, LensMath.focalFromFov(50), accuracy: 1e-12)
        let app = LensIntrinsics(Intrinsics(fx: 0.8, fy: 1.4, cx: 0.5, cy: 0.5, source: "device", distortion: "corrected"), width: 1920, height: 1080)
        XCTAssertTrue(c.adopt(app: app))
        XCTAssertFalse(c.adopt(app: app))
        let n = c.model.normalize(Landmark(x: 0.9, y: 0.2))
        XCTAssertEqual(n.x, 0.4 / 0.8, accuracy: 1e-12)
        XCTAssertEqual(n.y, -0.3 / 1.4, accuracy: 1e-12)
        // Schachbrett gleichen Seitenverhaeltnisses wird nicht von den App-Daten ueberschrieben
        let chess = LensIntrinsics(fx: 0.81, fy: 1.41, cx: 0.5, cy: 0.5, dist: [0.1, 0, 0, 0, 0], width: 1280, height: 720, views: 12, source: "chessboard")
        c.intrinsics = chess
        XCTAssertFalse(c.adopt(app: app))
        XCTAssertEqual(c.intrinsics, chess)
    }

    // MARK: Livebild

    private func frame(root: Vec3?, origin: Vec3?) -> TrackFrame {
        let pts: [Vec3?] = (0..<33).map { Vec3(Double($0), 0, 0) }
        let raw: [Vec3?] = (0..<33).map { Vec3(0, Double($0), 0) }
        return TrackFrame(img: nil, handsImg: [], personSeen: true, raw: raw, filtered: pts,
                          rawHands: HandPair(), filteredHands: HandPair(left: [Vec3](repeating: Vec3(1, 2, 3), count: 21)),
                          limits: LimitReport(), rawRoot: root.map { $0 + Vec3(5, 0, 5) }, root: root, origin: origin,
                          height: -0.2, face: FacePose(q: [0, 0, 0, 1], jaw: 0.3), fps: 30)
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
