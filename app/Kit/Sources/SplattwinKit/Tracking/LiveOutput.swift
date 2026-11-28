import Foundation

// Vom TrackFrame zum Livebild fuer die Buehne, wie apply() und sender.send in
// web/src/pages/tracking/main.ts: Punkte (gefiltert oder roh), Haende, Hoehe der Huefte, Kopf und
// Position am Boden relativ zum Bezugspunkt, hoechstens so schnell wie ein Mensch rennt.

/** Was die Seite tracking.html per Haekchen einstellt. */
public struct LiveOutputSettings: Equatable, Sendable, Codable {
    /** gefilterte Punkte senden (Haekchen "Kalman-Filter"), sonst die Messung */
    public var useFilter: Bool
    /** Hoehe der Huefte mitsenden (in die Knie gehen) */
    public var height: Bool
    /** Kopf und Mund mitsenden */
    public var face: Bool
    /** nur Oberkoerper: Figur bleibt an ihrem Platz */
    public var upper: Bool
    /** Bewegung im Raum */
    public var move: Bool
    /** Figur spiegeln */
    public var mirror: Bool

    public init(useFilter: Bool = true, height: Bool = true, face: Bool = true, upper: Bool = false,
                move: Bool = true, mirror: Bool = false) {
        self.useFilter = useFilter
        self.height = height
        self.face = face
        self.upper = upper
        self.move = move
        self.mirror = mirror
    }
}

/** Baut pro TrackFrame ein LiveFrameInput und merkt sich die Position der Figur am Boden. */
public final class LiveFrameBuilder {
    /** Figur im Raum: hoechstens so schnell wie ein Mensch rennt (m/s). Beim Wechsel zwischen einer und
     *  zwei Kameras wird neu eingemittet; die Figur gleitet dann hinueber statt zu springen. */
    public static let maxRoamSpeed = 3.0

    /** Position am Boden (x, z) in m */
    public private(set) var pos = SIMD2<Double>(0, 0)
    private var lastApply: Double?

    public init() {}

    public func reset() {
        pos = .zero
        lastApply = nil
    }

    /** now in ms (wird auch als t gesendet). */
    public func make(_ f: TrackFrame, now: Double, settings s: LiveOutputSettings) -> LiveFrameInput {
        let dt: Double? = lastApply.map { min((now - $0) / 1000, 0.1) }
        lastApply = now
        let pts = s.useFilter ? f.filtered : f.raw
        let hands = s.useFilter ? f.filteredHands : f.rawHands
        let height = s.height ? f.height : nil
        let face = s.face ? f.face : nil
        let r = s.useFilter ? f.root : f.rawRoot
        // Nur Oberkoerper: Die Position im Raum haengt an der Huefte, also bleibt die Figur stehen.
        if s.upper || !s.move {
            pos = .zero
        } else if let r, let origin = f.origin {
            let step = s.useFilter && dt != nil && dt! != 0 ? Self.maxRoamSpeed * dt! : Double.infinity
            pos.x = approach(pos.x, r.x - origin.x, step)
            pos.y = approach(pos.y, r.z - origin.z, step)
        }
        return LiveFrameInput(t: now, upper: s.upper, mirror: s.mirror, pos: pos, height: height,
                              pts: pts, hands: LiveHands(left: hands.left?.map { Optional($0) }, right: hands.right?.map { Optional($0) }), face: face)
    }
}

private func approach(_ from: Double, _ to: Double, _ maxStep: Double) -> Double {
    from + max(-maxStep, min(maxStep, to - from))
}
