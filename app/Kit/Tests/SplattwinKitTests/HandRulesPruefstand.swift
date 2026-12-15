import Foundation
import XCTest
@testable import SplattwinKit

// Pruefstand fuer die Regeln der Haende (HandRules) auf einer echten Aufnahme: die Livebilder aus
// GvhmrVergleichAufnahme (data/gvhmr/vergleich/aufnahme.json, Koerper von MediaPipe, ohne Handregeln) Bild fuer
// Bild durch HandRules. Zaehlt vorher und nachher, was die Regeln verbieten (HandCheck), und schreibt
// data/gvhmr/vergleich/haende.json fuer das Vergleichsvideo (scripts/gvhmr-stream/roboter_video.py):
// links ohne, rechts mit den Regeln. Laeuft nur, wenn die Aufnahme da ist.
final class HandRulesPruefstand: XCTestCase {
    func testAufnahme() throws {
        let root = GvhmrLiveTests.root
        let url = root.appendingPathComponent("data/gvhmr/vergleich/aufnahme.json")
        guard let data = try? Data(contentsOf: url),
              var rec = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let frames = rec["mediapipe"] as? [[String: Any]] else {
            throw XCTSkip("Aufnahme fehlt: \(url.path) (GvhmrVergleichAufnahme)")
        }
        let rules = HandRules()
        var before = HandCheck(), after = HandCheck()
        var report = LimitReport()
        var withRules: [[String: Any]] = []
        var handsSeen = 0, handsShown = 0
        for (i, entry) in frames.enumerated() {
            guard let b64 = entry["b64"] as? String, let bytes = Data(base64Encoded: b64) else { continue }
            var f = try LiveProtocol.decode(bytes)
            var body: [Vec3?]? = f.pts
            var hands = HandPair<[Vec3]>(left: full(f.hands.left), right: full(f.hands.right))
            handsSeen += (hands.left == nil ? 0 : 1) + (hands.right == nil ? 0 : 1)
            before.count(body: body, hands: hands)
            rules.apply(body: &body, hands: &hands, report: &report)
            after.count(body: body, hands: hands)
            handsShown += (hands.left == nil ? 0 : 1) + (hands.right == nil ? 0 : 1)
            f.pts = body ?? f.pts
            f.hands = LiveHands(left: hands.left, right: hands.right)
            withRules.append(["time": entry["time"] as Any, "b64": LiveProtocol.encode(f).base64EncodedString(), "frame": i])
        }
        print("""
        Handregeln auf \(frames.count) Bildern, \(handsSeen) Haende, davon \(handsShown) mit Fingern (sonst neutral):
          Gelenke ausserhalb der Grenzen: vorher \(before.joints), nachher \(after.joints)
          Hand in Rumpf oder Kopf:        vorher \(before.inside), nachher \(after.inside)
          Haende ineinander:              vorher \(before.overlap), nachher \(after.overlap)
          Eingriffe: \(report.fingers) Fingergelenke, \(report.handsPushed) Haende verschoben
        """)
        rec["gvhmr"] = withRules
        rec["gvhmr_image"] = [[String: Any]]()
        let out = root.appendingPathComponent("data/gvhmr/vergleich/haende.json")
        try JSONSerialization.data(withJSONObject: rec).write(to: out)
        XCTAssertLessThanOrEqual(after.joints, before.joints)
        XCTAssertLessThanOrEqual(after.inside, before.inside)
        XCTAssertLessThanOrEqual(after.overlap, before.overlap)
    }

    private func full(_ h: [SIMD3<Double>?]?) -> [Vec3]? {
        guard let h, h.count == 21, h.allSatisfy({ $0 != nil }) else { return nil }
        return h.map { $0! }
    }
}
