import Foundation

// Schickt pro Bild, was der Avatar bekommt, ueber einen WebSocket an den Server (/ws/send?slot=A|B);
// Buehne und Regie bauen daraus denselben Avatar nach. Nur Punkte im Binaerformat
// aus LiveProtocol. Kommt das Netz nicht nach, wird ein Bild ausgelassen statt gestaut, damit die
// Verzoegerung nicht waechst. Name und Lauf (contracts/stage-meta) gehen nur bei Aenderung mit.
//
// Rechte: Der Server laesst Verbindungen von diesem Rechner (127.0.0.1, Host localhost) immer senden und
// den Platz waehlen; von aussen nur eingeloggte Presenter (sonst Abweisung vor dem Annehmen, HTTP 403).
// Mit einem Passwort meldet sich der Sender zuerst an (POST /api/login, wie login.html im Browser) und
// sendet danach mit dem Cookie der Sitzung: so tracken Presenter von ihrem eigenen Mac aus. Die Adresse
// muss dafuer die Presenter-Adresse sein (beginnt mit «present.»), der Platz der des Passworts.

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
    private var _password = ""
    /// Anmeldung fuer _server, _slot und _password: steht, laeuft gerade, oder wurde abgelehnt.
    private var loggedIn = false
    private var loggingIn = false
    private var loginRefused = false
    /// Zaehlt Aenderungen an Adresse, Platz und Passwort: Antworten auf eine aeltere Anmeldung gelten nicht mehr.
    private var loginRun = 0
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
                guard _server != newValue else { return false }
                _server = newValue
                forgetLogin()
                return wanted
            }
            if restart { reconnect() }
        }
    }

    /** Passwort des Platzes fuer die Anmeldung als Presenter; leer = ohne Anmeldung (dieser Rechner). */
    public var password: String {
        get { lock.withLock { _password } }
        set {
            let restart = lock.withLock { () -> Bool in
                guard _password != newValue else { return false }
                _password = newValue
                forgetLogin()
                return wanted
            }
            if restart { reconnect() }
        }
    }

    /** Laeuft der Server auf diesem Rechner? Nur dann gilt die App ohne Anmeldung als berechtigt. */
    public static func isLocal(_ server: URL) -> Bool {
        ["127.0.0.1", "localhost", "::1"].contains(server.host?.lowercased() ?? "")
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
        url(server: server, secure: "wss", plain: "ws", path: "/ws/send", slot: slot)
    }

    /** Anfrage fuer die Anmeldung als Presenter (POST /api/login mit Platz und Passwort). */
    public static func loginRequest(server: URL, slot: LiveSlot, password: String) -> URLRequest? {
        guard let url = url(server: server, secure: "https", plain: "http", path: "/api/login", slot: nil) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["slot": slot.rawValue, "password": password])
        return request
    }

    private static func url(server: URL, secure: String, plain: String, path: String, slot: LiveSlot?) -> URL? {
        guard var parts = URLComponents(url: server, resolvingAgainstBaseURL: false) else { return nil }
        switch parts.scheme?.lowercased() {
        case "https", "wss": parts.scheme = secure
        default: parts.scheme = plain
        }
        let base = parts.path.hasSuffix("/") ? String(parts.path.dropLast()) : parts.path
        parts.path = base + path
        parts.queryItems = slot.map { [URLQueryItem(name: "slot", value: $0.rawValue)] }
        return parts.url
    }

    // MARK: Steuerung

    public func start(slot: LiveSlot) {
        lock.withLock {
            wanted = true
            if _slot != slot { forgetLogin() }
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
            guard _slot != slot else { return false }
            _slot = slot
            forgetLogin() // das Passwort gehoert zu einem Platz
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

    /** Unter lock: Die Anmeldung gilt nicht mehr (andere Adresse, anderer Platz, anderes Passwort). */
    private func forgetLogin() {
        loggedIn = false
        loggingIn = false
        loginRefused = false
        loginRun += 1
    }

    private enum Step {
        case login(URLRequest, run: Int)
        case socket(URLSessionWebSocketTask)
    }

    private func connect() {
        let step: Step? = lock.withLock {
            guard wanted, task == nil else { return nil }
            if !_password.isEmpty, !loggedIn {
                // Abgelehnt: erst wieder versuchen, wenn sich Adresse, Platz oder Passwort aendern.
                guard !loggingIn, !loginRefused,
                      let request = Self.loginRequest(server: _server, slot: _slot, password: _password) else { return nil }
                loggingIn = true
                return .login(request, run: loginRun)
            }
            guard let url = Self.sendURL(server: _server, slot: _slot) else { return nil }
            let t = session.webSocketTask(with: url)
            t.maximumMessageSize = 1 << 20
            task = t
            meta = ""
            _viewers = nil
            _assignedSlot = nil
            return .socket(t)
        }
        switch step {
        case .login(let request, let run):
            setStatus("melde an …")
            session.dataTask(with: request) { [weak self] data, response, _ in
                self?.loginAnswered(run: run, status: (response as? HTTPURLResponse)?.statusCode, body: data)
            }.resume()
        case .socket(let new):
            setStatus("verbinde …")
            new.resume()
            receive(on: new)
        case nil:
            break
        }
    }

    /** Antwort auf die Anmeldung. Das Cookie der Sitzung merkt sich die URLSession selbst. */
    private func loginAnswered(run: Int, status code: Int?, body: Data?) {
        let outcome: (text: String?, retry: Bool)? = lock.withLock {
            guard run == loginRun else { return nil }
            loggingIn = false
            switch code {
            case 200:
                loggedIn = true
                return (nil, true)
            case nil, 502, 503, 504:
                return ("Server nicht erreichbar, neuer Versuch …", true)
            default:
                loginRefused = true
                let reason = body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["error"] as? String
                return ("Anmeldung abgelehnt: \(reason ?? "HTTP \(code ?? 0)")", false)
            }
        }
        guard let outcome else { return }
        if let text = outcome.text { setStatus(text) }
        guard outcome.retry else { return }
        if code == 200 { connect() } else {
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [weak self] in self?.connect() }
        }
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
        // Vor dem Annehmen abgewiesen (HTTP 403) oder Code 1008: der Server haelt uns weder fuer diesen Rechner
        // noch fuer einen eingeloggten Presenter.
        let refused = (t.response as? HTTPURLResponse)?.statusCode == 403 || t.closeCode == .policyViolation
        let state = lock.withLock { () -> (again: Bool, login: Bool)? in
            guard task === t else { return nil }
            _ = detach()
            // Sitzung abgelaufen oder Server neu gestartet: neu anmelden.
            if refused, loggedIn { loggedIn = false }
            return (wanted, !_password.isEmpty)
        }
        guard let state, state.again else { return }
        setStatus(!refused ? "Verbindung weg, verbinde neu …"
            : state.login ? "Server lehnt ab, melde neu an …"
            : "Server lehnt ab: von einem anderen Rechner aus die Presenter-Adresse und das Passwort eintragen")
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
