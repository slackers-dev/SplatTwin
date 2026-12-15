import Foundation

// Verbindung zum EasyMocap-Server mit zwei Kameras (Entscheidung 0019, Vertrag contracts/easymocap-stream).
//
// Pro Bild von Kamera A: die 33 Koerperpunkte von MediaPipe beider Kameras, normiert und entzerrt, B auf
// die Aufnahmezeit von A umgerechnet, dazu die Projektionsmatrizen aus der Stereo-Kalibrierung. Die Anfrage
// baut LiveTrackingSession (sie kennt Kameras und Kalibrierung), dieser Client schickt sie nur. Der Server
// (scripts/easymocap-live/server.py) antwortet delay Bilder spaeter mit dem Koerper dieses Bildes.

/** Ein Bild beider Kameras fuer den EasyMocap-Server (request in easymocap-stream). */
public struct EasymocapRequest: Sendable, Equatable {
    /** Aufnahmezeit von Kamera A in ms */
    public var t: Double
    /** Pro Kamera (zuerst A) 33 Punkte: x, y normiert und entzerrt, z = Sicherheit (0 = nicht gesehen) */
    public var views: [[Vec3]]
    /** Pro Kamera die Projektionsmatrix 3 x 4 zeilenweise (A = [I | 0], B = [R | T]) */
    public var P: [[Double]]

    public init(t: Double, views: [[Vec3]], P: [[Double]]) {
        self.t = t
        self.views = views
        self.P = P
    }

    /** Als JSON-Text, Zahlen auf 6 Stellen gerundet (die Bildpunkte sind normiert, 1e-6 ist weit unter einem Pixel). */
    public func json() -> String {
        func n(_ v: Double) -> Any { v.isFinite ? (v * 1e6).rounded() / 1e6 : 0 }
        let obj: [String: Any] = [
            "t": t,
            "views": views.map { $0.map { [n($0.x), n($0.y), n($0.z)] } },
            "P": P.map { $0.map(n) },
        ]
        let data = (try? JSONSerialization.data(withJSONObject: obj)) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }
}

public final class EasymocapClient: @unchecked Sendable {
    public static let defaultURL = "ws://127.0.0.1:8766"
    /** Groesste Verzoegerung, die der Server annimmt (Fenster 10 Bilder) */
    public static let maxDelay = 9

    /** Koerper eines Bildes, auf der Warteschlange des Clients */
    public var onPose: (@Sendable (RemoteBodyPose) -> Void)?
    /** Zustand fuer die Oberflaeche (deutsch), auf der Warteschlange des Clients */
    public var onStatus: (@Sendable (String) -> Void)? {
        didSet { socket.onStatus = onStatus }
    }

    private let socket = PoseSocket(label: "splattwin.easymocap")
    private var queue: DispatchQueue { socket.queue }

    public init() {
        socket.onText = { [weak self] text in
            guard let self, let reply = Self.parse(text) else { return }
            switch reply {
            case let .pose(p):
                self.onPose?(p)
            case let .status(state, message):
                switch state {
                case "ready": self.socket.markReady()
                case "error": self.onStatus?("Fehler vom Server: \(message ?? "?")")
                default: break
                }
            }
        }
    }

    /** Verbinden (oder mit neuer Adresse neu verbinden). base z. B. ws://127.0.0.1:8766, delay in Bildern. */
    public func start(base: String, delay: Int) {
        queue.async { [self] in
            guard let url = PoseSocket.url(base: base, fallback: Self.defaultURL, delay: delay, maxDelay: Self.maxDelay) else {
                onStatus?("Adresse ungültig: \(base)")
                return
            }
            socket.start(url)
        }
    }

    public func stop() {
        queue.async { [self] in socket.stop() }
    }

    /** Anfrage schicken; ohne Verbindung oder bei Stau verworfen. */
    public func submit(_ request: EasymocapRequest) {
        queue.async { [self] in
            guard socket.running, socket.connected else { return }
            socket.send(.string(request.json()))
        }
    }

    /** Antwort des Servers (Text). nil bei unbekanntem Inhalt. */
    public static func parse(_ text: String) -> RemoteBodyReply? {
        guard let obj = RemoteBodyJSON.object(text), let type = obj["type"] as? String else { return nil }
        switch type {
        case "pose":
            let n = GvhmrClient.bodyIndices.count
            guard let t = (obj["t"] as? NSNumber)?.doubleValue,
                  let pts = RemoteBodyJSON.points(obj["pts"], count: n)
            else { return nil }
            return .pose(RemoteBodyPose(t: t, pts: pts, ms: (obj["ms"] as? NSNumber)?.doubleValue ?? 0,
                                        abs: RemoteBodyJSON.points(obj["abs"], count: n)))
        case "status":
            return .status(state: obj["state"] as? String ?? "", message: obj["message"] as? String)
        default:
            return nil
        }
    }
}
