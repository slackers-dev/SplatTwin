import CoreImage
import Foundation
import ImageIO

// Verbindung zum GVHMR-Server auf dem Pod (Entscheidung 0017, Vertrag contracts/gvhmr-stream).
//
// Pro Bild von Kamera A: Box um die Person aus den Bildpunkten von MediaPipe (wie get_bbx_xys von GVHMR:
// Seiten 192:256, mal 1.2, oben etwas Platz fuer den Scheitel), Ausschnitt 256 x 256 als JPEG, dazu ein
// Kopf als JSON. Der Server antwortet delay Bilder spaeter mit dem Koerper dieses Bildes (17 Punkte wie die
// Weltpunkte von MediaPipe). Dieselbe Rechnung wie scripts/gvhmr-stream/client.py.
//
// Alles auf einer eigenen Warteschlange. Faellt die Verbindung weg, verbindet der Client alle 2 s neu.

public final class GvhmrClient: @unchecked Sendable {
    /** Koerper eines Bildes vom Server (pose in gvhmr-stream). */
    public struct Pose: Sendable, Equatable {
        /** t der Anfrage dieses Bildes (Aufnahmezeit in ms) */
        public var t: Double
        /** 17 Punkte in der Reihenfolge von bodyIndices, Meter, Ursprung Mitte der Huefte */
        public var pts: [Vec3]
        /** Rechenzeit des Servers in ms */
        public var ms: Double
        /** Dieselben Punkte im ganzen Bild (0..1 von oben links), fuer die Vorschau; nil bei aelteren Servern */
        public var img: [(x: Double, y: Double)]?
        /** Gelenkwinkel aus den SMPL-X-Parametern (SmplxRotations.world), nil ohne smplx */
        public var rot: [SIMD4<Double>]?
        /** Fingerwinkel aus MANO (ManoRotations.world), nil ohne Haende */
        public var handRot: LiveHandRot?

        public init(t: Double, pts: [Vec3], ms: Double, img: [(x: Double, y: Double)]? = nil,
                    rot: [SIMD4<Double>]? = nil, handRot: LiveHandRot? = nil) {
            self.t = t
            self.pts = pts
            self.ms = ms
            self.img = img
            self.rot = rot
            self.handRot = handRot
        }

        public static func == (a: Pose, b: Pose) -> Bool {
            a.t == b.t && a.pts == b.pts && a.ms == b.ms && a.rot == b.rot && a.handRot == b.handRot
                && a.img?.map(\.x) == b.img?.map(\.x) && a.img?.map(\.y) == b.img?.map(\.y)
        }
    }

    public enum Reply: Equatable {
        case pose(Pose)
        case status(state: String, message: String?)
    }

    /** MediaPipe-Indizes der 17 Punkte (BODY in web/src/live/protocol.ts) */
    public static let bodyIndices = [0, 7, 8, 11, 12, 13, 14, 15, 16, 23, 24, 25, 26, 27, 28, 31, 32]
    public static let defaultURL = "ws://127.0.0.1:8765"
    static let cropSize = 256

    /** Koerper eines Bildes, auf der Warteschlange des Clients */
    public var onPose: (@Sendable (Pose) -> Void)?
    /** Zustand fuer die Oberflaeche (deutsch), auf der Warteschlange des Clients */
    public var onStatus: (@Sendable (String) -> Void)?

    private let queue = DispatchQueue(label: "splattwin.gvhmr", qos: .userInteractive)
    private let urlSession = URLSession(configuration: .ephemeral)
    private let ci = CIContext(options: [.cacheIntermediates: false])

    // Nur auf `queue`
    private var task: URLSessionWebSocketTask?
    private var url: URL?
    private var running = false
    private var connected = false
    private var inFlight = 0
    private var generation = 0
    private var sent = 0

    public init() {}

    /** Verbinden (oder mit neuer Adresse neu verbinden). base z. B. ws://127.0.0.1:8765, delay in Bildern. */
    public func start(base: String, delay: Int) {
        queue.async { [self] in
            let trimmed = base.trimmingCharacters(in: .whitespaces)
            guard var c = URLComponents(string: trimmed.isEmpty ? Self.defaultURL : trimmed) else {
                onStatus?("Adresse ungültig: \(base)")
                return
            }
            c.path = c.path.isEmpty ? "/" : c.path
            c.queryItems = [URLQueryItem(name: "delay", value: String(max(0, min(60, delay))))]
            url = c.url
            running = true
            connect()
        }
    }

    public func stop() {
        queue.async { [self] in
            running = false
            generation += 1
            task?.cancel(with: .goingAway, reason: nil)
            task = nil
            connected = false
            onStatus?("aus")
        }
    }

    /** Bild von Kamera A mit dem Ergebnis der Erkennung. Ohne Person, ohne Verbindung oder bei Stau: nichts. */
    public func submit(jpeg: Data, frame: PoseFrame) {
        queue.async { [self] in
            guard running, connected, let task, inFlight < 3 else { return }
            guard let image = frame.image, let box = Self.box(image, width: frame.width, height: frame.height),
                  let crop = crop(jpeg: jpeg, box: box)
            else { return }
            let data = Self.request(t: frame.stamp * 1000, box: box, focal: nil,
                                    width: frame.width, height: frame.height, jpeg: crop)
            inFlight += 1
            sent += 1
            task.send(.data(data)) { [weak self] error in
                guard let self else { return }
                self.queue.async {
                    self.inFlight -= 1
                    if let error { self.onStatus?("Senden: \(error.localizedDescription)") }
                }
            }
        }
    }

    // MARK: Verbindung (auf `queue`)

    private func connect() {
        guard running, let url else { return }
        generation += 1
        let gen = generation
        task?.cancel(with: .goingAway, reason: nil)
        connected = false
        inFlight = 0
        let t = urlSession.webSocketTask(with: url)
        t.maximumMessageSize = 1 << 22
        task = t
        onStatus?("verbinde mit \(url.host ?? "?"):\(url.port ?? 0) …")
        t.resume()
        receive(t, gen: gen)
    }

    private func receive(_ t: URLSessionWebSocketTask, gen: Int) {
        t.receive { [weak self] result in
            guard let self else { return }
            self.queue.async {
                guard gen == self.generation else { return }
                switch result {
                case let .success(message):
                    if case let .string(text) = message, let reply = Self.parse(text) { self.handle(reply) }
                    self.receive(t, gen: gen)
                case let .failure(error):
                    self.connected = false
                    self.onStatus?("getrennt (\(error.localizedDescription)), neuer Versuch in 2 s")
                    self.queue.asyncAfter(deadline: .now() + 2) { [weak self] in
                        guard let self, gen == self.generation, self.running else { return }
                        self.connect()
                    }
                }
            }
        }
    }

    private func handle(_ reply: Reply) {
        switch reply {
        case let .pose(p):
            onPose?(p)
        case let .status(state, message):
            switch state {
            case "ready":
                connected = true
                onStatus?("verbunden")
            case "error":
                onStatus?("Fehler vom Server: \(message ?? "?")")
            default:
                break
            }
        }
    }

    // MARK: Rechnungen (statisch, fuer Tests)

    /**
     * Box [Mitte x, Mitte y, Seitenlaenge] in Pixeln aus den Bildpunkten (0..1), wie gvhmr_box in
     * scripts/gvhmr-stream/client.py. nil bei weniger als 4 sicheren Punkten.
     */
    public static func box(_ image: [Landmark], width: Int, height: Int) -> [Double]? {
        let w = Double(width), h = Double(height)
        let pts = image.filter { $0.visibility > 0.3 }.map { (x: $0.x * w, y: $0.y * h) }
        guard pts.count >= 4, let x0 = pts.map(\.x).min(), let x1 = pts.map(\.x).max(),
              var y0 = pts.map(\.y).min(), let y1 = pts.map(\.y).max()
        else { return nil }
        y0 -= 0.08 * (y1 - y0) // MediaPipe hat keinen Scheitel, die YOLO-Boxen beim Training schon
        var bw = x1 - x0, bh = y1 - y0
        let ratio = 192.0 / 256.0
        if bw > ratio * bh { bh = bw / ratio } else { bw = bh * ratio }
        return [(x0 + x1) / 2, (y0 + y1) / 2, max(bw, bh) * 1.2]
    }

    /** Anfrage: u32 Laenge des Kopfs (Little Endian), Kopf als JSON, JPEG. */
    public static func request(t: Double, box: [Double], focal: Double?, width: Int, height: Int, jpeg: Data) -> Data {
        let header: [String: Any] = ["t": t, "box": box, "f": focal ?? NSNull(), "size": [width, height]]
        let json = (try? JSONSerialization.data(withJSONObject: header)) ?? Data("{}".utf8)
        var data = Data()
        var n = UInt32(json.count).littleEndian
        withUnsafeBytes(of: &n) { data.append(contentsOf: $0) }
        data.append(json)
        data.append(jpeg)
        return data
    }

    /** Antwort des Servers (Text). nil bei unbekanntem Inhalt. */
    public static func parse(_ text: String) -> Reply? {
        guard let obj = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              let type = obj["type"] as? String
        else { return nil }
        switch type {
        case "pose":
            guard let t = (obj["t"] as? NSNumber)?.doubleValue, let raw = obj["pts"] as? [[NSNumber]],
                  raw.count == bodyIndices.count, raw.allSatisfy({ $0.count == 3 })
            else { return nil }
            let pts = raw.map { Vec3($0[0].doubleValue, $0[1].doubleValue, $0[2].doubleValue) }
            var img: [(x: Double, y: Double)]?
            if let r = obj["img"] as? [[NSNumber]], r.count == bodyIndices.count, r.allSatisfy({ $0.count == 2 }) {
                img = r.map { (x: $0[0].doubleValue, y: $0[1].doubleValue) }
            }
            var rot: [SIMD4<Double>]?
            if let smplx = obj["smplx"] as? [String: Any],
               let go = (smplx["global_orient"] as? [NSNumber])?.map(\.doubleValue),
               let body = (smplx["body_pose"] as? [NSNumber])?.map(\.doubleValue) {
                rot = SmplxRotations.world(globalOrient: go, bodyPose: body)
            }
            return .pose(Pose(t: t, pts: pts, ms: (obj["ms"] as? NSNumber)?.doubleValue ?? 0, img: img, rot: rot))
        case "status":
            return .status(state: obj["state"] as? String ?? "", message: obj["message"] as? String)
        default:
            return nil
        }
    }

    /** Quadrat um die Box auf 256 x 256 (aufrecht wie die Erkennung), ausserhalb des Bildes schwarz, als JPEG. */
    func crop(jpeg: Data, box: [Double]) -> Data? {
        guard let decoded = CameraPoseDetector.decode(jpeg) else { return nil }
        let image = CameraPoseDetector.upright(decoded) // Ursprung unten links, Groesse nach Drehung
        let size = Double(Self.cropSize), a = size / box[2]
        let cx = box[0], cyTop = box[1], h = Double(decoded.height)
        // Box-Mitte (oben links gemessen) in die Mitte des Ausschnitts (CoreImage misst von unten)
        let transform = CGAffineTransform(translationX: size / 2, y: size / 2)
            .scaledBy(x: a, y: a)
            .translatedBy(x: -cx, y: -(h - cyTop))
        let rect = CGRect(x: 0, y: 0, width: size, height: size)
        let out = image.transformed(by: transform).composited(over: CIImage(color: .black).cropped(to: rect)).cropped(to: rect)
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        return ci.jpegRepresentation(of: out, colorSpace: space,
                                     options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.9])
    }
}
