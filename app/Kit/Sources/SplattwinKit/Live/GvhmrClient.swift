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
// Alles auf einer eigenen Warteschlange. Faellt die Verbindung weg, verbindet der Client alle 2 s neu
// (PoseSocket, geteilt mit EasymocapClient).

public final class GvhmrClient: @unchecked Sendable {
    /** Koerper eines Bildes vom Server (pose in gvhmr-stream). */
    public typealias Pose = RemoteBodyPose
    public typealias Reply = RemoteBodyReply

    /** MediaPipe-Indizes der 17 Punkte (BODY in web/src/live/protocol.ts) */
    public static let bodyIndices = [0, 7, 8, 11, 12, 13, 14, 15, 16, 23, 24, 25, 26, 27, 28, 31, 32]
    public static let defaultURL = "ws://127.0.0.1:8765"
    static let cropSize = 256

    /** Koerper eines Bildes, auf der Warteschlange des Clients */
    public var onPose: (@Sendable (Pose) -> Void)?
    /** Zustand fuer die Oberflaeche (deutsch), auf der Warteschlange des Clients */
    public var onStatus: (@Sendable (String) -> Void)? {
        didSet { socket.onStatus = onStatus }
    }

    private let socket = PoseSocket(label: "splattwin.gvhmr")
    private var queue: DispatchQueue { socket.queue }
    private let ci = CIContext(options: [.cacheIntermediates: false])

    public init() {
        socket.onText = { [weak self] text in
            guard let self, let reply = Self.parse(text) else { return }
            self.handle(reply)
        }
    }

    /** Verbinden (oder mit neuer Adresse neu verbinden). base z. B. ws://127.0.0.1:8765, delay in Bildern. */
    public func start(base: String, delay: Int) {
        queue.async { [self] in
            guard let url = PoseSocket.url(base: base, fallback: Self.defaultURL, delay: delay, maxDelay: 60) else {
                onStatus?("Adresse ungültig: \(base)")
                return
            }
            socket.start(url)
        }
    }

    public func stop() {
        queue.async { [self] in socket.stop() }
    }

    /** Bild von Kamera A mit dem Ergebnis der Erkennung. Ohne Person, ohne Verbindung oder bei Stau: nichts. */
    public func submit(jpeg: Data, frame: PoseFrame) {
        queue.async { [self] in
            guard socket.running, socket.connected else { return }
            guard let image = frame.image, let box = Self.box(image, width: frame.width, height: frame.height),
                  let crop = crop(jpeg: jpeg, box: box)
            else { return }
            let data = Self.request(t: frame.stamp * 1000, box: box, focal: nil,
                                    width: frame.width, height: frame.height, jpeg: crop)
            socket.send(.data(data))
        }
    }

    private func handle(_ reply: Reply) {
        switch reply {
        case let .pose(p):
            onPose?(p)
        case let .status(state, message):
            switch state {
            case "ready": socket.markReady()
            case "error": onStatus?("Fehler vom Server: \(message ?? "?")")
            default: break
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
        guard let obj = RemoteBodyJSON.object(text), let type = obj["type"] as? String else { return nil }
        switch type {
        case "pose":
            guard let t = (obj["t"] as? NSNumber)?.doubleValue,
                  let pts = RemoteBodyJSON.points(obj["pts"], count: bodyIndices.count)
            else { return nil }
            var img: [(x: Double, y: Double)]?
            if let r = obj["img"] as? [[NSNumber]], r.count == bodyIndices.count, r.allSatisfy({ $0.count == 2 }) {
                img = r.map { (x: $0[0].doubleValue, y: $0[1].doubleValue) }
            }
            return .pose(Pose(t: t, pts: pts, ms: (obj["ms"] as? NSNumber)?.doubleValue ?? 0, img: img))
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
