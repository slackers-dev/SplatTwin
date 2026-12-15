import Foundation

// Koerper von einem Server statt aus MediaPipe (Entscheidungen 0017 und 0019): Wahl, Ergebnis eines Bildes
// und die WebSocket-Verbindung, die GvhmrClient und EasymocapClient teilen.

/** Woher der Koerper im Livebild kommt (Wahl «Koerper» in der App). Haende und Gesicht kommen immer von MediaPipe. */
public enum BodySource: String, CaseIterable, Codable, Sendable {
    /** MediaPipe in der App, mit zwei Kameras trianguliert (Entscheidung 0012) */
    case mediapipe
    /** GVHMR auf dem Pod, eine Kamera (Entscheidung 0017) */
    case gvhmr
    /** EasyMocap auf diesem Rechner, zwei Kameras (Entscheidung 0019) */
    case easymocap
}

/** Koerper eines Bildes von einem Server (pose in gvhmr-stream bzw. easymocap-stream). */
public struct RemoteBodyPose: Sendable, Equatable {
    /** t der Anfrage dieses Bildes (Aufnahmezeit von Kamera A in ms) */
    public var t: Double
    /** 17 Punkte in der Reihenfolge von GvhmrClient.bodyIndices, Meter, Ursprung Mitte der Huefte */
    public var pts: [Vec3]
    /** Rechenzeit des Servers in ms */
    public var ms: Double
    /** Dieselben Punkte im ganzen Bild von A (0..1 von oben links), fuer die Vorschau; nil = aus abs rechnen */
    public var img: [(x: Double, y: Double)]?
    /** Dieselben Punkte im System von Kamera A (Meter), nur EasyMocap */
    public var abs: [Vec3]?
    /** Gelenkwinkel aus den SMPL-X-Parametern (SmplxRotations.world), nur GVHMR, nil ohne smplx */
    public var rot: [SIMD4<Double>]?
    /** Fingerwinkel aus MANO (ManoRotations.world), nil ohne Haende */
    public var handRot: LiveHandRot?

    public init(t: Double, pts: [Vec3], ms: Double, img: [(x: Double, y: Double)]? = nil, abs: [Vec3]? = nil,
                rot: [SIMD4<Double>]? = nil, handRot: LiveHandRot? = nil) {
        self.t = t
        self.pts = pts
        self.ms = ms
        self.img = img
        self.abs = abs
        self.rot = rot
        self.handRot = handRot
    }

    public static func == (a: RemoteBodyPose, b: RemoteBodyPose) -> Bool {
        a.t == b.t && a.pts == b.pts && a.ms == b.ms && a.abs == b.abs && a.rot == b.rot && a.handRot == b.handRot
            && a.img?.map(\.x) == b.img?.map(\.x) && a.img?.map(\.y) == b.img?.map(\.y)
    }
}

/** Antwort eines Koerper-Servers. */
public enum RemoteBodyReply: Equatable {
    case pose(RemoteBodyPose)
    case status(state: String, message: String?)
}

/** Hilfen zum Lesen der Antworten (JSON als Text). */
enum RemoteBodyJSON {
    static func points(_ any: Any?, count: Int) -> [Vec3]? {
        guard let raw = any as? [[NSNumber]], raw.count == count, raw.allSatisfy({ $0.count == 3 }) else { return nil }
        return raw.map { Vec3($0[0].doubleValue, $0[1].doubleValue, $0[2].doubleValue) }
    }

    static func object(_ text: String) -> [String: Any]? {
        try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
    }
}

/**
 * WebSocket zu einem Koerper-Server: verbinden, bei Verlust alle 2 s neu verbinden, Antworten als Text.
 * Alles auf `queue`; die Clients rufen send und markReady nur von dort auf.
 */
final class PoseSocket: @unchecked Sendable {
    let queue: DispatchQueue
    /** Text vom Server, auf `queue` */
    var onText: ((String) -> Void)?
    /** Zustand fuer die Oberflaeche (deutsch), auf `queue` */
    var onStatus: ((String) -> Void)?
    /** Hoechstens so viele Nachrichten gleichzeitig unterwegs, sonst verwirft send (Stau) */
    let maxInFlight: Int

    private let urlSession = URLSession(configuration: .ephemeral)
    // Nur auf `queue`
    private var task: URLSessionWebSocketTask?
    private var url: URL?
    private(set) var running = false
    /** Der Server hat «ready» gemeldet (markReady) */
    private(set) var connected = false
    private var inFlight = 0
    private var generation = 0

    init(label: String, maxInFlight: Int = 3) {
        queue = DispatchQueue(label: label, qos: .userInteractive)
        self.maxInFlight = maxInFlight
    }

    /** Adresse aus base (leer = fallback) mit ?delay=; nil bei ungueltiger Adresse. */
    static func url(base: String, fallback: String, delay: Int, maxDelay: Int) -> URL? {
        let trimmed = base.trimmingCharacters(in: .whitespaces)
        guard var c = URLComponents(string: trimmed.isEmpty ? fallback : trimmed) else { return nil }
        c.path = c.path.isEmpty ? "/" : c.path
        c.queryItems = [URLQueryItem(name: "delay", value: String(max(0, min(maxDelay, delay))))]
        return c.url
    }

    /** Verbinden (oder mit neuer Adresse neu verbinden), auf `queue`. */
    func start(_ url: URL) {
        self.url = url
        running = true
        connect()
    }

    /** Trennen, auf `queue`. */
    func stop() {
        running = false
        generation += 1
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        connected = false
        onStatus?("aus")
    }

    /** Der Server hat sich bereit gemeldet, auf `queue`. */
    func markReady() {
        connected = true
        onStatus?("verbunden")
    }

    /** Senden, wenn verbunden und kein Stau; false = verworfen. Auf `queue`. */
    @discardableResult
    func send(_ message: URLSessionWebSocketTask.Message) -> Bool {
        guard running, connected, let task, inFlight < maxInFlight else { return false }
        inFlight += 1
        task.send(message) { [weak self] error in
            guard let self else { return }
            self.queue.async {
                self.inFlight -= 1
                if let error { self.onStatus?("Senden: \(error.localizedDescription)") }
            }
        }
        return true
    }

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
                    if case let .string(text) = message { self.onText?(text) }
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
}
