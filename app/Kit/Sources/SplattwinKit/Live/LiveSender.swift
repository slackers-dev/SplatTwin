import Foundation

// Schickt pro Bild, was der Avatar bekommt, ueber einen WebSocket an den Server (/ws/send?slot=A|B), wie
// web/src/live/sender.ts; Buehne und Regie bauen daraus denselben Avatar nach. Nur Punkte im Binaerformat
// aus LiveProtocol. Kommt das Netz nicht nach, wird ein Bild ausgelassen statt gestaut, damit die
// Verzoegerung nicht waechst. Name und Lauf (contracts/stage-meta) gehen nur bei Aenderung mit.
//
// Rechte: Der Server laesst Verbindungen von diesem Rechner (127.0.0.1, Host localhost) immer senden und
// den Platz waehlen; von aussen nur eingeloggte Presenter (sonst Abweisung vor dem Annehmen, HTTP 403).
// Die App verbindet nur local (kein Login moeglich); den Platz meldet der Server trotzdem (hello).

public final class LiveSender: @unchecked Sendable {
    /** Mehr ungesendete Bytes als das: das Netz kommt nicht nach, dieses Bild auslassen (wie BACKLOG). */
    public static let backlog = 2048
    public static let defaultServer = URL(string: "http://127.0.0.1:8931")!

    private let lock = NSLock()
    private let status: @Sendable (String) -> Void
    private var session: URLSession!
    private var task: URLSessionWebSocketTask?
    private var open = false
    private var pending = 0
    private var meta = ""
    private var wanted = false
    private var _slot: LiveSlot = .a
    private var _server: URL
    private var _skipped = 0
    private var _statusText = ""
    private var _viewers: Int?
    private var _assignedSlot: LiveSlot?

    /** status: Text fuer die Oberflaeche, z. B. «verbunden · 3 Zuschauer» oder «verbinde …», auf beliebigem
     *  Strang. Der Text nennt die Zuschauer schon selbst, die Ansicht haengt nichts mehr an. */
    public init(server: URL = LiveSender.defaultServer, status: @escaping @Sendable (String) -> Void = { _ in }) {
        _server = server
        self.status = status
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        session = URLSession(configuration: config, delegate: Delegate(self), delegateQueue: nil)
    }

    deinit {
        session.invalidateAndCancel()
    }

    // MARK: Zustand

    /** Adresse des Servers (http, https, ws oder wss); Aendern verbindet neu. */
    public var server: URL {
        get { lock.withLock { _server } }
        set {
            let restart = lock.withLock { () -> Bool in
                _server = newValue
                return wanted
            }
            if restart { reconnect() }
        }
    }

    public var slot: LiveSlot { lock.withLock { _slot } }
    /** ausgelassene Bilder seit dem Start */
    public var skipped: Int { lock.withLock { _skipped } }
    public var statusText: String { lock.withLock { _statusText } }
    /** Verbindung steht, Bilder gehen raus */
    public var isConnected: Bool { lock.withLock { open } }
    public var isRunning: Bool { lock.withLock { wanted } }
    /** Zuschauer auf der Buehne laut Server (info), nil ohne Verbindung oder vor der ersten Meldung */
    public var viewers: Int? { lock.withLock { _viewers } }
    /** Platz, auf dem der Server die Bilder wirklich zeigt (hello); eingeloggte Presenter haben ihn fest */
    public var assignedSlot: LiveSlot? { lock.withLock { _assignedSlot } }

    /** Adresse fuer /ws/send zu einem Server und Platz. */
    public static func sendURL(server: URL, slot: LiveSlot) -> URL? {
        guard var parts = URLComponents(url: server, resolvingAgainstBaseURL: false) else { return nil }
        switch parts.scheme?.lowercased() {
        case "https", "wss": parts.scheme = "wss"
        default: parts.scheme = "ws"
        }
        let base = parts.path.hasSuffix("/") ? String(parts.path.dropLast()) : parts.path
        parts.path = base + "/ws/send"
        parts.queryItems = [URLQueryItem(name: "slot", value: slot.rawValue)]
        return parts.url
    }

    // MARK: Steuerung

    public func start(slot: LiveSlot) {
        lock.withLock {
            wanted = true
            _slot = slot
            _skipped = 0
        }
        connect()
    }

    public func stop() {
        let old = lock.withLock { () -> URLSessionWebSocketTask? in
            wanted = false
            return detach()
        }
        old?.cancel(with: .normalClosure, reason: nil)
    }

    /** Anderer Platz: neu verbinden (eingeloggte Presenter haben ihren Platz fest, der Server entscheidet). */
    public func setSlot(_ slot: LiveSlot) {
        let restart = lock.withLock { () -> Bool in
            _slot = slot
            return wanted
        }
        if restart { reconnect() }
    }

    /** Ein Bild senden; meta nil = Name und Lauf nicht anfassen. Ohne Verbindung oder bei Stau wird
     *  das Bild ausgelassen (Rueckgabe false). */
    @discardableResult
    public func send(_ frame: LiveFrameInput, meta: StageMeta? = nil) -> Bool {
        lock.lock()
        guard let task, open else {
            lock.unlock()
            return false
        }
        if pending > Self.backlog {
            _skipped += 1
            lock.unlock()
            return false
        }
        var messages: [URLSessionWebSocketTask.Message] = []
        if let text = meta?.sanitized.json, text != self.meta {
            messages.append(.string(text))
            self.meta = text
        }
        let data = LiveProtocol.encode(frame)
        messages.append(.data(data))
        for message in messages {
            let size: Int
            switch message {
            case .data(let d): size = d.count
            case .string(let s): size = s.utf8.count
            @unknown default: size = 0
            }
            pending += size
            task.send(message) { [weak self] _ in
                guard let self else { return }
                self.lock.withLock { if self.task === task { self.pending -= size } }
            }
        }
        lock.unlock()
        return true
    }

    // MARK: Verbindung

    private func reconnect() {
        let old = lock.withLock { detach() }
        old?.cancel(with: .normalClosure, reason: nil)
        connect()
    }

    /** Laufende Verbindung loesen (unter lock); Rueckgabe zum Schliessen ausserhalb. */
    private func detach() -> URLSessionWebSocketTask? {
        let old = task
        task = nil
        open = false
        pending = 0
        return old
    }

    private func connect() {
        let new: URLSessionWebSocketTask? = lock.withLock {
            guard wanted, task == nil, let url = Self.sendURL(server: _server, slot: _slot) else { return nil }
            let t = session.webSocketTask(with: url)
            t.maximumMessageSize = 1 << 20
            task = t
            meta = ""
            _viewers = nil
            _assignedSlot = nil
            return t
        }
        guard let new else { return }
        setStatus("verbinde …")
        new.resume()
        receive(on: new)
    }

    private func receive(on t: URLSessionWebSocketTask) {
        t.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let message):
                if case .string(let text) = message { self.handle(text, from: t) }
                self.receive(on: t)
            case .failure:
                self.closed(t)
            }
        }
    }

    private func handle(_ text: String, from t: URLSessionWebSocketTask) {
        guard let data = text.data(using: .utf8),
              let msg = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        switch msg["type"] as? String {
        case "hello":
            // Der Server entscheidet den Platz (eingeloggte Presenter senden immer auf ihrem)
            guard let seat = (msg["slot"] as? String).flatMap(LiveSlot.init(rawValue:)) else { return }
            let status = lock.withLock { () -> String? in
                guard task === t else { return nil }
                _assignedSlot = seat
                return seat == _slot ? nil : "verbunden, Server zeigt die Bilder auf Platz \(seat.rawValue)"
            }
            if let status { setStatus(status) }
        case "info":
            guard let n = msg["viewers"] as? Int else { return }
            let text = lock.withLock { () -> String? in
                guard task === t else { return nil }
                _viewers = n
                var text = "verbunden · \(n) Zuschauer"
                if let seat = _assignedSlot, seat != _slot { text += " · Platz \(seat.rawValue) vom Server" }
                if _skipped > 0 { text += " · \(_skipped) Bilder ausgelassen" }
                return text
            }
            if let text { setStatus(text) }
        default:
            return
        }
    }

    fileprivate func opened(_ t: URLSessionWebSocketTask) {
        let current = lock.withLock { () -> Bool in
            guard task === t else { return false }
            open = true
            return true
        }
        if current { setStatus("verbunden") }
    }

    fileprivate func closed(_ t: URLSessionWebSocketTask) {
        let again = lock.withLock { () -> Bool? in
            guard task === t else { return nil }
            _ = detach()
            return wanted
        }
        guard again == true else { return }
        // Vor dem Annehmen abgewiesen (HTTP 403) oder Code 1008: der Server haelt uns nicht fuer local. Die App
        // kann sich nicht als Presenter anmelden (kein Cookie), also nur der Hinweis auf denselben Rechner.
        let refused = (t.response as? HTTPURLResponse)?.statusCode == 403 || t.closeCode == .policyViolation
        setStatus(refused ? "Server lehnt ab: die App muss auf demselben Rechner wie der Server laufen"
                          : "Verbindung weg, verbinde neu …")
        t.cancel()
        DispatchQueue.global().asyncAfter(deadline: .now() + (refused ? 5 : 1)) { [weak self] in self?.connect() }
    }

    private func setStatus(_ text: String) {
        let changed = lock.withLock { () -> Bool in
            guard _statusText != text else { return false }
            _statusText = text
            return true
        }
        if changed { status(text) }
    }

    /** URLSession haelt ihren Delegate fest; dieser haelt den Sender nur schwach. */
    private final class Delegate: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
        weak var sender: LiveSender?
        init(_ sender: LiveSender) { self.sender = sender }

        func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
            sender?.opened(webSocketTask)
        }

        func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
            sender?.closed(webSocketTask)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if let t = task as? URLSessionWebSocketTask { sender?.closed(t) }
        }
    }
}
