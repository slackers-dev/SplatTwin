import Foundation
import XCTest
@testable import SplattwinKit

/// Livebild Version 2: gleiche Bytes wie web/src/live/protocol.ts und Senden an den laufenden Server.
final class LiveSenderTests: XCTestCase {
    private static let tests = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    private static let repo = tests.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    // MARK: Fixture aus fixtures-gen/live.ts

    private struct Fixture: Decodable {
        let cases: [Case]
        struct Case: Decodable {
            let name: String
            let input: Input
            let base64: String
        }
    }

    /// Eingabe im JSON-Format von FrameInput / contracts/live-frame
    private struct Input: Decodable {
        let t: Double
        let upper: Bool
        let mirror: Bool
        let pos: [Double]
        let height: Double?
        let pts: [[Double]?]
        let hands: Hands
        let face: FacePose?
        struct Hands: Decodable {
            let Left: [[Double]?]?
            let Right: [[Double]?]?
        }

        var frame: LiveFrameInput {
            func vec(_ p: [Double]?) -> SIMD3<Double>? { p.map { SIMD3($0[0], $0[1], $0[2]) } }
            return LiveFrameInput(t: t, upper: upper, mirror: mirror, pos: SIMD2(pos[0], pos[1]), height: height,
                                  pts: pts.map(vec), hands: LiveHands(left: hands.Left?.map(vec), right: hands.Right?.map(vec)),
                                  face: face)
        }
    }

    private func fixture() throws -> Fixture {
        let url = Self.tests.appendingPathComponent("fixtures-gen/live-frames.json")
        return try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
    }

    func testEncodeMatchesTypeScriptBytes() throws {
        let cases = try fixture().cases
        XCTAssertGreaterThanOrEqual(cases.count, 6)
        for c in cases {
            let expected = try XCTUnwrap(Data(base64Encoded: c.base64), c.name)
            let bytes = LiveProtocol.encode(c.input.frame)
            XCTAssertEqual(bytes, expected, "Bild \(c.name) weicht von protocol.ts ab")
            // Rueckweg: decode und erneut kodieren ergibt dieselben Bytes
            XCTAssertEqual(LiveProtocol.encode(try LiveProtocol.decode(bytes)), expected, c.name)
        }
    }

    func testContractExampleRoundTrip() throws {
        let data = try Data(contentsOf: Self.repo.appendingPathComponent("contracts/examples/live-frame.json"))
        let input = try JSONDecoder().decode(Input.self, from: data).frame
        let bytes = LiveProtocol.encode(input)
        // 17 Gelenke, davon im Beispiel 0, 7, 8, 11..16, 23, 24 vorhanden; rechte Hand; Gesicht
        XCTAssertEqual(bytes.count, 16 + 11 * 6 + 21 * 6 + 9)
        let back = try LiveProtocol.decode(bytes)
        XCTAssertEqual(back.t, 12346)
        XCTAssertFalse(back.upper)
        XCTAssertEqual(back.pos.x, 0.1, accuracy: 1e-9)
        XCTAssertEqual(back.pos.y, -0.3, accuracy: 1e-9)
        XCTAssertEqual(back.height ?? 0, -0.25, accuracy: 1e-9)
        XCTAssertEqual(back.pts.count, 33)
        for i in 0..<33 {
            let original = input.pts[i]
            if LiveProtocol.body.contains(i), let original {
                let p = try XCTUnwrap(back.pts[i])
                for k in 0..<3 { XCTAssertEqual(p[k], original[k], accuracy: 0.00005) }
            } else {
                XCTAssertNil(back.pts[i], "Gelenk \(i) wird nicht uebertragen")
            }
        }
        XCTAssertNil(back.hands.left)
        XCTAssertEqual(back.hands.right?.count, 21)
        XCTAssertEqual(back.face?.q[1] ?? 0, 0.2588, accuracy: 1e-4)
        XCTAssertEqual(back.face?.jaw ?? 0, 0.4, accuracy: 1 / 255)
    }

    func testDecodeSkipsSlotByteAndRejectsGarbage() throws {
        let frame = LiveFrameInput(t: 42, pts: [SIMD3(0.1, 0.2, 0.3)])
        var stage = Data([1])
        stage.append(LiveProtocol.encode(frame))
        let back = try LiveProtocol.decode(stage, offset: 1)
        XCTAssertEqual(back.t, 42)
        XCTAssertEqual(back.pts[0]?.y ?? 0, 0.2, accuracy: 1e-9)
        XCTAssertThrowsError(try LiveProtocol.decode(Data([1, 0, 0])))
        XCTAssertThrowsError(try LiveProtocol.decode(Data([3] + [UInt8](repeating: 0, count: 15))))
        // Maske verspricht ein Gelenk, die Daten fehlen
        XCTAssertThrowsError(try LiveProtocol.decode(Data([2, 0] + [UInt8](repeating: 0, count: 10) + [1, 0, 0, 0])))
    }

    func testRoundingAndSpecialValuesLikeJavaScript() {
        XCTAssertEqual(LiveProtocol.jsRound(-2.5), -2)
        XCTAssertEqual(LiveProtocol.jsRound(2.5), 3)
        XCTAssertEqual(LiveProtocol.jsRound(-0.5), 0)
        XCTAssertEqual(LiveProtocol.int16(.nan), 0)
        XCTAssertEqual(LiveProtocol.int16(.infinity), 32767)
        XCTAssertEqual(LiveProtocol.int16(-1e9), -32767)
        XCTAssertEqual(LiveProtocol.uint32(-1), 4294967295)
        XCTAssertEqual(LiveProtocol.uint32(.nan), 0)
        // NaN-Hoehe = unbekannt, NaN im Gesicht = ohne Gesicht
        let bytes = LiveProtocol.encode(LiveFrameInput(t: 0, height: .nan, face: FacePose(q: [0, .nan, 0, 1], jaw: 0)))
        XCTAssertEqual(bytes, Data([2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0x80, 0, 0, 0, 0]))
        // Mund: NaN wird 0 wie setUint8(NaN) in JS (nicht 255), Grenzen wie Math.min/max
        func jawByte(_ jaw: Double) -> UInt8? {
            LiveProtocol.encode(LiveFrameInput(t: 0, face: FacePose(q: [0, 0, 0, 1], jaw: jaw))).last
        }
        XCTAssertEqual(jawByte(.nan), 0)
        XCTAssertEqual(jawByte(.infinity), 255)
        XCTAssertEqual(jawByte(-.infinity), 0)
        XCTAssertEqual(jawByte(-0.5), 0)
        XCTAssertEqual(jawByte(0.5), 128)
        XCTAssertEqual(jawByte(2), 255)
    }

    func testStageMetaJsonLikeBrowser() {
        XCTAssertEqual(StageMeta(name: "Kev", run: "scan-1209").json, #"{"name":"Kev","run":"scan-1209"}"#)
        XCTAssertEqual(StageMeta(name: "Zoë/Ü", run: "").json, #"{"name":"Zoë/Ü","run":""}"#)
    }

    func testStageMetaSanitizedLikeServerContract() {
        // Rand weg wie trim() im Browser, nur Leerzeichen = leer (Buehne zeigt «Platz A»)
        XCTAssertEqual(StageMeta(name: "  Kev \n", run: "scan-1209").sanitized, StageMeta(name: "Kev", run: "scan-1209"))
        XCTAssertEqual(StageMeta(name: "   ").sanitized.name, "")
        // 24 Codepunkte, nicht 24 Zeichen: Familien-Emoji hat 7 Codepunkte, angefangene Folgen fallen weg
        let family = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}\u{200D}\u{1F466}"
        let name = StageMeta(name: String(repeating: family, count: 5)).sanitized.name
        XCTAssertEqual(name, String(repeating: family, count: 3))
        XCTAssertEqual(StageMeta(name: String(repeating: "ü", count: 30)).sanitized.name.unicodeScalars.count, 24)
        XCTAssertEqual(StageMeta(name: "Zoë/Ü").sanitized.name, "Zoë/Ü")
        // Lauf: Muster ^[\w-]*$ und hoechstens 60, sonst leer statt still abgelehnt
        XCTAssertTrue(StageMeta.isValidRun(""))
        XCTAssertTrue(StageMeta.isValidRun("scan-2101_a"))
        XCTAssertTrue(StageMeta.isValidRun(String(repeating: "a", count: 60)))
        XCTAssertFalse(StageMeta.isValidRun(String(repeating: "a", count: 61)))
        XCTAssertFalse(StageMeta.isValidRun("lauf 2"))
        XCTAssertFalse(StageMeta.isValidRun("test.v2"))
        XCTAssertFalse(StageMeta.isValidRun("../x"))
        XCTAssertEqual(StageMeta(name: "Kev", run: "lauf 2").sanitized.run, "")
    }

    func testSendURL() {
        let url = { LiveSender.sendURL(server: URL(string: $0)!, slot: $1)?.absoluteString }
        XCTAssertEqual(url("http://127.0.0.1:8931", .b), "ws://127.0.0.1:8931/ws/send?slot=B")
        XCTAssertEqual(url("https://example.org/", .a), "wss://example.org/ws/send?slot=A")
        XCTAssertEqual(url("ws://localhost:9000", .a), "ws://localhost:9000/ws/send?slot=A")
    }

    func testNotConnectedSkipsWithoutCounting() {
        let sender = LiveSender(server: URL(string: "http://127.0.0.1:1")!)
        XCTAssertFalse(sender.send(LiveFrameInput(t: 0)))
        XCTAssertEqual(sender.skipped, 0)
        XCTAssertFalse(sender.isRunning)
    }

    func testReconnectsAfterFailure() async throws {
        let statuses = Statuses()
        // Port 9 (discard) ist lokal zu: Verbindung scheitert sofort
        let sender = LiveSender(server: URL(string: "http://127.0.0.1:9")!, status: { statuses.add($0) })
        sender.start(slot: .a)
        defer { sender.stop() }
        let end = Date().addingTimeInterval(5)
        while statuses.all.filter({ $0 == "verbinde …" }).count < 2 {
            if Date() > end { return XCTFail("kein neuer Versuch, Status: \(statuses.all)") }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertTrue(statuses.all.contains("Verbindung weg, verbinde neu …"))
        XCTAssertFalse(sender.isConnected)
    }

    func testLoginRequestAndLocalServer() throws {
        let request = try XCTUnwrap(LiveSender.loginRequest(server: URL(string: "https://present.example.org/")!, slot: .b, password: "geheim"))
        XCTAssertEqual(request.url?.absoluteString, "https://present.example.org/api/login")
        XCTAssertEqual(request.httpMethod, "POST")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(request.httpBody)) as? [String: String])
        XCTAssertEqual(body, ["slot": "B", "password": "geheim"])
        XCTAssertTrue(LiveSender.isLocal(URL(string: "http://127.0.0.1:8931")!))
        XCTAssertTrue(LiveSender.isLocal(URL(string: "http://localhost:8931")!))
        XCTAssertFalse(LiveSender.isLocal(URL(string: "http://present.localhost:8931")!))
        XCTAssertFalse(LiveSender.isLocal(URL(string: "https://present.example.org")!))
    }

    /// Anmeldung als Presenter gegen einen echten Server, wie von einem anderen Mac aus. Vorher starten:
    ///   SPLATTWIN_PW_B=geheim uv run splattwin serve 8941
    /// und den Test mit SPLATTWIN_PRESENTER_TEST=1 laufen lassen. Sendet nichts auf die Buehne.
    func testPresenterLoginThroughRunningServer() async throws {
        guard ProcessInfo.processInfo.environment["SPLATTWIN_PRESENTER_TEST"] == "1" else {
            throw XCTSkip("braucht einen Server mit bekanntem Passwort auf Port 8941, nur mit SPLATTWIN_PRESENTER_TEST=1")
        }
        let server = URL(string: "http://present.localhost:8941")!
        func wait(_ sender: LiveSender, _ done: () -> Bool) async throws {
            let end = Date().addingTimeInterval(6)
            while !done() {
                if Date() > end { return XCTFail("Zeit abgelaufen, Status: \(sender.statusText)") }
                try await Task.sleep(nanoseconds: 20_000_000)
            }
        }
        // Ohne Passwort weist der Server ab: die Adresse ist nicht dieser Rechner.
        let anonymous = LiveSender(server: server)
        anonymous.start(slot: .b)
        try await wait(anonymous) { anonymous.statusText.hasPrefix("Server lehnt ab") }
        anonymous.stop()
        // Falsches Passwort: abgelehnt, kein weiterer Versuch.
        let wrong = LiveSender(server: server)
        wrong.password = "falsch"
        wrong.start(slot: .b)
        try await wait(wrong) { wrong.statusText.hasPrefix("Anmeldung abgelehnt") }
        XCTAssertFalse(wrong.isConnected)
        // Richtiges Passwort (auch nachtraeglich eingetragen): verbunden, der Server nennt den Platz.
        wrong.password = "geheim"
        try await wait(wrong) { wrong.isConnected && wrong.assignedSlot == .b }
        wrong.stop()
    }

    // MARK: gegen den laufenden Server

    private func serverRunning() async -> Bool {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:8931/api/info")!)
        request.timeoutInterval = 1
        guard let (_, response) = try? await URLSession.shared.data(for: request) else { return false }
        return (response as? HTTPURLResponse)?.statusCode == 200
    }

    /// Sendet einige Bilder an Platz B ohne Name und Lauf (seats.json bleibt unberuehrt) und prueft ueber
    /// /ws/stage, dass der Server sie weitergibt. Danach gilt Platz B nach 2 s wieder als leer.
    /// Nur mit SPLATTWIN_LIVE_TEST=1: Sonst springt bei einer Vorfuehrung der Avatar auf Platz B in die Testpose.
    func testSendsFramesThroughRunningServer() async throws {
        guard ProcessInfo.processInfo.environment["SPLATTWIN_LIVE_TEST"] == "1" else {
            throw XCTSkip("sendet auf die echte Buehne (Platz B), nur mit SPLATTWIN_LIVE_TEST=1")
        }
        guard await serverRunning() else { throw XCTSkip("Server auf 127.0.0.1:8931 laeuft nicht") }

        let stage = URLSession.shared.webSocketTask(with: URL(string: "ws://127.0.0.1:8931/ws/stage")!)
        stage.resume()
        defer { stage.cancel(with: .normalClosure, reason: nil) }

        let statuses = Statuses()
        let sender = LiveSender(status: { statuses.add($0) })
        sender.start(slot: .b)
        defer { sender.stop() }

        let end = Date().addingTimeInterval(5)
        while !sender.isConnected {
            if Date() > end { return XCTFail("keine Verbindung zu /ws/send, Status: \(sender.statusText)") }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertTrue(statuses.all.contains("verbinde …"))
        XCTAssertTrue(statuses.all.contains("verbunden"))

        // Bilder senden, bis die Buehne eines mit unserer Marke (t) von Platz B bekommt
        let marker = Double(900_000 + Int.random(in: 0..<90_000))
        let pts: [SIMD3<Double>?] = (0..<33).map { i in LiveProtocol.body.contains(i) ? SIMD3(0.01 * Double(i), 0.5, -0.1) : nil }
        let frame = LiveFrameInput(t: marker, pos: SIMD2(0.2, -0.4), height: -0.05, pts: pts,
                                   face: FacePose(q: [0, 0, 0, 1], jaw: 0.3))
        let sending = Task {
            for k in 0..<60 where !Task.isCancelled {
                var f = frame
                f.t = marker + Double(k)
                sender.send(f)
                try? await Task.sleep(nanoseconds: 33_000_000)
            }
        }
        defer { sending.cancel() }

        var received: LiveFrameInput?
        let deadline = Date().addingTimeInterval(5)
        while received == nil, Date() < deadline {
            let message = try await stage.receive()
            guard case .data(let data) = message, data.first == UInt8(LiveSlot.b.index) else { continue }
            let decoded = try LiveProtocol.decode(data, offset: 1)
            if decoded.t >= marker, decoded.t < marker + 60 { received = decoded }
        }
        let got = try XCTUnwrap(received, "Buehne hat kein Bild von Platz B bekommen")
        XCTAssertEqual(got.pos.x, 0.2, accuracy: 1e-9)
        XCTAssertEqual(got.height ?? 0, -0.05, accuracy: 1e-9)
        XCTAssertEqual(got.pts[13]?.x ?? 0, 0.13, accuracy: 1e-4)
        XCTAssertEqual(got.face?.jaw ?? 0, 0.3, accuracy: 1 / 255)
        XCTAssertEqual(sender.skipped, 0)
        // hello: lokal bestimmt die App den Platz selbst
        XCTAssertEqual(sender.assignedSlot, .b)

        sending.cancel()
        sender.stop()
        XCTAssertFalse(sender.isConnected)
    }
}

private final class Statuses: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    func add(_ s: String) { lock.withLock { items.append(s) } }
    var all: [String] { lock.withLock { items } }
}
