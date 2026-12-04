import AVFoundation
import Foundation
import SplattwinKit

// Gefuehrte Aufnahme (M-4, A-1 bis A-7): Pruefung vor dem Start, Ablauf, Uebertragen und Metadatei, Ansagen.
extension AppModel {
    /// Was vor dem Start nicht stimmt. Leere Liste = bereit (H-14, M-8).
    func preflight() -> [(ok: Bool, text: String)] {
        var list: [(Bool, String)] = []
        list.append((store.isValid, store.isValid ? "Projektordner gefunden" : "Projektordner ohne python/pyproject.toml – unter Aufnahmen wählen"))
        list.append((poseReady, poseReady ? "Körpererkennung bereit" : (poseError ?? "Körpererkennung lädt …")))
        guard !recordingCameras.isEmpty else { return list + [(false, "Keine Kamera verbunden")] }
        for camera in recordingCameras {
            let tag = "Kamera \(key(of: camera)?.uppercased() ?? "?") (\(camera.name))"
            guard camera.isConnected, let status = camera.status else {
                list.append((false, "\(tag): nicht verbunden"))
                continue
            }
            var problems: [String] = []
            if camera.stats.fps < 5 { problems.append("kein Livebild") }
            else if camera.stats.brightness < 0.08 { problems.append("Bild fast schwarz – Linse verdeckt?") }
            if let battery = status.battery, battery < 0.2, status.charging != true { problems.append("Akku \(Int(battery * 100)) %") }
            if status.freeBytes > 0, status.freeBytes < 3_000_000_000 { problems.append("nur \(status.freeBytes / 1_000_000_000) GB frei") }
            if status.thermal == "heiss" || status.thermal == "kritisch" { problems.append("Gerät ist \(status.thermal)") }
            if status.moved { problems.append("wurde bewegt") }
            if camera.clockOffset == nil { problems.append("Uhr noch nicht abgeglichen") }
            if status.hdr { problems.append("HDR ist an") }
            if status.stabilization { problems.append("Stabilisierung ist an") }
            if status.centerStage { problems.append("Center Stage ist an") }
            problems += status.warnings
            if !autoConfigure {
                if camera.id == mainCamera?.id, status.config.lens == .ultraWide {
                    problems.append("Ultraweitwinkel: die Person wird klein im Bild – für den Scan die Hauptkamera nehmen")
                }
                if problems.isEmpty, needsSetup(camera) { problems.append("noch nicht eingerichtet – «Einrichten und sperren» drücken, wenn die Kamera steht") }
            }
            let sync = (camera.roundTrip.map { String(format: ", Uhr ±%.1f ms", $0 * 500) } ?? "")
                + (autoConfigure ? (isReadyForScan(camera) ? ", wird beim Start gesperrt" : ", wird beim Start auf Hauptkamera 4K gestellt")
                   : (lockSummary(camera).map { ", fest: \($0)" } ?? ""))
            list.append((problems.isEmpty, problems.isEmpty
                ? "\(tag): \(status.width)×\(status.height), \(Int(status.fps.rounded())) B/s\(sync)"
                : "\(tag): " + problems.joined(separator: ", ")))
        }
        if mode == .body, let main = mainCamera, let pose = poses[main.id], pose.present, let size = pose.size, size < 0.5 {
            list.append((false, "Person nur \(Int(size * 100)) % der Bildhöhe: näher an Kamera A oder Kamera näher stellen"))
        }
        return list
    }

    /// Aufnahmen mit Koerperdrehung: zu einer davon gehoert ein Gesichtsscan.
    var bodyCaptures: [CaptureEntry] { captures.filter { $0.meta?.marks["turnStart"] != nil } }

    /// Die Phasen der gewaehlten Aufnahme.
    var activeOptions: FlowOptions {
        var o = options
        o.body = mode == .body
        o.face = mode == .face
        if mode == .face { o.motion = false }
        return o
    }

    func startCapture() {
        guard !run.isActive else { return }
        abortRequested = false
        Task { await runCapture() }
    }

    func abortCapture() {
        abortRequested = true
    }

    private func fresh(_ id: String, _ now: Double) -> PoseObservation? {
        guard let pose = poses[id], now - pose.time < 1 else { return nil }
        return pose
    }

    private func runCapture() async {
        let cameras = recordingCameras
        guard let main = cameras.first, main.isConnected else { return run = .failed("Kamera A ist nicht verbunden.") }
        guard CaptureStore.validName(captureName) else { return run = .failed("Name: nur Buchstaben, Ziffern, - und _ (höchstens 40 Zeichen).") }
        guard store.isValid else { return run = .failed("Im Projektordner fehlt python/pyproject.toml.") }
        guard !tracking.running else { return run = .failed("Das Live-Tracking läuft. Zuerst unter «Tracking» stoppen.") }
        guard poseReady else { return run = .failed("Die Körpererkennung ist noch nicht bereit.") }
        let options = activeOptions
        let body = mode == .face && !faceBody.isEmpty ? faceBody : nil
        let name = store.freeName(body.map { "\($0)-gesicht" } ?? captureName)
        run = .starting
        // Alles Automatische festhalten, damit Belichtung und Farben ueber die ganze Aufnahme gleich bleiben (H-2).
        // Kameras, die schon eingerichtet sind, bleiben unveraendert.
        if autoConfigure {
            // Alles selbst richtig stellen; das dauert ein paar Sekunden.
            let toSwitch = cameras.filter { !isReadyForScan($0) }
            if !toSwitch.isEmpty {
                phaseTitle = "Kameras auf Hauptkamera und 4K stellen …"
                toSwitch.forEach { apply(.scan, to: $0) }
                try? await Task.sleep(nanoseconds: 2_500_000_000) // die Kamera startet mit der neuen Linse neu
            }
            phaseTitle = "Belichtung und Farben einpendeln und sperren …"
            await setupCameras(cameras)
        } else {
            let open = cameras.filter(needsSetup)
            if !open.isEmpty {
                phaseTitle = "Kameras einrichten und sperren …"
                await setupCameras(open)
            }
        }
        // Nach dem Umstellen muss wieder ein Livebild da sein, sonst wuerde blind aufgenommen.
        for _ in 0 ..< 40 where cameras.contains(where: { $0.stats.fps < 5 || $0.status?.width == 0 }) {
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        guard main.isConnected, main.stats.fps >= 5 else {
            return run = .failed("Kamera A liefert nach dem Einstellen kein Livebild. Unter «Kameras» nachsehen.")
        }

        // Ab jetzt gilt die Lage der Kameras als Ausgangslage: «bewegt» heisst danach, waehrend der Aufnahme bewegt (H-18).
        for camera in cameras { camera.confirmPosition() }

        // Alle Kameras beginnen auf dasselbe Signal (M-3).
        let start = Clock.now + 0.5
        let keys = cameras.indices.map { String(Array("abcdefgh")[min($0, 7)]) }
        for (camera, key) in zip(cameras, keys) { camera.startRecording(name: "\(name)_\(key)", at: start) }
        try? await Task.sleep(nanoseconds: UInt64(max(0, start - Clock.now) * 1e9))

        let engine = FlowEngine(options: options)
        engine.onSay = { [weak self] text in self?.say(text, main: main) }
        self.engine = engine
        engine.start(now: Clock.now)
        run = .running
        while engine.isRunning, !abortRequested {
            let now = Clock.now
            if let observation = fresh(main.id, now) {
                engine.update(now: now, main: observation, others: cameras.dropFirst().compactMap { fresh($0.id, now) })
                poseStale = false
            } else {
                poseStale = true // ohne frische Erkennung nichts entscheiden, sonst gaelte ein Ausfall als «leerer Raum»
            }
            // Im Gesichtsscan misst das Gesichtsmodell zusaetzlich die Kopfdrehung von Kamera A.
            if engine.faceMode != faceModel {
                faceModel = engine.faceMode
                pose.setFaceCamera(faceModel ? main.id : nil)
            }
            showPhase(engine, cameras)
            try? await Task.sleep(nanoseconds: 33_000_000)
        }
        faceModel = false
        pose.setFaceCamera(nil)
        self.engine = nil
        poseStale = false

        if abortRequested {
            for camera in cameras { _ = try? await camera.stopRecording() }
            sendPhase(PhaseInfo(title: "Abgebrochen"), to: cameras)
            phaseTitle = "Abgebrochen"
            phaseProgress = 0
            return run = .idle
        }
        showPhase(engine, cameras)
        await finishCapture(name: name, body: body, cameras: cameras, keys: keys, engine: engine)
    }

    private func finishCapture(name: String, body: String?, cameras: [RemoteCamera], keys: [String], engine: FlowEngine) async {
        run = .saving("Aufnahme abschliessen …")
        var notes = engine.notes
        // Alle gleichzeitig stoppen.
        var infos: [Int: RecordingInfo] = [:]
        await withTaskGroup(of: (Int, RecordingInfo?, String?).self) { group in
            for (index, camera) in cameras.enumerated() {
                group.addTask { @MainActor in
                    do { return (index, try await camera.stopRecording(), nil) }
                    catch { return (index, nil, error.localizedDescription) }
                }
            }
            for await (index, info, error) in group {
                if let info, info.error == nil { infos[index] = info }
                else { notes.append("Kamera \(keys[index].uppercased()): \(info?.error ?? error ?? "Aufnahme fehlgeschlagen")") }
            }
        }
        guard let mainInfo = infos[0] else {
            sendPhase(PhaseInfo(title: "Aufnahme fehlgeschlagen", color: "bad"), to: cameras)
            return run = .failed("Kamera A hat nichts aufgenommen. " + notes.joined(separator: " "))
        }
        sendPhase(PhaseInfo(title: "Übertrage Aufnahme …", detail: "Handy nicht wegnehmen", color: "wait"), to: cameras)

        // Rohdateien in voller Qualitaet auf den Mac holen (H-8, D-1).
        let startA = cameras[0].hubTime(mainInfo.firstFrame)
        var saved: [String: CaptureMeta.Saved] = [:]
        var entries: [CaptureMeta.Camera] = []
        var lines: [String] = []
        for index in infos.keys.sorted() {
            let camera = cameras[index], info = infos[index]!, key = keys[index]
            let file = "\(name)_\(key).mov", sidecar = "\(name)_\(key).frames.json"
            run = .saving("Übertrage Kamera \(key.uppercased()) (\(info.bytes / 1_000_000) MB) …")
            do {
                try await camera.fetch(info.file, to: store.captures.appendingPathComponent(file))
                try await camera.fetch(info.sidecar, to: store.captures.appendingPathComponent(sidecar))
            } catch {
                notes.append("Kamera \(key.uppercased()): Übertragung fehlgeschlagen (\(error.localizedDescription)). Die Datei liegt noch auf dem Gerät.")
                if index == 0 { return run = .failed(notes.joined(separator: " ")) }
                continue
            }
            if isLocal(camera) { // liegt sonst doppelt auf derselben Platte
                camera.deleteRemote(info.file)
                camera.deleteRemote(info.sidecar)
            }
            let first = camera.hubTime(info.firstFrame)
            saved[key] = .init(saved: file, width: info.width, height: info.height, seconds: (info.seconds * 100).rounded() / 100)
            entries.append(.init(key: key, device: camera.name, model: camera.hello?.model ?? "", file: file, sidecar: sidecar,
                                 frames: info.frames, dropped: info.dropped, firstFrame: first, offset: startA - first,
                                 syncErrorMs: (camera.roundTrip ?? 0) * 500, status: camera.status))
            lines.append("Kamera \(key.uppercased()) (\(camera.name)): \(file), \(info.width)×\(info.height), "
                + String(format: "%.1f s, %d Bilder", info.seconds, info.frames) + (info.dropped > 0 ? ", \(info.dropped) verworfen" : ""))
            if info.dropped > info.frames / 50 { notes.append("Kamera \(key.uppercased()): \(info.dropped) Bilder verworfen, das Gerät kam nicht nach.") }
        }

        // Zeiten als Sekunden im Video A, so wie splattwin process sie erwartet.
        var marks = engine.marks.mapValues { (($0 - startA) * 1000).rounded() / 1000 }
        for (label, value) in engine.degrees { marks[label] = Double(value) }
        let meta = CaptureMeta(name: name, marks: marks, offset: entries.first { $0.key == "b" }?.offset ?? 0, saved: saved,
                               notes: notes, height: heightCm / 100, body: body,
                               app: .init(created: ISO8601DateFormatter().string(from: Date()), options: engine.options, cameras: entries))
        do { try store.write(meta) } catch { return run = .failed("Metadatei konnte nicht geschrieben werden: \(error.localizedDescription)") }

        if let s = marks["turnStart"], let e = marks["turnEnd"] {
            lines.append(String(format: "Körper: %d° in %.1f s", abs(engine.degrees["turnedDegrees"] ?? 0), e - s))
        }
        if let s = marks["motionStart"], let e = marks["motionEnd"] {
            lines.append(String(format: "Freie Bewegung: %.1f s", e - s))
        }
        if let s = marks["faceStart"], let e = marks["faceEnd"] {
            let swept = abs(engine.degrees["faceDegrees"] ?? 0)
            lines.append(String(format: "Gesicht: %.1f s, Kopf über %d° gedreht", e - s, swept) + (body.map { ", gehört zu \($0)" } ?? ""))
        }
        sendPhase(PhaseInfo(title: "Fertig", detail: name, color: "ok"), to: cameras)
        captureName = CaptureStore.suggestedName()
        refreshCaptures()
        run = .finished(CaptureSummary(name: name, lines: lines, notes: notes))
    }

    private func showPhase(_ engine: FlowEngine, _ cameras: [RemoteCamera]) {
        phaseTitle = poseStale ? "Körpererkennung liefert kein Bild von Kamera A" : engine.title
        phaseProgress = engine.progress
        phaseGood = engine.good
        var info = PhaseInfo(title: engine.title, color: engine.phase == .done ? "ok" : (engine.good ? "ok" : "bad"),
                             progress: (engine.progress * 50).rounded() / 50)
        if engine.phase == .turnBody || engine.phase == .turnFace || engine.phase == .motion { info.color = "rec" }
        guard info != lastPhase else { return }
        lastPhase = info
        sendPhase(info, to: cameras)
    }

    private func sendPhase(_ info: PhaseInfo, to cameras: [RemoteCamera]) {
        for camera in cameras where !isLocal(camera) { camera.send(info) }
    }

    /// Die Ansage kommt von dort, wohin die Person schaut: vom Handy, wenn es Kamera A ist, sonst vom Mac (H-13).
    private func say(_ text: String, main: RemoteCamera) {
        // Ist Kamera A kein Handy, kann nur der Mac sprechen.
        let phone = !isLocal(main)
        if !muted, announce != .phone || !phone {
            let utterance = AVSpeechUtterance(string: text)
            utterance.voice = AVSpeechSynthesisVoice(language: "de-DE")
            speaker.speak(utterance)
        }
        if phone, announce != .mac {
            var info = lastPhase
            info.speak = text
            main.send(info)
        }
    }

    /// Probe, ob man die Ansage dort hoert, wo man steht.
    func testAnnouncement() {
        guard let main = mainCamera else { return }
        if lastPhase.title.isEmpty { lastPhase = PhaseInfo(title: "Ansage-Test", color: "wait") }
        say("Das ist ein Test der Ansage.", main: main)
    }
}
