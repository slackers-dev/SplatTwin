import SplattwinKit
import SwiftUI

/// Live-Tracking in der App: Kamera waehlen, Erkennung und Tracking laufen hier, die Bühne im Browser
/// bekommt nur noch die fertigen Livebilder (Entscheidung 0012).
struct TrackingView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        TrackingContent(tracking: model.tracking)
            .navigationTitle("Tracking")
    }
}

private struct TrackingContent: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var tracking: TrackingModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                controls
                if let note = tracking.detectionNote {
                    Label(note, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.orange)
                }
                TrackingLiveImage(tracking: tracking, live: tracking.live)
                    .frame(height: 340)
                HStack(alignment: .top, spacing: 16) {
                    VStack(alignment: .leading, spacing: 16) {
                        TrackingStatus(tracking: tracking, live: tracking.live)
                        stage
                        lenses
                    }
                    .frame(maxWidth: .infinity)
                    settings.frame(width: 340)
                }
                cameraTable
            }
            .padding(16)
        }
        .onAppear { tracking.refreshRuns() }
        .sheet(isPresented: Binding(get: { tracking.chessboard != nil }, set: { if !$0 { tracking.cancelChessboard() } })) {
            ChessboardSheet(tracking: tracking)
        }
        .alert("Tracking", isPresented: Binding(get: { tracking.message != nil }, set: { if !$0 { tracking.message = nil } })) {
            Button("OK") { tracking.message = nil }
        } message: {
            Text(tracking.message ?? "")
        }
    }

    // MARK: Kamera und Start

    private var controls: some View {
        HStack(spacing: 14) {
            Picker("Kamera", selection: $tracking.cameraID) {
                Text("wählen").tag(String?.none)
                ForEach(model.cameras) { Text($0.name).tag(String?.some($0.id)) }
            }
            .frame(maxWidth: 240)
            if tracking.running {
                Button { tracking.stop() } label: { Label("Stopp", systemImage: "stop.fill") }
                    .buttonStyle(.borderedProminent).tint(.red)
            } else {
                Button { tracking.start() } label: { Label("Tracking starten", systemImage: "play.fill") }
                    .buttonStyle(.borderedProminent)
                    .disabled(tracking.camera?.isConnected != true || model.run.isActive)
            }
            Button { tracking.recenter() } label: { Label("Position zurücksetzen", systemImage: "scope") }
                .disabled(!tracking.running)
                .help("Die aktuelle Position wird zur Mitte der Bühne, die aktuelle Hüfthöhe zum Stehen.")
            Spacer()
            Button { tracking.openStage() } label: { Label("Bühne öffnen", systemImage: "safari") }
        }
    }

    // MARK: Bühne

    private var stage: some View {
        GroupBox("Bühne") {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Toggle("An die Bühne senden", isOn: $tracking.sending)
                    Spacer()
                    Picker("Platz", selection: $tracking.slot) {
                        ForEach(LiveSlot.allCases, id: \.self) { Text("Platz \($0.rawValue)").tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 180)
                }
                HStack {
                    TextField("Name auf der Bühne (leer = Platz \(tracking.slot.rawValue))", text: $tracking.name)
                        .textFieldStyle(.roundedBorder)
                    if tracking.isRemote {
                        // Die Läufe liegen auf dem anderen Rechner: Name des Ordners in data/runs dort.
                        TextField("Lauf auf dem Server (leer = Roboter)", text: $tracking.run)
                            .textFieldStyle(.roundedBorder).frame(width: 220)
                    } else {
                        Picker("Lauf", selection: $tracking.run) {
                            Text("nur Roboter").tag("")
                            ForEach(runChoices, id: \.self) { Text($0).tag($0) }
                        }
                        .frame(width: 220)
                    }
                }
                HStack {
                    TextField("Server (leer = dieser Rechner)", text: $tracking.server)
                        .textFieldStyle(.roundedBorder)
                    if tracking.isRemote {
                        SecureField("Passwort für Platz \(tracking.slot.rawValue)", text: $tracking.password)
                            .textFieldStyle(.roundedBorder).frame(width: 220)
                    }
                }
                Text("Die Bühne läuft im Browser (live.html). Läuft der Server auf einem anderen Rechner: dessen Presenter-Adresse eintragen (beginnt mit «present.») und das Passwort des Platzes.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(6)
        }
    }

    private var runChoices: [String] {
        var list = tracking.runs
        if !tracking.run.isEmpty, !list.contains(tracking.run) { list.insert(tracking.run, at: 0) }
        return list
    }

    // MARK: Kameradaten

    private var lenses: some View {
        GroupBox("Kameradaten") {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Kamera:").frame(width: 80, alignment: .leading)
                    Text(Self.describe(tracking.lens ?? tracking.intrinsics(of: tracking.camera)))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Schachbrett …") { tracking.startChessboard() }
                        .disabled(tracking.camera?.isConnected != true)
                    if tracking.hasChessboard {
                        Button("Löschen") { tracking.clearChessboard() }
                    }
                }
                Text("Die Handys liefern Brennweite und Bildmitte selbst. Mit dem Schachbrett misst der Server zusätzlich die Verzeichnung der Linse.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .monospacedDigit()
            .padding(6)
        }
    }

    static func describe(_ k: LensIntrinsics?) -> String {
        guard let k else { return "unbekannt, Öffnungswinkel geschätzt" }
        let fovX = 2 * atan(0.5 / k.fx) * 180 / .pi, fovY = 2 * atan(0.5 / k.fy) * 180 / .pi
        let source = switch k.source {
        case "chessboard": "Schachbrett, \(k.views) Ansichten"
        case "device": "vom Gerät gemessen"
        default: "geschätzt"
        }
        return String(format: "%.0f° × %.0f° · %d×%d · ", fovX, fovY, k.width, k.height) + source
    }

    // MARK: Einstellungen

    private var settings: some View {
        GroupBox("Einstellungen") {
            VStack(alignment: .leading, spacing: 8) {
                LabeledSlider(title: "Menschliche Posen (Prior)", value: $tracking.priorStrength, range: 0...1, step: 0.05,
                              text: { $0 == 0 ? "aus" : String(format: "%.0f %%", $0 * 100) })
                    .help("Zieht das Skelett zur nächsten menschlichen Haltung, gelernt aus der CMU-Bewegungsdatenbank. Unsichere und verdeckte Glieder folgen dem Prior stärker. Höher = natürlicher, aber träger bei ungewöhnlichen Posen.")
                Divider()
                Picker("Körper", selection: $tracking.bodySource) {
                    Text("MediaPipe").tag(BodySource.mediapipe)
                    Text("GVHMR (Pod)").tag(BodySource.gvhmr)
                }
                .pickerStyle(.segmented)
                .help("Woher der Körper kommt. Hände und Gesicht bleiben immer von MediaPipe. GVHMR rechnet auf dem Pod genauer und ruhiger und liefert Gelenkwinkel (Entscheidungen 0017, 0020), kommt aber um die Verzögerung später an. Kommt 1 s nichts vom Pod, nimmt die App wieder MediaPipe. Server und Tunnel: scripts/pod-do/README.md.")
                if tracking.bodySource == .gvhmr {
                    TextField("Server (leer = ws://127.0.0.1:8765, Tunnel)", text: $tracking.gvhmrServer)
                        .textFieldStyle(.roundedBorder)
                    Stepper(value: $tracking.gvhmrDelay, in: 0...30) {
                        Text("Verzögerung \(tracking.gvhmrDelay) Bilder (etwa \(tracking.gvhmrDelay * 33) ms)")
                    }
                    .help("So viele Bilder schaut GVHMR in die Zukunft. Mehr ist genauer und ruhiger, aber später. Gemessen: 0 Bilder 25 mm, 10 Bilder 18 mm, 30 Bilder 14 mm Abweichung vom Ergebnis offline.")
                }
                Divider()
                Toggle("Kalman-Filter (sonst Rohwerte)", isOn: $tracking.settings.output.useFilter)
                LabeledSlider(title: "Glättung", value: $tracking.settings.track.smoothing, range: 0...1, step: 0.05,
                              text: { $0 == 0 ? "aus" : String(format: "%.0f %%", $0 * 100) })
                    .disabled(!tracking.settings.output.useFilter)
                Divider()
                Toggle("Finger tracken (sonst neutrale Hand, folgt dem Unterarm)", isOn: $tracking.settings.track.fingers)
                Toggle("Gesicht (Kopf und Mund)", isOn: Binding(
                    get: { tracking.settings.track.face && tracking.settings.output.face },
                    set: { tracking.settings.track.face = $0; tracking.settings.output.face = $0 }))
                Toggle("Hüfthöhe (in die Knie gehen)", isOn: $tracking.settings.output.height)
                Toggle("Nur Oberkörper", isOn: $tracking.settings.output.upper)
                Toggle("Im Raum bewegen", isOn: $tracking.settings.output.move)
                    .disabled(tracking.settings.output.upper)
                Toggle("Spiegeln", isOn: $tracking.settings.output.mirror)
                DisclosureGroup("Filter für Fachleute") {
                    LabeledSlider(title: "Prozessrauschen σa", value: $tracking.settings.track.sigmaA, range: 0.5...40, step: 0.5,
                                  text: { String(format: "%.1f m/s²", $0) })
                    LabeledSlider(title: "Messrauschen σz", value: Binding(
                        get: { tracking.settings.track.sigmaZ * 100 }, set: { tracking.settings.track.sigmaZ = $0 / 100 }),
                                  range: 0.2...10, step: 0.2, text: { String(format: "%.1f cm", $0) })
                }
                HStack {
                    Spacer()
                    Button("Standardwerte") { tracking.resetSettings() }
                }
            }
            .padding(6)
        }
    }

    // MARK: Kameratabelle

    private var cameraTable: some View {
        GroupBox("Kameras") {
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 6) {
                GridRow {
                    Text("Kamera"); Text("Linse"); Text("Livebild"); Text("Verzögerung"); Text("Öffnungswinkel"); Text("Verzeichnung")
                }
                .font(.caption).foregroundStyle(.secondary)
                ForEach(model.cameras) { TrackingRow(camera: $0) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(6)
            let phones = model.cameras.filter { $0.isConnected && model.hasPhoneLenses($0) }
            if !phones.isEmpty {
                HStack {
                    Button("Für Tracking einstellen: Ultraweitwinkel") { phones.forEach { model.apply(.tracking, to: $0) } }
                    Spacer()
                }
                .padding(.horizontal, 6).padding(.bottom, 6)
            }
        }
    }
}

// MARK: - Bausteine

private struct LabeledSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let text: (Double) -> String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                Spacer()
                Text(text(value)).monospacedDigit().foregroundStyle(.secondary)
            }
            Slider(value: $value, in: range, step: step)
        }
    }
}

/// Livebild der Kamera mit den erkannten Punkten.
private struct TrackingLiveImage: View {
    @ObservedObject var tracking: TrackingModel
    @ObservedObject var live: TrackingLive

    /// Farbe des Koerpers vom Server in der Vorschau
    private let remoteColor = Color.pink

    var body: some View {
        // Eigener Takt: ohne neue Snapshots (Kamera faellt aus) muss das Skelett trotzdem verschwinden.
        TimelineView(.periodic(from: .now, by: 0.5)) { _ in content }
    }

    private var content: some View {
        let camera = tracking.camera
        let s = live.snapshot
        let points = s.image
        let hands = s.hands
        let fresh = tracking.running && Clock.now - s.lastFrame < 1
        return ZStack {
            if let camera {
                CameraPicture(camera: camera) {
                    if fresh, let points {
                        LandmarkOverlay(points: points, hands: hands)
                    }
                    // Koerper vom Server (Entscheidung 0017): kommt um die Verzoegerung spaeter als das Bild
                    if fresh, s.remoteActive, let g = s.remoteImage {
                        Skeleton(points: g.map { [$0.x, $0.y, $0.visibility] })
                            .stroke(remoteColor, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                            .allowsHitTesting(false)
                    }
                }
            } else {
                Color.black
                Text("Kamera wählen")
                    .foregroundStyle(.secondary).padding()
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(alignment: .bottomLeading) {
            if tracking.running, s.remoteActive {
                HStack(spacing: 10) {
                    Label("MediaPipe", systemImage: "circle.fill").foregroundStyle(.green)
                    Label("GVHMR (\(tracking.gvhmrDelay) Bilder später)", systemImage: "circle.fill")
                        .foregroundStyle(remoteColor)
                }
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(.black.opacity(0.55), in: Capsule())
                .padding(8)
            }
        }
        .overlay(alignment: .topLeading) {
            Text("Kamera" + (camera.map { " · \($0.name)" } ?? ""))
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(.black.opacity(0.55), in: Capsule())
                .foregroundStyle(.white)
                .padding(8)
        }
    }
}

/// Livebild einer Kamera (neuestes Bild), darueber beliebiger Inhalt im Bildrahmen.
private struct CameraPicture<Overlay: View>: View {
    @ObservedObject var camera: RemoteCamera
    @ViewBuilder var overlay: () -> Overlay

    var body: some View {
        ZStack {
            Color.black
            if let image = camera.image, camera.isConnected {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .overlay { overlay() }
            } else {
                Text(camera.isConnected ? "Kein Bild" : CameraText.state(camera))
                    .foregroundStyle(.secondary)
                    .padding()
            }
        }
    }
}

/// Skelett und Handpunkte (Bildkoordinaten 0..1).
private struct LandmarkOverlay: View {
    let points: [Landmark]
    let hands: [[Landmark]]

    var body: some View {
        ZStack {
            Skeleton(points: points.map { [$0.x, $0.y, $0.visibility] })
                .stroke(Color.green, style: StrokeStyle(lineWidth: 3, lineCap: .round))
            Canvas { context, size in
                for p in points where p.visibility > 0.4 {
                    context.fill(Path(ellipseIn: CGRect(x: p.x * size.width - 3, y: p.y * size.height - 3, width: 6, height: 6)), with: .color(.yellow))
                }
                for hand in hands {
                    for p in hand {
                        context.fill(Path(ellipseIn: CGRect(x: p.x * size.width - 2, y: p.y * size.height - 2, width: 4, height: 4)), with: .color(.cyan))
                    }
                }
            }
        }
        .allowsHitTesting(false)
    }
}

/// Zahlen zum laufenden Tracking.
private struct TrackingStatus: View {
    @ObservedObject var tracking: TrackingModel
    @ObservedObject var live: TrackingLive

    var body: some View {
        // Eigener Takt fuer die Frische-Anzeige, auch wenn keine Snapshots mehr kommen.
        TimelineView(.periodic(from: .now, by: 0.5)) { _ in content }
    }

    private var content: some View {
        let s = live.snapshot
        let now = Clock.now
        let fresh = now - s.lastFrame < 1
        return GroupBox("Status") {
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 5) {
                GridRow {
                    Text("Modus").foregroundStyle(.secondary)
                    Text(!tracking.running ? "gestoppt" : !fresh ? "wartet auf Bilder der Kamera" : "läuft")
                }
                GridRow {
                    Text("Bilder/s").foregroundStyle(.secondary)
                    Text(String(format: "%.0f", fresh ? s.fps : 0))
                }
                GridRow {
                    Text("Rechenzeit").foregroundStyle(.secondary)
                    Text(String(format: "%.0f ms · Aufnahme bis gesendet %.0f ms", s.detectionMs, s.latencyMs))
                }
                GridRow {
                    Text("Person").foregroundStyle(.secondary)
                    Text(!fresh ? "–" : s.personSeen ? (s.hasFace ? "erkannt, Gesicht erkannt" : "erkannt") : "niemand im Bild")
                }
                GridRow {
                    Text("Körperregeln").foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        let r = s.rules
                        Text(!fresh ? "–" : "pro Sekunde: Sprünge \(r.jumps) · Seiten \(r.swaps) · Prior \(r.prior) · "
                            + "Längen \(r.lengths) · Winkel \(r.angles) · Rumpf \(r.pushed + r.knees)")
                        Text(s.lengthsFromModel ? "Knochenlängen vom Avatar «\(tracking.run)»" : "Knochenlängen an der Person gemessen")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .help("Sprünge: verworfene Messungen. Seiten: vertauschte Arme oder Beine zurückgetauscht. Längen: Knochen um mehr als 10 % korrigiert. Winkel: Gelenk oder Kopf begrenzt. Rumpf: Hand oder Ellbogen aus Rumpf oder Kopf geschoben, Knie nicht durchgestreckt.")
                }
                if tracking.bodySource == .gvhmr {
                    GridRow {
                        Text("Körper").foregroundStyle(.secondary)
                        Text(!tracking.running ? "GVHMR, gestoppt"
                             : s.remoteActive ? String(format: "GVHMR · Server %.0f ms · %d Bilder warten", s.remoteServerMs, s.remotePending)
                             : "MediaPipe (GVHMR: \(tracking.gvhmrStatus))")
                            .foregroundStyle(tracking.running && !s.remoteActive ? .orange : .primary)
                    }
                }
                GridRow {
                    Text("Bühne").foregroundStyle(.secondary)
                    Text(!tracking.sending ? "Senden aus"
                         : !tracking.running ? "–"
                         : Self.stageText(tracking.senderStatus))
                }
            }
            .monospacedDigit()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(6)
        }
    }
}

extension TrackingStatus {
    /// Status des Senders fuer die Zeile «Bühne». Der Sender nennt Zuschauer, Platz und ausgelassene Bilder
    /// schon selbst («verbunden · N Zuschauer · …»), hier wird nur der leere Anfangszustand ersetzt.
    static func stageText(_ status: String) -> String {
        status.isEmpty ? "verbinde …" : status
    }
}

/// Schachbrett-Kalibrierung: Brett auf dem Bildschirm, Fortschritt und Abdeckung.
private struct ChessboardSheet: View {
    @ObservedObject var tracking: TrackingModel

    var body: some View {
        let run = tracking.chessboard ?? ChessboardRun()
        VStack(spacing: 14) {
            Text("Schachbrett für die Kamera").font(.title2.weight(.semibold))
            Text("Die Kamera filmt dieses Brett (oder ein ausgedrucktes mit 10 × 7 Feldern). Brett bzw. Kamera aus verschiedenen Winkeln und Abständen zeigen, auch am Bildrand und in den Ecken.")
                .multilineTextAlignment(.center)
                .frame(maxWidth: 640)
            Board().frame(width: 600, height: 420)
            HStack(alignment: .top, spacing: 18) {
                Coverage(corners: run.corners).frame(width: 220, height: 124)
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(value: Double(run.count), total: Double(ChessboardClient.views))
                    Text("\(run.count) / \(ChessboardClient.views) Ansichten · \(run.hint)").monospacedDigit()
                    Text("Das kleine Feld zeigt, wo im Bild schon Ecken gefunden wurden.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .frame(width: 320)
            }
            Button("Abbrechen") { tracking.cancelChessboard() }
                .keyboardShortcut(.cancelAction)
                .disabled(run.computing)
        }
        .padding(24)
    }
}

/// Schachbrett mit 10 x 7 Feldern (9 x 6 innere Ecken, wie der Server sucht), mit weissem Rand.
private struct Board: View {
    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.white))
            let cell = min(size.width / 12, size.height / 9)
            let x0 = (size.width - cell * 10) / 2, y0 = (size.height - cell * 7) / 2
            for r in 0..<7 {
                for c in 0..<10 where (r + c) % 2 == 0 {
                    context.fill(Path(CGRect(x: x0 + Double(c) * cell, y: y0 + Double(r) * cell, width: cell, height: cell)), with: .color(.black))
                }
            }
        }
    }
}

private struct Coverage: View {
    let corners: [[Double]]
    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black.opacity(0.85)))
            for p in corners where p.count >= 2 {
                context.fill(Path(CGRect(x: p[0] * size.width - 1.5, y: p[1] * size.height - 1.5, width: 3, height: 3)),
                             with: .color(Color(red: 0.16, green: 0.62, blue: 0.44)))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}

private struct TrackingRow: View {
    @ObservedObject var camera: RemoteCamera

    var body: some View {
        let k = camera.status?.intrinsics
        GridRow {
            Text(camera.name)
            Text(camera.status?.config.lens.label ?? "–")
            Text(camera.isConnected ? String(format: "%d×%d, %.0f B/s", camera.stats.width, camera.stats.height, camera.stats.fps) : CameraText.state(camera))
            Text(camera.isConnected ? String(format: "%.0f ms", camera.stats.latency * 1000) : "–")
            Text(k.map { String(format: "%.1f° × %.1f° (%@)", $0.fovX, $0.fovY, $0.source == "device" ? "gemessen" : "geschätzt") } ?? "unbekannt")
            Text(k.map { $0.distortion == "corrected" ? "entfernt" : "im Bild" } ?? "–")
        }
        .monospacedDigit()
    }
}
