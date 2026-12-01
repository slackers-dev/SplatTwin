import AVFoundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Vision
import XCTest
@testable import SplattwinKit

// Tests der Vision-Erkennung. Die Videotests brauchen die Testaufnahmen (nicht im Repo) und werden
// sonst uebersprungen. Pfad ueberschreibbar mit SPLATTWIN_CAPTURES.
final class DetectionTests: XCTestCase {
    static let captures: URL = {
        if let env = ProcessInfo.processInfo.environment["SPLATTWIN_CAPTURES"] { return URL(fileURLWithPath: env) }
        // Tests/SplattwinKitTests/DetectionTests.swift -> Repo-Wurzel/splat/captures
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0 ..< 5 { url.deleteLastPathComponent() }
        let local = url.appendingPathComponent("splat/captures")
        if FileManager.default.fileExists(atPath: local.appendingPathComponent("aufnahme_a.mp4").path) { return local }
        return URL(fileURLWithPath: "/Users/beniam/Documents/my_code/Studium/semester_07/CVAI-mit-Kev/projekt/splat/captures")
    }()

    // MARK: - Ohne Video

    func testMouthOpenScale() {
        XCTAssertEqual(VisionMapping.mouthOpen(0), 0)
        XCTAssertEqual(VisionMapping.mouthOpen(VisionMapping.jawClosed), 0)
        XCTAssertEqual(VisionMapping.mouthOpen(VisionMapping.jawWide), 1, accuracy: 1e-9)
        XCTAssertEqual(VisionMapping.mouthOpen(0.5), 1)
    }

    func testFaceQuaternionAxes() {
        // Identitaet bei Blick in die Kamera
        let id = VisionMapping.quat(yaw: 0, pitch: 0, roll: 0)
        XCTAssertEqual(id.real, 1, accuracy: 1e-9)
        // Drehung um +y: Blickrichtung (+z zum Betrachter) geht nach +x (links der Person)
        let turned = VisionMapping.quat(yaw: 0.5, pitch: 0, roll: 0).act(SIMD3(0, 0, 1))
        XCTAssertGreaterThan(turned.x, 0.4)
        // Drehung um +x: Blickrichtung geht nach unten
        let nod = VisionMapping.quat(yaw: 0, pitch: 0.5, roll: 0).act(SIMD3(0, 0, 1))
        XCTAssertLessThan(nod.y, -0.4)
    }

    func testCarryWorldFollowsImage() {
        var last = [Landmark](repeating: Landmark(x: 0, y: 0, z: 0.1), count: PoseIndex.count)
        var img = [Landmark](repeating: Landmark(x: 0.5, y: 0.5), count: PoseIndex.count)
        // Rumpf 0.5 m in der Welt, 0.25 Bildhoehen im Bild -> 2 m pro Bildhoehe
        last[11] = Landmark(x: 0.15, y: -0.5, z: 0); last[12] = Landmark(x: -0.15, y: -0.5, z: 0)
        last[23] = Landmark(x: 0.1, y: 0, z: 0); last[24] = Landmark(x: -0.1, y: 0, z: 0)
        img[11] = Landmark(x: 0.575, y: 0.25); img[12] = Landmark(x: 0.425, y: 0.25)
        img[23] = Landmark(x: 0.55, y: 0.5); img[24] = Landmark(x: 0.45, y: 0.5)
        var moved = img
        moved[15] = Landmark(x: 0.5, y: 0.6) // Handgelenk 0.1 Bildhoehen nach unten
        let out = try! XCTUnwrap(VisionMapping.carryWorld(last: last, lastImage: img, image: moved, aspect: 1))
        XCTAssertEqual(out[15].y, 0.2, accuracy: 1e-9)
        XCTAssertEqual(out[15].z, 0.1, accuracy: 1e-9)
        XCTAssertEqual((out[23].x + out[24].x) / 2, 0, accuracy: 1e-9)
    }

    /** Pose mit Rumpf: Welt 0.5 m Rumpf, Bild 0.25 Bildhoehen (2 m pro Bildhoehe) */
    private func torsoPose() -> (world: [Landmark], image: [Landmark]) {
        var world = [Landmark](repeating: Landmark(x: 0, y: 0, z: 0.1), count: PoseIndex.count)
        var img = [Landmark](repeating: Landmark(x: 0.5, y: 0.5), count: PoseIndex.count)
        world[11] = Landmark(x: 0.15, y: -0.5, z: 0); world[12] = Landmark(x: -0.15, y: -0.5, z: 0)
        world[23] = Landmark(x: 0.1, y: 0, z: 0); world[24] = Landmark(x: -0.1, y: 0, z: 0)
        world[15] = Landmark(x: 0.3, y: -0.2, z: -0.1)
        img[11] = Landmark(x: 0.575, y: 0.25); img[12] = Landmark(x: 0.425, y: 0.25)
        img[23] = Landmark(x: 0.55, y: 0.5); img[24] = Landmark(x: 0.45, y: 0.5)
        img[15] = Landmark(x: 0.65, y: 0.4)
        return (world, img)
    }

    func testCarryWorldIgnoresPlaceholders() throws {
        // Linke Huefte faellt im neuen Bild aus (Platzhalter (0, 0), visibility 0): darf nicht springen
        let (world, img) = torsoPose()
        var now = img
        for i in now.indices where i != 23 { now[i].x += 0.05 } // Person 0.05 Bildhoehen nach rechts
        now[23] = Landmark(x: 0, y: 0, z: 0, visibility: 0)
        let out = try XCTUnwrap(VisionMapping.carryWorld(last: world, lastImage: img, image: now, aspect: 1))
        // Huefte bleibt im Ursprung, Abstaende wie in der letzten 3D-Pose (alles um 0.1 m verschoben)
        XCTAssertEqual((out[23].x + out[24].x) / 2, 0, accuracy: 1e-9)
        XCTAssertEqual(out[11].x, world[11].x, accuracy: 1e-9)
        XCTAssertEqual(out[15].x, world[15].x, accuracy: 1e-9)
        XCTAssertEqual(out[23].visibility, 0)
        // Fehlte die Huefte schon bei der Messung, gilt dasselbe
        var lastImg = img
        lastImg[24] = Landmark(x: 0, y: 0, z: 0, visibility: 0)
        var lastWorld = world
        lastWorld[24].visibility = 0
        let back = try XCTUnwrap(VisionMapping.carryWorld(last: lastWorld, lastImage: lastImg, image: img, aspect: 1))
        XCTAssertEqual(back[11].x, world[11].x, accuracy: 1e-9)
        XCTAssertEqual(back[24].x, world[24].x, accuracy: 1e-9)
        // Ohne gemeinsamen Rumpf kein Massstab
        var none = img
        for i in VisionMapping.core { none[i].visibility = 0 }
        XCTAssertNil(VisionMapping.carryWorld(last: world, lastImage: img, image: none, aspect: 1))
    }

    func testHeadWorldGeometry() {
        // Frontal: linke Schulter bei +x (rechts im Bild), oben = -y, Kamera bei -z
        let c = SIMD3(0.0, -0.75, 0.0)
        let head = VisionMapping.headWorld(center: c, top: SIMD3(0, -0.85, 0), lSh: SIMD3(0.2, -0.5, 0), rSh: SIMD3(-0.2, -0.5, 0))
        XCTAssertEqual(head.count, 11)
        XCTAssertLessThan(head[0].z, c.z - 0.05, "Nase vor der Kopfmitte (zur Kamera)")
        XCTAssertGreaterThan(head[0].y, c.y, "Nase etwas unter der Kopfmitte")
        XCTAssertEqual(head[7].x - head[8].x, 0.15, accuracy: 1e-9, "linkes Ohr bei +x, Kopfbreite 15 cm")
        XCTAssertGreaterThan(head[2].x, head[5].x)
        // Von hinten (Schultern vertauscht): Nase hinter der Kopfmitte
        let back = VisionMapping.headWorld(center: c, top: SIMD3(0, -0.85, 0), lSh: SIMD3(-0.2, -0.5, 0), rSh: SIMD3(0.2, -0.5, 0))
        XCTAssertGreaterThan(back[0].z, c.z + 0.05)
    }

    func testMissingHandPointsAreExtended() {
        // Gerade Hand nach oben, Zeigefingerspitze (8) von Vision aufs Handgelenk gelegt
        var pts: [Landmark] = [Landmark(x: 0.5, y: 0.9)]
        for finger in 0 ..< 5 {
            for k in 1 ... 4 {
                pts.append(Landmark(x: 0.4 + 0.05 * Double(finger), y: 0.9 - 0.05 * Double(k), visibility: 0.9))
            }
        }
        pts[8] = Landmark(x: 0.5, y: 0.9, visibility: 0)
        let filled = try! XCTUnwrap(VisionMapping.fillMissingHandPoints(pts))
        XCTAssertEqual(filled.missing, [8])
        XCTAssertEqual(filled.points[8].x, pts[7].x, accuracy: 1e-9)
        XCTAssertEqual(filled.points[8].y, pts[7].y - 0.05 * VisionMapping.fingerTaper, accuracy: 1e-9)
        // Fingerwurzel fehlt: Hand verworfen
        var noRoot = pts
        noRoot[5].visibility = 0
        XCTAssertNil(VisionMapping.fillMissingHandPoints(noRoot))
    }

    func testBodyMatchingAndHelpers() {
        let (_, a) = torsoPose()
        var b = a
        for i in b.indices { b[i].x -= 0.3 }
        XCTAssertEqual(VisionMapping.coreDistance(a, b, aspect: 1), 0.3, accuracy: 1e-9)
        XCTAssertEqual(VisionMapping.coreDistance(a, b, aspect: 2), 0.6, accuracy: 1e-9)
        // Referenz nahe bei b: b wird gewaehlt, auch wenn a zuerst (groesser) kommt
        var ref = b
        ref[11].x += 0.02
        let pick = VisionMapping.nearestBody(to: ref, in: [a, b], aspect: 1, maxDistance: 0.1)
        XCTAssertEqual(pick?[11].x, b[11].x)
        XCTAssertNil(VisionMapping.nearestBody(to: ref, in: [a], aspect: 1, maxDistance: 0.1))
        // Sicherheit: 0.3 -> 0.5, ab 0.6 -> 1
        XCTAssertEqual(VisionMapping.visibility(0.3), 0.5, accuracy: 1e-6)
        XCTAssertEqual(VisionMapping.visibility(0.8), 1)
        XCTAssertEqual(VisionMapping.visibility(0), 0)
        // Kopfausschnitt -> Vision-Rechteck (Ursprung unten links), am Bildrand begrenzt
        let roi = VisionMapping.regionOfInterest(HeadCrop(x: 100, y: 50, size: 200), width: 1000, height: 500)
        XCTAssertEqual(roi?.minX ?? 0, 0.1, accuracy: 1e-9)
        XCTAssertEqual(roi?.minY ?? 0, 0.5, accuracy: 1e-9)
        XCTAssertEqual(roi?.height ?? 0, 0.4, accuracy: 1e-9)
        let edge = VisionMapping.regionOfInterest(HeadCrop(x: -100, y: -100, size: 200), width: 1000, height: 500)
        XCTAssertEqual(edge?.minX ?? 1, 0, accuracy: 1e-9)
        XCTAssertEqual(edge?.maxY ?? 0, 1, accuracy: 1e-9)
        // Kopfausschnitt fuer die zweite Gesichtssuche: schon mit der Nase allein, mindestens 96 px
        var head = [Landmark](repeating: Landmark(x: 0, y: 0, z: 0, visibility: 0), count: PoseIndex.count)
        XCTAssertNil(VisionMapping.headRegion(head, width: 1280, height: 720))
        head[0] = Landmark(x: 0.5, y: 0.1, visibility: 0.9)
        let region = try! XCTUnwrap(VisionMapping.headRegion(head, width: 1280, height: 720))
        XCTAssertEqual(region.size, 96)
        XCTAssertEqual(region.x + region.size / 2, 640, accuracy: 1e-9)
        XCTAssertEqual(region.y + region.size / 2, 72, accuracy: 1e-9)
    }

    func testDropsWhileBusy() throws {
        let frames = try Self.frames(video: "aufnahme_a.mp4", start: 15, count: 1)
        let detector = VisionPoseDetector(label: "drop")
        let done = expectation(description: "erstes Bild")
        let results = Counter()
        for i in 0 ..< 5 {
            detector.submit(jpeg: frames[0], stamp: Double(i), wantHands: false, wantFace: false) { _ in
                results.add()
                done.fulfill()
            }
        }
        wait(for: [done], timeout: 10)
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertEqual(results.value, 1)
        XCTAssertEqual(detector.dropped, 4)
    }

    // MARK: - Testvideo

    func testBodyOrientationOnVideo() throws {
        let frames = try Self.frames(video: "aufnahme_a.mp4", start: 15, count: 30)
        let detector = VisionPoseDetector(label: "a", options: .init(bodyPose3D: .everyFrame))
        var found = 0, frontal = 0, leftRightOK = 0, worldOK = 0, worldCount = 0, handsSeen = 0, chiralityOK = 0, faces = 0
        var times: [Double] = []
        for (i, jpeg) in frames.enumerated() {
            let f = detector.detectNow(jpeg: jpeg, stamp: Double(i), wantHands: true, wantFace: true)
            times.append(f.duration)
            guard let img = f.image else { continue }
            found += 1
            let ls = img[11], rs = img[12], nose = img[0]
            // Kopf oben
            XCTAssertLessThan(nose.y, min(ls.y, rs.y), "Bild \(i): Nase nicht ueber den Schultern")
            XCTAssertLessThan(min(ls.y, rs.y), min(img[23].y, img[24].y), "Bild \(i): Schultern nicht ueber der Huefte")
            if f.face != nil { faces += 1 }
            // Frontal = Gesicht sichtbar: dann liegt die linke Schulter der Person im Bild rechts
            if f.face != nil, nose.visibility > 0.5 {
                frontal += 1
                if ls.x > rs.x { leftRightOK += 1 }
            }
            if let w = f.world {
                worldCount += 1
                // Welt-y oben = negativ; Huefte im Ursprung; links/rechts wie im Bild
                let hip = SIMD3((w[23].x + w[24].x) / 2, (w[23].y + w[24].y) / 2, (w[23].z + w[24].z) / 2)
                XCTAssertLessThan(simd_length(hip), 0.05, "Bild \(i): Huefte nicht im Ursprung")
                if w[11].y < -0.2, w[12].y < -0.2, w[27].y > 0.3, (w[11].x - w[12].x) * (ls.x - rs.x) > 0 { worldOK += 1 }
                if i == 0 {
                    print("Welt Bild 0: lSh \(w[11]) rSh \(w[12]) lAn \(w[27]) nose \(w[0])")
                }
            }
            for h in f.hands {
                handsSeen += 1
                let dl = hypot(h.image[0].x - img[15].x, h.image[0].y - img[15].y)
                let dr = hypot(h.image[0].x - img[16].x, h.image[0].y - img[16].y)
                if min(dl, dr) < 0.1, (dl < dr) == (h.handedness == "Left") { chiralityOK += 1 }
                XCTAssertEqual(h.world.count, 21)
            }
        }
        let mean = times.reduce(0, +) / Double(times.count) * 1000
        print("Video a: Person in \(found)/\(frames.count), frontal \(frontal), links/rechts ok \(leftRightOK), "
            + "Welt \(worldCount) davon plausibel \(worldOK), Gesicht \(faces), Haende \(handsSeen) davon Seite passend "
            + "\(chiralityOK), Mittel \(String(format: "%.1f", mean)) ms (mit Haenden, Gesicht)")
        XCTAssertGreaterThanOrEqual(found, frames.count * 8 / 10)
        XCTAssertGreaterThan(frontal, 0)
        XCTAssertEqual(leftRightOK, frontal)
        XCTAssertGreaterThanOrEqual(worldOK, worldCount * 8 / 10)
        if handsSeen > 0 { XCTAssertGreaterThanOrEqual(chiralityOK * 10, handsSeen * 7) }
    }

    func testAsync3DCarriesWorld() throws {
        // Standardmodus: 3D auf eigener Warteschlange, die 2D-Bilder fuehren die letzte 3D-Pose weiter
        let frames = try Self.frames(video: "aufnahme_a.mp4", start: 15, count: 30)
        let detector = VisionPoseDetector(label: "async")
        var withWorld = 0
        for (i, jpeg) in frames.enumerated() {
            let f = detector.detectNow(jpeg: jpeg, stamp: Double(i) / 30, wantHands: false, wantFace: false)
            if i == 0 { detector.waitFor3D() }
            guard let img = f.image, let w = f.world else { continue }
            withWorld += 1
            XCTAssertLessThan(w[11].y, -0.2, "Bild \(i): linke Schulter nicht oben")
            XCTAssertGreaterThan(w[27].y, 0.3, "Bild \(i): Knoechel nicht unten")
            XCTAssertGreaterThan((w[11].x - w[12].x) * (img[11].x - img[12].x), 0, "Bild \(i): Seiten vertauscht")
        }
        print("Async 3D: Welt in \(withWorld)/\(frames.count) Bildern")
        XCTAssertGreaterThanOrEqual(withWorld, frames.count * 8 / 10)
    }

    func testPicksBodyMatching3D() throws {
        // aufnahme_a 0.5-5 s: 2D findet auch die Spiegelung im Fenster (rechts, groesser, sicherer), 3D nur
        // die echte Person am linken Rand. Bild- und Weltpunkte muessen von derselben Person kommen.
        let frames = try Self.frames(video: "aufnahme_a.mp4", start: 0.5, count: 30, step: 0.15)
        let detector = VisionPoseDetector(label: "match", options: .init(bodyPose3D: .everyFrame))
        var several = 0, checked = 0
        for (i, jpeg) in frames.enumerated() {
            let f = detector.detectNow(jpeg: jpeg, stamp: Double(i) * 0.15, wantHands: false, wantFace: false)
            // Vergleich direkt mit Vision
            let body2D = VNDetectHumanBodyPoseRequest(), body3D = VNDetectHumanBodyPose3DRequest()
            let decoded = try XCTUnwrap(VisionPoseDetector.decode(jpeg))
            try VNImageRequestHandler(cgImage: decoded.image, orientation: decoded.orientation).perform([body2D, body3D])
            if (body2D.results?.count ?? 0) > 1 { several += 1 }
            guard let img = f.image, f.world != nil, let obs = body3D.results?.first,
                  let ref = VisionMapping.imageReference(obs)
            else { continue }
            checked += 1
            let aspect = Double(f.width) / Double(f.height)
            // Dieselbe Person (die 3D-Pose verwechselt am Bildrand manchmal die Seiten)
            XCTAssertLessThan(VisionMapping.coreDistance(img, ref, aspect: aspect, allowSwap: true), VisionPoseDetector.match3DDistance,
                              "Bild \(i): 2D-Person passt nicht zur 3D-Person")
            let hips = [23, 24].filter { img[$0].visibility > 0 }.map { img[$0].x }
            XCTAssertLessThan(hips.reduce(0, +) / Double(max(hips.count, 1)), 0.45, "Bild \(i): Spiegelung gewaehlt")
        }
        print("Zuordnung 2D/3D: \(several) Bilder mit mehreren Personen, \(checked) mit Welt geprueft")
        XCTAssertGreaterThan(several, 0)
        XCTAssertGreaterThan(checked, 5)
    }

    func testWorldSurvivesClockJumpAndReset() throws {
        // Aufnahmezeit springt zurueck (Geraetezeit vor dem Uhrabgleich, danach Mac-Zeit): die Weltpunkte
        // muessen nach der naechsten 3D-Messung wieder kommen
        let frames = try Self.frames(video: "aufnahme_a.mp4", start: 15, count: 30)
        let detector = VisionPoseDetector(label: "jump")
        for i in 0 ..< 10 {
            _ = detector.detectNow(jpeg: frames[i], stamp: 5000 + Double(i) / 30, wantHands: false, wantFace: false)
            detector.waitFor3D()
        }
        var after = 0
        for i in 10 ..< 30 {
            let f = detector.detectNow(jpeg: frames[i], stamp: Double(i) / 30, wantHands: false, wantFace: false)
            detector.waitFor3D()
            if f.world != nil { after += 1 }
        }
        print("Nach Zeitsprung: Welt in \(after)/20 Bildern")
        XCTAssertGreaterThanOrEqual(after, 15)

        // reset(): eine laufende Erkennung liefert nichts mehr ab
        let results = Counter()
        detector.submit(jpeg: frames[0], stamp: 1, wantHands: false, wantFace: false) { _ in results.add() }
        detector.reset()
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertEqual(results.value, 0)
        let done = expectation(description: "nach reset")
        detector.submit(jpeg: frames[1], stamp: 2, wantHands: false, wantFace: false) { _ in done.fulfill() }
        wait(for: [done], timeout: 10)
    }

    func testHandsAndFaceOnVideo() throws {
        // Haende: kein Fingerpunkt mehr auf dem Handgelenk. Gesicht: auch in der Ferne (Kopfausschnitt),
        // und immer das der getrackten Person (Nase im vergroesserten Gesichtsrahmen).
        let frames = try Self.frames(video: "aufnahme_a.mp4", start: 12, count: 29, step: 0.5)
        let detector = VisionPoseDetector(label: "hands", options: .init(bodyPose3D: .off))
        var hands = 0, collapsed = 0, withPerson = 0, faces = 0, headSure = 0
        for (i, jpeg) in frames.enumerated() {
            let f = detector.detectNow(jpeg: jpeg, stamp: Double(i) * 0.5, wantHands: true, wantFace: true)
            for h in f.hands {
                hands += 1
                XCTAssertEqual(h.image.count, 21)
                collapsed += (1 ..< 21).filter { h.image[$0].x == h.image[0].x && h.image[$0].y == h.image[0].y }.count
                XCTAssertFalse(h.world.contains { $0.x.isNaN || $0.y.isNaN })
            }
            guard let img = f.image else { continue }
            withPerson += 1
            if img[0].visibility >= 0.5, img[7].visibility >= 0.5, img[8].visibility >= 0.5 { headSure += 1 }
            if f.face != nil { faces += 1 }
        }
        print("Video a 12-26 s: Haende \(hands), Punkte auf dem Handgelenk \(collapsed); Person \(withPerson), "
            + "Kopf sicher \(headSure), Gesicht \(faces)")
        XCTAssertEqual(collapsed, 0)
        XCTAssertGreaterThan(hands, 0)
        XCTAssertGreaterThanOrEqual(faces, headSure * 8 / 10)
    }

    func testFaceSignsAgainstBody() throws {
        // Vorzeichen von yaw und roll gegen die Koerperpunkte im Bild (siehe VisionMapping.facePose).
        // yaw: ist nur ein Ohr sichtbar, schaut die Person zur Seite dieses Ohrs weg (linkes Ohr weg =
        // Kopf zur linken Seite gedreht = Avatar-Blick nach +x); sonst Nase gegenueber der Ohrmitte.
        // roll: Augenlinie im Bild.
        var frames = try Self.frames(video: "aufnahme_a.mp4", start: 12, count: 62, step: 0.5)
        frames += try Self.frames(video: "aufnahme_b.mp4", start: 12, count: 62, step: 0.5)
        let detector = VisionPoseDetector(label: "face", options: .init(bodyPose3D: .off))
        var yawAgree = 0, yawTotal = 0, rollAgree = 0, rollTotal = 0
        var pitchPairs: [(look: Double, nose: Double)] = []
        for (i, jpeg) in frames.enumerated() {
            let f = detector.detectNow(jpeg: jpeg, stamp: Double(i), wantHands: false, wantFace: true)
            guard let img = f.image, let face = f.face, img[0].visibility > 0.3 else { continue }
            if img[7].visibility > 0.3, img[8].visibility > 0.3 {
                // Nase unter der Ohrlinie (Bild-y nach unten) gegen Blick nach unten (look.y < 0)
                let span = hypot(img[7].x - img[8].x, img[7].y - img[8].y)
                let q0 = simd_quatd(ix: face.q[0], iy: face.q[1], iz: face.q[2], r: face.q[3])
                pitchPairs.append((q0.act(SIMD3(0, 0, 1)).y, (img[0].y - (img[7].y + img[8].y) / 2) / max(span, 1e-3)))
            }
            let q = simd_quatd(ix: face.q[0], iy: face.q[1], iz: face.q[2], r: face.q[3])
            let look = q.act(SIMD3(0, 0, 1))
            let lEar = img[7].visibility > 0.3, rEar = img[8].visibility > 0.3
            var turnedLeft: Bool?
            if lEar != rEar {
                turnedLeft = rEar
            } else if lEar && rEar {
                let earMid = (img[7].x + img[8].x) / 2
                let offset = (img[0].x - earMid) / max(abs(img[7].x - img[8].x), 1e-3)
                // frontal: linkes Ohr rechts im Bild; Nase nach rechts = Kopf zur linken Seite
                if abs(offset) > 0.2, img[7].x > img[8].x { turnedLeft = offset > 0 }
            }
            if let turnedLeft, abs(look.x) > 0.1 {
                yawTotal += 1
                if turnedLeft == (look.x > 0) { yawAgree += 1 }
            }
            // Neigung aus der Augenlinie (Bild-y nach unten); frontal liegt das linke Auge rechts im Bild
            let le = img[2], re = img[5]
            if le.visibility > 0.5, re.visibility > 0.5, le.x > re.x {
                let tilt = atan2((le.y - re.y) * Double(f.height), (le.x - re.x) * Double(f.width))
                let side = q.act(SIMD3(1, 0, 0))
                if abs(tilt) > 0.1, abs(side.y) > 0.05 {
                    rollTotal += 1
                    // linkes Auge hoeher (tilt < 0) <=> Avatar-x zeigt nach oben
                    if (tilt < 0) == (side.y > 0) { rollAgree += 1 }
                }
            }
        }
        // pitch: Streuung im Video zu klein fuer eine Korrelation; im Mittel filmt die Kamera von unten
        // (Nase ueber der Ohrlinie), dann muss auch der Avatar-Blick im Mittel nach oben gehen.
        let meanLook = pitchPairs.map(\.look).reduce(0, +) / Double(max(pitchPairs.count, 1))
        let meanNose = pitchPairs.map(\.nose).reduce(0, +) / Double(max(pitchPairs.count, 1))
        print("Gesicht: yaw stimmt \(yawAgree)/\(yawTotal), roll stimmt \(rollAgree)/\(rollTotal), "
            + "pitch im Mittel: Blick-y \(String(format: "%.2f", meanLook)), Nase unter Ohrlinie \(String(format: "%.2f", meanNose))")
        if pitchPairs.count >= 5, abs(meanNose) > 0.05 { XCTAssertEqual(meanLook > 0, meanNose < 0, "pitch-Vorzeichen") }
        XCTAssertGreaterThanOrEqual(yawTotal, 5)
        XCTAssertGreaterThanOrEqual(yawAgree * 10, yawTotal * 8)
        if rollTotal >= 5 { XCTAssertGreaterThanOrEqual(rollAgree * 10, rollTotal * 7) }
    }

    func testBenchmark() throws {
        let a = try Self.frames(video: "aufnahme_a.mp4", start: 15, count: 30)
        let b = try Self.frames(video: "aufnahme_b.mp4", start: 15, count: 30)
        func measure(_ name: String, options: VisionPoseDetector.Options, hands: Bool, face: Bool) -> Double {
            let d = VisionPoseDetector(label: name, options: options)
            _ = d.detectNow(jpeg: a[0], stamp: 0, wantHands: hands, wantFace: face) // Modelle laden
            let t0 = CFAbsoluteTimeGetCurrent()
            for (i, jpeg) in a.enumerated() { _ = d.detectNow(jpeg: jpeg, stamp: Double(i), wantHands: hands, wantFace: face) }
            let ms = (CFAbsoluteTimeGetCurrent() - t0) / Double(a.count) * 1000
            print("Benchmark \(name): \(String(format: "%.1f", ms)) ms pro Bild")
            return ms
        }
        _ = measure("nur 2D", options: .init(bodyPose3D: .off), hands: false, face: false)
        _ = measure("nur 2D +Haende+Gesicht", options: .init(bodyPose3D: .off), hands: true, face: true)
        _ = measure("2D+3D in jedem Bild", options: .init(bodyPose3D: .everyFrame), hands: false, face: false)
        _ = measure("2D+3D in jedem Bild +Haende+Gesicht", options: .init(bodyPose3D: .everyFrame), hands: true, face: true)
        _ = measure("3D jedes 3. Bild +Haende+Gesicht", options: .init(bodyPose3D: .everyNth(3)), hands: true, face: true)
        _ = measure("Standard (3D parallel) ohne Haende/Gesicht", options: .init(), hands: false, face: false)
        _ = measure("Standard (3D parallel) +Haende+Gesicht", options: .init(), hands: true, face: true)

        // Zwei Detektoren parallel auf zwei Videos
        for (label, hands) in [("ohne Haende/Gesicht", false), ("mit Haenden/Gesicht", true)] {
            let da = VisionPoseDetector(label: "pa"), db = VisionPoseDetector(label: "pb")
            _ = da.detectNow(jpeg: a[0], stamp: 0, wantHands: hands, wantFace: hands)
            _ = db.detectNow(jpeg: b[0], stamp: 0, wantHands: hands, wantFace: hands)
            let t0 = CFAbsoluteTimeGetCurrent()
            DispatchQueue.concurrentPerform(iterations: 2) { k in
                let (d, frames) = k == 0 ? (da, a) : (db, b)
                for (i, jpeg) in frames.enumerated() { _ = d.detectNow(jpeg: jpeg, stamp: Double(i), wantHands: hands, wantFace: hands) }
            }
            let total = CFAbsoluteTimeGetCurrent() - t0
            let fps = Double(a.count + b.count) / total
            print("Parallel 2 Kameras \(label): \(String(format: "%.1f", fps)) Bilder/s gesamt, "
                + "\(String(format: "%.1f", fps / 2)) pro Kamera")
        }
    }

    // MARK: - Hilfen

    /** JPEGs aus einem Testvideo (Sekunde `start`, Abstand `step`), sonst XCTSkip */
    static func frames(video: String, start: Double, count: Int, step: Double = 1.0 / 30) throws -> [Data] {
        let url = captures.appendingPathComponent(video)
        guard FileManager.default.fileExists(atPath: url.path) else { throw XCTSkip("Testvideo fehlt: \(url.path)") }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        var out: [Data] = []
        for i in 0 ..< count {
            let time = CMTime(seconds: start + Double(i) * step, preferredTimescale: 600)
            let cg = try generator.copyCGImage(at: time, actualTime: nil)
            out.append(try jpeg(cg))
        }
        return out
    }

    static func jpeg(_ image: CGImage) throws -> Data {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw XCTSkip("JPEG-Encoder fehlt")
        }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        CGImageDestinationFinalize(dest)
        return data as Data
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func add() { lock.lock(); n += 1; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return n }
}
