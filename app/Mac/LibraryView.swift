import SplattwinKit
import SwiftUI

/// Aufnahmen verwalten, Pipeline starten, Ergebnis ansehen und exportieren (M-9, M-10, M-14, M-15).
struct LibraryView: View {
    @EnvironmentObject private var model: AppModel
    @State private var selected: String?

    private var entry: CaptureEntry? { model.captures.first { $0.name == selected } ?? model.captures.first }

    var body: some View {
        HSplitView {
            List(model.captures, selection: $selected) { item in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(item.name).font(.headline)
                        if item.hasSplat { Image(systemName: "cube.fill").foregroundStyle(.green).help("Splat vorhanden") }
                        if model.pipelineRunning, model.pipelineName == item.name { ProgressView().controlSize(.small) }
                    }
                    Text(item.date.formatted(date: .abbreviated, time: .shortened) + (item.fromApp ? "" : " · ohne Kameradaten"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                .tag(item.name)
            }
            .frame(minWidth: 220, idealWidth: 250, maxWidth: 320)
            if let entry {
                CaptureDetail(entry: entry).frame(minWidth: 480)
            } else {
                ContentUnavailableView("Noch keine Aufnahme", systemImage: "square.stack.3d.up",
                                       description: Text(model.store.isValid ? "Unter «Aufnahme» die erste Drehung aufnehmen."
                                                         : "Projektordner wählen: darin liegen python/, web/ und data/."))
            }
        }
        .navigationTitle("Aufnahmen")
        .toolbar {
            ToolbarItemGroup {
                Button { model.refreshCaptures() } label: { Label("Neu laden", systemImage: "arrow.clockwise") }
                Button { model.chooseProject() } label: { Label("Projektordner …", systemImage: "folder") }
                    .help(model.projectDir.path)
            }
        }
        .onAppear { model.refreshCaptures() }
    }
}

private struct CaptureDetail: View {
    @EnvironmentObject private var model: AppModel
    let entry: CaptureEntry

    private var isCurrent: Bool { model.pipelineName == entry.name }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(entry.name).font(.title2).bold()
                Spacer()
                if model.pipelineRunning, isCurrent {
                    Button("Pipeline abbrechen", role: .destructive) { model.cancelPipeline() }
                } else {
                    Button(entry.meta?.body != nil ? "Kopf rechnen und aufsetzen" : entry.hasSplat ? "Neu rechnen" : "Splat rechnen") { model.runPipeline(entry.name) }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.pipelineRunning)
                }
                Button("Splat ansehen") { model.openPage("viewer.html?run=\(entry.name)") }.disabled(!entry.hasSplat)
                Button("Als Avatar verwenden") {
                    model.tracking.run = entry.name
                    model.section = .tracking
                }
                .disabled(!entry.hasSplat)
                .help("Wählt diesen Lauf im Tracking: Dort die Kameras starten und die Bühne öffnen.")
                Menu {
                    Button("Exportieren …") { model.export(entry.name) }
                    Button("Im Finder zeigen") { model.reveal(entry.name) }
                    Button("Mit denselben Einstellungen wiederholen") { model.captureName = entry.name }
                } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
            }
            if let report = model.reports[entry.name] { ReportView(report: report) }
            if let meta = entry.meta { facts(meta) } else {
                Text("Alte Aufnahme aus dem Browser-Prototyp: nur die Zeiten sind bekannt, keine Kameradaten.").foregroundStyle(.secondary)
            }
            if isCurrent {
                LogView(text: model.pipelineLog)
            } else {
                Spacer()
            }
        }
        .padding(16)
    }

    private func facts(_ meta: CaptureMeta) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(meta.app.cameras, id: \.key) { camera in
                let saved = meta.saved[camera.key]
                Text("Kamera \(camera.key.uppercased()) · \(camera.device) · \(saved?.width ?? 0)×\(saved?.height ?? 0) · "
                    + String(format: "%.1f s · %d Bilder", saved?.seconds ?? 0, camera.frames)
                    + (camera.dropped > 0 ? " · \(camera.dropped) verworfen" : "")
                    + (camera.key == "a" ? "" : String(format: " · Versatz %+.3f s (±%.1f ms)", camera.offset, camera.syncErrorMs)))
                    .font(.callout).monospacedDigit()
            }
            let marks = meta.marks
            Text([
                marks["bgStart"].map { String(format: "Leerer Raum %.1f–%.1f s", $0, marks["bgEnd"] ?? 0) },
                marks["turnStart"].map { String(format: "Körper %.1f–%.1f s (%.0f°)", $0, marks["turnEnd"] ?? 0, abs(marks["turnedDegrees"] ?? 0)) },
                marks["motionStart"].map { String(format: "Bewegung %.1f–%.1f s", $0, marks["motionEnd"] ?? 0) },
                marks["faceStart"].map { String(format: "Gesicht %.1f–%.1f s", $0, marks["faceEnd"] ?? 0) },
                meta.body.map { "Gesicht zu \($0)" },
                String(format: "Körpergrösse %.2f m", meta.height),
            ].compactMap { $0 }.joined(separator: " · "))
                .font(.callout).foregroundStyle(.secondary).monospacedDigit()
            ForEach(meta.notes, id: \.self) { Label($0, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.callout) }
        }
    }
}

/// Qualitaetsbericht der Pipeline mit Ampel (M-10, D-4).
private struct ReportView: View {
    let report: QualityReport

    var body: some View {
        HStack(spacing: 14) {
            Label(report.verdict.capitalized, systemImage: "circle.fill")
                .foregroundStyle(color)
                .font(.headline)
            if let registered = report.registered, let total = report.total {
                Text("\(registered) von \(total) Bildern registriert")
            }
            ForEach(report.arcs.keys.sorted(), id: \.self) { key in
                Text("Kamerabahn \(key.uppercased()): \(report.arcs[key] ?? 0)°")
            }
            ForEach(report.cover.keys.sorted(), id: \.self) { key in
                Text("Person füllt \(report.cover[key] ?? 0) % (\(key.uppercased()))")
            }
            if let failure = report.failure { Text(failure).foregroundStyle(.red).lineLimit(2) }
            Spacer()
        }
        .padding(10)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8))
    }

    private var color: Color {
        switch report.verdict {
        case "gut": return .green
        case "brauchbar": return .yellow
        case "wiederholen": return .red
        default: return .secondary
        }
    }
}

private struct LogView: View {
    let text: String

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                Text(text.isEmpty ? "Noch keine Ausgabe." : text)
                    .font(.system(.caption, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding(8)
                Color.clear.frame(height: 1).id("ende")
            }
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8))
            .onChange(of: text) { proxy.scrollTo("ende") }
        }
    }
}
