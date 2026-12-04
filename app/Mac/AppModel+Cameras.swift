import AppKit
import SplattwinKit

// Kameras: Auswahl, Einstellungen, Voreinstellungen fuer Scan und Tracking, lokale Kameras, gespeicherte Aufbauten.
extension AppModel {
    var cameras: [RemoteCamera] { hub.cameras }

    var mainCamera: RemoteCamera? {
        cameras.first { $0.id == mainCameraID } ?? cameras.first { localNodes[$0.id] == nil } ?? cameras.first
    }

    /// Kameras, die aufnehmen: Kamera A zuerst.
    var recordingCameras: [RemoteCamera] {
        guard let main = mainCamera else { return [] }
        return [main] + cameras.filter { $0.id != main.id && !excluded.contains($0.id) && $0.isConnected }
    }

    func key(of camera: RemoteCamera) -> String? {
        recordingCameras.firstIndex { $0.id == camera.id }.map { String(Array("abcdefgh")[min($0, 7)]) }
    }

    func isLocal(_ camera: RemoteCamera) -> Bool { localNodes[camera.id] != nil }

    func lens(of camera: RemoteCamera) -> LensInfo? {
        let lenses = camera.hello?.lenses ?? []
        return lenses.first { camera.config.deviceID != nil ? $0.id == camera.config.deviceID : $0.lens == camera.config.lens } ?? lenses.first
    }

    /// Belichtung mit gleicher Helligkeit, aber kurzer Verschlusszeit: weniger Bewegungsunschaerfe beim Drehen (H-3).
    /// Reicht die ISO dafuer nicht, bleibt die Verschlusszeit so lang wie noetig.
    func exposure(for camera: RemoteCamera, shutter wanted: Double) -> (iso: Double, shutter: Double)? {
        guard let lens = lens(of: camera), lens.manualExposure,
              let iso = camera.config.iso ?? camera.status?.iso, let shutter = camera.config.shutter ?? camera.status?.shutter,
              iso > 0, shutter > 0 else { return nil }
        let light = iso * shutter
        let newISO = min(max(light / wanted, lens.minISO), lens.maxISO)
        return (newISO, min(light / newISO, 1 / Double(max(1, camera.config.fps))))
    }

    /// Feste Werte, die noch keine Zahl haben, aus dem aktuellen Zustand der Kamera fuellen. So gilt nach
    /// einem Neustart des Handys wieder genau dieselbe Einstellung, statt eines zufaelligen Startwerts.
    private func fill(_ camera: RemoteCamera) {
        let status = camera.status
        // «Gesperrt» heisst am Handy: genau die aktuellen Werte, als Zahlen.
        if let lens = lens(of: camera), status != nil {
            if camera.config.exposure == .locked, lens.manualExposure {
                camera.config.exposure = .manual
                camera.config.iso = status?.iso
                camera.config.shutter = status?.shutter
            }
            if camera.config.whiteBalance == .locked, lens.manualWhiteBalance { camera.config.whiteBalance = .manual; camera.config.temperature = nil }
            if camera.config.focus == .locked, lens.manualFocus { camera.config.focus = .manual; camera.config.lensPosition = nil }
        }
        if camera.config.exposure == .manual, camera.config.iso == nil || camera.config.shutter == nil {
            let current = camera.config.shutter ?? status?.shutter ?? 0.01
            if let values = exposure(for: camera, shutter: min(current, 0.01)) {
                camera.config.iso = values.iso
                camera.config.shutter = values.shutter
            }
        }
        if camera.config.whiteBalance == .manual, camera.config.temperature == nil {
            camera.config.temperature = status?.temperature
            camera.config.tint = status?.tint
        }
        if camera.config.focus == .manual, camera.config.lensPosition == nil {
            camera.config.lensPosition = status?.lensPosition
        }
    }

    /// Nach jeder Aenderung in der Bedienung: an die Kamera schicken und merken.
    func changed(_ camera: RemoteCamera) {
        fill(camera)
        camera.apply()
        lastConfigs[camera.id] = camera.config
        save(lastConfigs, "lastConfigs")
    }

    /// Belichtung, Fokus und Weissabgleich an der aktuellen Stelle festhalten (H-2).
    /// Wo das Geraet feste Werte kann, werden die aktuellen Zahlen uebernommen (und die Verschlusszeit auf
    /// hoechstens 1/100 s gekuerzt); sonst wird nur gesperrt.
    func lockAll(_ camera: RemoteCamera) {
        let lens = lens(of: camera)
        if camera.config.exposure == .auto { camera.config.exposure = lens?.manualExposure == true ? .manual : .locked }
        if camera.config.focus == .auto { camera.config.focus = lens?.manualFocus == true ? .manual : .locked }
        if camera.config.whiteBalance == .auto { camera.config.whiteBalance = lens?.manualWhiteBalance == true ? .manual : .locked }
        changed(camera)
    }

    /// Zwei feste Einstellungen fuer die beiden Aufgaben der App.
    enum Preset {
        /// Hauptkamera 1×, 4K, hochkant: moeglichst viele Pixel auf der Person.
        case scan
        /// Ultraweitwinkel: der ganze Koerper passt auch in kleinen Raeumen ins Bild.
        case tracking
    }

    /// Gibt es an diesem Geraet die Linsen eines Handys (und damit etwas umzustellen)?
    func hasPhoneLenses(_ camera: RemoteCamera) -> Bool {
        camera.hello?.lenses.contains { $0.lens == .wide || $0.lens == .ultraWide } ?? false
    }

    /// Linse und Format, die eine Voreinstellung an diesem Geraet ergibt.
    private func target(_ preset: Preset, for camera: RemoteCamera) -> (lens: LensInfo, format: FormatInfo?)? {
        guard let lenses = camera.hello?.lenses, hasPhoneLenses(camera) else { return nil }
        let wanted: Lens = preset == .scan ? .wide : .ultraWide
        guard let lens = lenses.first(where: { $0.lens == wanted }) ?? lenses.first(where: { $0.lens == .wide }) else { return nil }
        let sizes: [(Int, Int)] = preset == .scan ? [(3840, 2160)] : [(1920, 1440), (1920, 1080)]
        let format = sizes.lazy.compactMap { size in lens.formats.first { $0.width == size.0 && $0.height == size.1 && $0.maxFPS >= 30 } }.first
            ?? lens.formats.first { $0.maxFPS >= 30 } ?? lens.formats.first
        return (lens, format)
    }

    /// Steht die Kamera schon so, wie der Scan sie braucht?
    func isReadyForScan(_ camera: RemoteCamera) -> Bool {
        guard let target = target(.scan, for: camera) else { return true } // kein Handy: nichts umzustellen
        let c = camera.config
        return c.lens == target.lens.lens && c.rotation == 90 && c.fps == 30
            && (target.format.map { $0.width == c.width && $0.height == c.height } ?? true)
    }

    func apply(_ preset: Preset, to camera: RemoteCamera) {
        guard let (lens, format) = target(preset, for: camera) else { return }
        camera.config.lens = lens.lens
        camera.config.deviceID = nil
        if let format {
            camera.config.width = format.width
            camera.config.height = format.height
        }
        camera.config.fps = 30
        if preset == .scan { camera.config.rotation = 90 }
        camera.config.streamEnabled = true
        // Tracking: im weiten Bild ist die Person kleiner, darum mehr Pixel im Livebild
        camera.config.streamMaxSide = preset == .tracking ? 960 : 640
        camera.config.streamFPS = 30
        // Andere Linse, anderes Licht auf dem Sensor: Belichtung und Weissabgleich neu einpendeln lassen.
        camera.config.exposure = .auto
        camera.config.focus = .auto
        camera.config.whiteBalance = .auto
        camera.config.iso = nil
        camera.config.shutter = nil
        camera.config.lensPosition = nil
        camera.config.temperature = nil
        camera.config.tint = nil
        changed(camera)
    }

    /// Fuer das Live-Tracking einstellen, damit der ganze Koerper ins Bild passt: Handys auf
    /// Ultraweitwinkel 0,5x (falls nicht schon), die Mac-Kamera auf 4:3 (1760 x 1328 zeigt bei der
    /// Center-Stage-Kamera oben und unten mehr als 16:9). Ruft das Tracking beim Start auf.
    func prepareForTracking(_ camera: RemoteCamera) {
        if hasPhoneLenses(camera) {
            if camera.config.lens != .ultraWide { apply(.tracking, to: camera) }
            return
        }
        // Der Mac meldet mehrere Kameras (eingebaut, iPhone ueber Continuity): die mit dem 4:3-Format nehmen
        guard camera.id.hasPrefix("mac-"),
              let lens = camera.hello?.lenses.first(where: { l in
                  l.formats.contains { $0.width == 1760 && $0.height == 1328 && $0.maxFPS >= 30 } }),
              camera.config.width != 1760 || camera.config.height != 1328 || camera.config.deviceID != lens.id else { return }
        camera.config.deviceID = lens.id
        camera.config.width = 1760
        camera.config.height = 1328
        camera.config.fps = 30
        camera.config.streamMaxSide = max(camera.config.streamMaxSide, 960)
        changed(camera)
    }

    /// Laeuft an dieser Kamera noch etwas automatisch?
    /// Dazu zaehlt auch «gesperrt» ohne Zahlen: das haelt nur bis zum naechsten Start der Handy-App und friert
    /// dann ein, was die Kamera in dem Moment gerade sieht.
    func needsSetup(_ camera: RemoteCamera) -> Bool {
        let c = camera.config, lens = lens(of: camera)
        if c.exposure == .auto || c.whiteBalance == .auto || c.focus == .auto { return true }
        if lens?.manualExposure == true, c.exposure != .manual || c.iso == nil || c.shutter == nil { return true }
        if lens?.manualWhiteBalance == true, c.whiteBalance != .manual || c.temperature == nil { return true }
        return false
    }

    /// Die festgehaltenen Werte in Worten, oder nil, solange noch Automatik laeuft.
    func lockSummary(_ camera: RemoteCamera) -> String? {
        guard !needsSetup(camera), let status = camera.status else { return nil }
        var parts: [String] = []
        if let iso = status.iso, let shutter = status.shutter, shutter > 0 {
            parts.append("ISO \(Int(iso.rounded())), 1/\(Int((1 / shutter).rounded())) s")
        }
        if let kelvin = status.temperature { parts.append("\(Int((kelvin / 50).rounded()) * 50) K") }
        return parts.isEmpty ? "gesperrt" : parts.joined(separator: ", ")
    }

    /// Steht die Kamera an ihrem Platz: alles auf Automatik, einpendeln lassen, dann Belichtung, Fokus und
    /// Weissabgleich mit festen Zahlen sperren und die Lage als Ausgangslage merken (H-2, H-18).
    func setupCameras(_ list: [RemoteCamera]? = nil) async {
        let cameras = (list ?? recordingCameras).filter(\.isConnected)
        guard !cameras.isEmpty, !settingUp else { return }
        settingUp = true
        defer { settingUp = false }
        for camera in cameras {
            camera.config.exposure = .auto
            camera.config.focus = .auto
            camera.config.whiteBalance = .auto
            camera.config.iso = nil
            camera.config.shutter = nil
            camera.config.lensPosition = nil
            camera.config.temperature = nil
            camera.config.tint = nil
            changed(camera)
        }
        // Die Automatik braucht ein bis zwei Sekunden; der Zustand kommt einmal pro Sekunde vom Geraet.
        try? await Task.sleep(nanoseconds: 3_500_000_000)
        for camera in cameras {
            lockAll(camera)
            camera.confirmPosition()
        }
        try? await Task.sleep(nanoseconds: 1_500_000_000)
    }

    func pair(_ found: Hub.Found, code: String) {
        let digits = code.filter(\.isNumber)
        guard digits.count == 6 else {
            message = "Der Kopplungscode hat sechs Ziffern und steht auf dem Bildschirm des Handys."
            return
        }
        hub.pair(found, code: digits)
    }

    func remove(_ camera: RemoteCamera) {
        hub.remove(camera)
        localNodes.removeValue(forKey: camera.id)?.stop()
    }

    func addMacCamera() {
        Task {
            guard await CameraSource.authorize() else {
                message = "Kein Zugriff auf die Kamera. In den Systemeinstellungen unter Datenschutz › Kamera für Splattwin erlauben."
                return
            }
            addLocal(id: "mac-\(localNodes.count + 1)", name: "Mac-Kamera", source: CameraSource())
        }
    }

    func addVideoFile(_ url: URL) {
        addLocal(id: "datei-\(url.deletingPathExtension().lastPathComponent)", name: "Datei \(url.lastPathComponent)", source: FileSource(url: url))
    }

    func addTestPattern() {
        addLocal(id: "test-\(localNodes.count + 1)", name: "Testbild", source: SyntheticSource())
    }

    private func addLocal(id: String, name: String, source: FrameSource) {
        guard localNodes[id] == nil else { return }
        let code = Link.randomCode()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Splattwin/\(id)")
        let node = CameraNode(name: name, model: "Mac", system: "macOS \(ProcessInfo.processInfo.operatingSystemVersionString)",
                              source: source, code: code, directory: directory)
        node.onReady = { [weak self] port in
            Task { @MainActor in self?.hub.addLocal(id: id, name: name, port: port, code: code) }
        }
        do {
            try node.start(advertise: false, loopbackOnly: true)
            localNodes[id] = node
        } catch {
            message = "\(name) lässt sich nicht starten: \(error.localizedDescription)"
        }
    }

    /// Videodatei von vorne abspielen (nur fuer Tests mit einer Datei als Kamera).
    func restartFile(_ camera: RemoteCamera) {
        localNodes[camera.id]?.source.start()
    }

    func saveSetup(_ name: String) {
        let setup = Setup(name: name, configs: Dictionary(uniqueKeysWithValues: cameras.map { ($0.id, $0.config) }),
                          baseline: baseline, main: mainCameraID)
        setups.removeAll { $0.name == name }
        setups.append(setup)
    }

    func loadSetup(_ setup: Setup) {
        baseline = setup.baseline
        mainCameraID = setup.main ?? mainCameraID
        for (id, config) in setup.configs {
            lastConfigs[id] = config
            if let camera = hub.camera(id) {
                camera.config = config
                camera.apply()
            }
        }
        save(lastConfigs, "lastConfigs")
    }
}
