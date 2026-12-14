import Foundation

// Binaerformat fuer ein Bild des Live-Trackings, Port von web/src/live/protocol.ts (Byte fuer Byte gleich,
// geprueft mit der Golden-Fixture aus app/Kit/Tests/fixtures-gen/live.ts). contracts/live-frame beschreibt
// das entpackte Bild.
//
//   u8  Version (2)
//   u8  Flags: 1 = nur Oberkoerper, 2 = gespiegelt, 4 = linke Hand dabei, 8 = rechte Hand dabei,
//       16 = Gesicht dabei, 32 = Gelenkwinkel dabei, 64 / 128 = Fingerwinkel links / rechts dabei
//   u32 Zeit beim Sender in ms (fuer die Interpolation)
//   i16 x, i16 z  Position am Boden in mm
//   i16 Hoehe der Huefte relativ zum Stehen in mm (-32768 = unbekannt)
//   u32 Maske: welche der 17 Koerpergelenke (BODY) vorhanden sind
//   je vorhandenes Gelenk 3 x i16 in 0,1 mm (reicht fuer +-3,2 m um die Huefte)
//   je vorhandene Hand 21 x 3 x i16 in 0,1 mm
//   Gesicht (falls dabei): Kopfdrehung 4 x i16 (Quaternion x 32767), u8 Mund offen (x 255)
//   Gelenkwinkel (falls dabei, nur mit GVHMR): 22 x 4 x i16, Quaternion x 32767 je Gelenk von SMPL-X
//   Fingerwinkel je Hand (falls dabei, nur mit WiLoR): 16 x 4 x i16, Handgelenk und 15 Fingerglieder
// Little Endian. Der Server prueft nur die Laenge (server/stage.py: frame_ok).

/** Platz auf der Buehne. */
public enum LiveSlot: String, CaseIterable, Codable, Sendable {
    case a = "A"
    case b = "B"

    /** Byte vor einem Bild auf /ws/stage (0 = A, 1 = B) */
    public var index: Int { self == .a ? 0 : 1 }
}

/** Haende fuer den Avatar: je 21 Punkte oder nil, Left/Right aus Sicht der Person (core/hands.ts). */
public struct LiveHands: Equatable, Sendable {
    public var left: [SIMD3<Double>?]?
    public var right: [SIMD3<Double>?]?

    public init(left: [SIMD3<Double>?]? = nil, right: [SIMD3<Double>?]? = nil) {
        self.left = left
        self.right = right
    }
}

/** Ein Bild fuer die Buehne (contracts/live-frame), Koordinaten in Avatar-Achsen (three.js, Meter,
 *  relativ zur Huefte). Eingabe fuer encode und Ergebnis von decode. */
public struct LiveFrameInput: Equatable, Sendable {
    /** Zeit beim Sender in ms */
    public var t: Double
    /** nur Oberkoerper: Huefte und Beine stehen still */
    public var upper: Bool
    public var mirror: Bool
    /** Position am Boden (x, z) in Metern */
    public var pos: SIMD2<Double>
    /** Hoehe der Huefte relativ zum Stehen in Metern, nil = unbekannt */
    public var height: Double?
    /** 33 Gelenke wie MediaPipe Pose, nil = unbekannt (kuerzer erlaubt: fehlende sind unbekannt) */
    public var pts: [SIMD3<Double>?]
    public var hands: LiveHands
    /** Kopf und Mund, nil ohne Gesicht */
    public var face: FacePose?
    /** Gelenkwinkel von SMPL-X (22 Quaternionen x, y, z, w in Avatar-Achsen), nur mit GVHMR */
    public var rot: [SIMD4<Double>]?
    /** Fingerwinkel aus MANO je Hand (16 Quaternionen: Handgelenk, 15 Fingerglieder), nur mit WiLoR */
    public var handRot: LiveHandRot?

    public init(t: Double, upper: Bool = false, mirror: Bool = false, pos: SIMD2<Double> = .zero,
                height: Double? = nil, pts: [SIMD3<Double>?] = [], hands: LiveHands = LiveHands(),
                face: FacePose? = nil, rot: [SIMD4<Double>]? = nil, handRot: LiveHandRot? = nil) {
        self.t = t
        self.upper = upper
        self.mirror = mirror
        self.pos = pos
        self.height = height
        self.pts = pts
        self.hands = hands
        self.face = face
        self.rot = rot
        self.handRot = handRot
    }
}

/** Fingerwinkel je Hand (contracts/live-frame handRot), Left/Right aus Sicht der Person. */
public struct LiveHandRot: Equatable, Sendable {
    public var left: [SIMD4<Double>]?
    public var right: [SIMD4<Double>]?

    public init(left: [SIMD4<Double>]? = nil, right: [SIMD4<Double>]? = nil) {
        self.left = left
        self.right = right
    }
}

/** Name und Splat-Lauf eines Presenters (contracts/stage-meta). */
public struct StageMeta: Codable, Equatable, Sendable {
    /** angezeigter Name, leer = «Platz A» bzw. «Platz B», hoechstens 24 Zeichen */
    public var name: String
    /** Lauf, dessen Splat die Buehne zeigt, leer = nur Roboter */
    public var run: String

    public init(name: String = "", run: String = "") {
        self.name = name
        self.run = run
    }

    static let maxName = 24
    static let maxRun = 60
    private static let runPattern = try! NSRegularExpression(pattern: #"^[\w-]*$"#)

    /** Lauf passt zu contracts/stage-meta (Muster ^[\w-]*$, hoechstens 60 Zeichen). */
    public static func isValidRun(_ run: String) -> Bool {
        guard run.unicodeScalars.count <= maxRun else { return false }
        return runPattern.firstMatch(in: run, range: NSRange(run.startIndex..., in: run)) != nil
    }

    /** So, wie der Server es annimmt: Name ohne Leerraum am Rand und hoechstens 24 Codepunkte (das Schema
     *  zaehlt Codepunkte, nicht Zeichen; ohne angefangene Emoji-Folgen), ungueltiger Lauf wird leer.
     *  Sonst verwirft der Server die Angaben still und die Buehne zeigt weiter den alten Stand. */
    public var sanitized: StageMeta {
        var short = ""
        var scalars = 0
        for character in name.trimmingCharacters(in: .whitespacesAndNewlines) {
            let n = character.unicodeScalars.count
            if scalars + n > Self.maxName { break }
            short.append(character)
            scalars += n
        }
        return StageMeta(name: short, run: Self.isValidRun(run) ? run : "")
    }

    /** JSON-Text wie im Browser (JSON.stringify mit name vor run) */
    public var json: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(self)).flatMap { String(data: $0, encoding: .utf8) } ?? "{\"name\":\"\",\"run\":\"\"}"
    }
}

public enum LiveProtocolError: Error, Equatable {
    case unknownVersion(UInt8)
    case tooShort
}

public enum LiveProtocol {
    /** Nur diese MediaPipe-Punkte braucht der Retargeter: Nase, Ohren, Arme, Beine, Zehen. */
    public static let body = [0, 7, 8, 11, 12, 13, 14, 15, 16, 23, 24, 25, 26, 27, 28, 31, 32]
    public static let version: UInt8 = 2
    static let header = 16
    static let noHeight: Int16 = -32768
    static let scale = 10000.0  // 0,1 mm
    static let handPoints = 21
    static let faceBytes = 9
    /** Gelenke von SMPL-X mit Winkel (Becken bis Handgelenke) */
    public static let rotJoints = 22
    static let rotBytes = rotJoints * 8
    /** Fingerwinkel je Hand: Handgelenk und 15 Fingerglieder */
    public static let handRotJoints = 16

    static func quats(_ q: [SIMD4<Double>]?, _ n: Int) -> [SIMD4<Double>]? {
        q.flatMap { r in r.count == n && r.allSatisfy { q in (0..<4).allSatisfy { q[$0].isFinite } } ? r : nil }
    }

    /** Math.round aus JavaScript: bei Gleichstand nach oben (-2,5 -> -2), anders als rounded(). */
    static func jsRound(_ v: Double) -> Double {
        let down = v.rounded(.down)
        return v - down >= 0.5 ? down + 1 : down
    }

    /** int16 aus protocol.ts plus DataView.setInt16: NaN wird 0. */
    static func int16(_ v: Double) -> Int16 {
        let r = jsRound(v)
        if r.isNaN { return 0 }
        return Int16(max(-32767, min(32767, r)))
    }

    /** Math.round(t) >>> 0 */
    static func uint32(_ v: Double) -> UInt32 {
        let r = jsRound(v)
        guard r.isFinite else { return 0 }
        var m = fmod(r, 4294967296)
        if m < 0 { m += 4294967296 }
        return UInt32(m)
    }

    /** Hand nur, wenn alle 21 Punkte da sind (sonst fehlt sie fuer den Avatar ohnehin). */
    static func fullHand(_ hand: [SIMD3<Double>?]?) -> [SIMD3<Double>]? {
        guard let hand, hand.count == handPoints else { return nil }
        let points = hand.compactMap { $0 }
        return points.count == handPoints ? points : nil
    }

    public static func encode(_ f: LiveFrameInput) -> Data {
        let points = body.map { $0 < f.pts.count ? f.pts[$0] : nil }
        let left = fullHand(f.hands.left), right = fullHand(f.hands.right)
        let count = points.filter { $0 != nil }.count
        let face = f.face.flatMap { $0.q.count == 4 && $0.q.allSatisfy(\.isFinite) ? $0 : nil }
        let hands = (left == nil ? 0 : 1) + (right == nil ? 0 : 1)
        let rot = quats(f.rot, rotJoints)
        let hrL = quats(f.handRot?.left, handRotJoints), hrR = quats(f.handRot?.right, handRotJoints)
        var out = Data(capacity: header + count * 6 + hands * handPoints * 6 + (face == nil ? 0 : faceBytes)
            + (rot == nil ? 0 : rotBytes) + ((hrL == nil ? 0 : 1) + (hrR == nil ? 0 : 1)) * handRotJoints * 8)

        func u8(_ v: UInt8) { out.append(v) }
        func i16(_ v: Int16) { withUnsafeBytes(of: v.littleEndian) { out.append(contentsOf: $0) } }
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { out.append(contentsOf: $0) } }
        func put(_ p: SIMD3<Double>) { for k in 0..<3 { i16(int16(p[k] * scale)) } }

        var flags: UInt8 = 0
        if f.upper { flags |= 1 }
        if f.mirror { flags |= 2 }
        if left != nil { flags |= 4 }
        if right != nil { flags |= 8 }
        if face != nil { flags |= 16 }
        if rot != nil { flags |= 32 }
        if hrL != nil { flags |= 64 }
        if hrR != nil { flags |= 128 }
        var mask: UInt32 = 0
        for (k, p) in points.enumerated() where p != nil { mask |= 1 << UInt32(k) }

        u8(version)
        u8(flags)
        u32(uint32(f.t))
        i16(int16(f.pos.x * 1000))
        i16(int16(f.pos.y * 1000))
        if let h = f.height, h.isFinite { i16(int16(h * 1000)) } else { i16(noHeight) }
        u32(mask)
        for p in points { if let p { put(p) } }
        for hand in [left, right] { hand?.forEach(put) }
        if let face {
            for x in face.q { i16(int16(x * 32767)) }
            // NaN zuerst abfangen: Swift-min(1, NaN) ergibt 1 (Mund offen), Math.min in JS NaN und setUint8 dann 0
            let jaw = face.jaw.isNaN ? 0 : jsRound(max(0, min(1, face.jaw)) * 255)
            u8(UInt8(jaw))
        }
        for q in (rot ?? []) + (hrL ?? []) + (hrR ?? []) { for k in 0..<4 { i16(int16(q[k] * 32767)) } }
        return out
    }

    /** Gegenstueck zu encode; offset ueberspringt z. B. das Byte mit dem Platz (/ws/stage). */
    public static func decode(_ data: Data, offset: Int = 0) throws -> LiveFrameInput {
        let bytes = [UInt8](data.dropFirst(offset))
        guard bytes.count >= header else { throw LiveProtocolError.tooShort }
        guard bytes[0] == version else { throw LiveProtocolError.unknownVersion(bytes[0]) }
        func u16(_ o: Int) -> UInt16 { UInt16(bytes[o]) | UInt16(bytes[o + 1]) << 8 }
        func i16(_ o: Int) -> Int16 { Int16(bitPattern: u16(o)) }
        func u32(_ o: Int) -> UInt32 { UInt32(u16(o)) | UInt32(u16(o + 2)) << 16 }

        let flags = bytes[1]
        let mask = u32(12)
        let joints = body.indices.filter { mask & (1 << UInt32($0)) != 0 }.count
        let hands = (flags & 4 != 0 ? 1 : 0) + (flags & 8 != 0 ? 1 : 0)
        let need = header + joints * 6 + hands * handPoints * 6 + (flags & 16 != 0 ? faceBytes : 0)
            + (flags & 32 != 0 ? rotBytes : 0)
            + ((flags & 64 != 0 ? 1 : 0) + (flags & 128 != 0 ? 1 : 0)) * handRotJoints * 8
        guard bytes.count >= need else { throw LiveProtocolError.tooShort }

        var o = header
        func get() -> SIMD3<Double> {
            let p = SIMD3(Double(i16(o)) / scale, Double(i16(o + 2)) / scale, Double(i16(o + 4)) / scale)
            o += 6
            return p
        }
        var pts = [SIMD3<Double>?](repeating: nil, count: PoseIndex.count)
        for (k, i) in body.enumerated() where mask & (1 << UInt32(k)) != 0 { pts[i] = get() }
        func hand(_ on: Bool) -> [SIMD3<Double>?]? { on ? (0..<handPoints).map { _ in get() } : nil }
        let left = hand(flags & 4 != 0), right = hand(flags & 8 != 0)
        let face: FacePose? = flags & 16 != 0
            ? FacePose(q: (0..<4).map { Double(i16(o + 2 * $0)) / 32767 }, jaw: Double(bytes[o + 8]) / 255)
            : nil
        if face != nil { o += faceBytes }
        func read(_ on: Bool, _ n: Int) -> [SIMD4<Double>]? {
            guard on else { return nil }
            let qs = (0..<n).map { j in SIMD4((0..<4).map { Double(i16(o + 8 * j + 2 * $0)) / 32767 }) }
            o += n * 8
            return qs
        }
        let rot = read(flags & 32 != 0, rotJoints)
        let hrL = read(flags & 64 != 0, handRotJoints), hrR = read(flags & 128 != 0, handRotJoints)
        let height = i16(10)
        return LiveFrameInput(
            t: Double(u32(2)), upper: flags & 1 != 0, mirror: flags & 2 != 0,
            pos: SIMD2(Double(i16(6)) / 1000, Double(i16(8)) / 1000),
            height: height == noHeight ? nil : Double(height) / 1000,
            pts: pts, hands: LiveHands(left: left, right: right), face: face, rot: rot,
            handRot: hrL == nil && hrR == nil ? nil : LiveHandRot(left: hrL, right: hrR))
    }
}
