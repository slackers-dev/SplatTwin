import AppKit
import SplattwinKit

// Ablage und Pipeline (M-9, M-10, M-15): Aufnahmen auflisten, rechnen, exportieren.
extension AppModel {
    func refreshCaptures() {
        captures = store.list()
    }

    func chooseProject() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.message = "Projektordner wählen (darin liegen python/, web/ und data/)."
        if panel.runModal() == .OK, let url = panel.url { projectDir = url }
    }

    func runPipeline(_ name: String) {
        guard !pipelineRunning else { return }
        pipelineLog = ""
        pipelineName = name
        reports[name] = nil
        do {
            try runner.run(["uv", "run", "splattwin", "process", name], in: projectDir,
                           onOutput: { [weak self] in self?.appendLog($0) },
                           onExit: { [weak self] code in
                               guard let self else { return }
                               self.pipelineRunning = false
                               var report = QualityReport(log: self.pipelineLog)
                               if code != 0, report.failure == nil { report.failure = "Pipeline mit Fehler beendet (Code \(code))" }
                               self.reports[name] = report
                               self.refreshCaptures()
                           })
            pipelineRunning = true
        } catch {
            pipelineLog = "Start fehlgeschlagen: \(error.localizedDescription)\n"
        }
    }

    func cancelPipeline() {
        runner.cancel()
    }

    /// Zeilen mit Wagenruecklauf (Fortschrittsanzeigen) ersetzen die vorige Zeile, statt sich zu stapeln.
    private func appendLog(_ text: String) {
        for (index, part) in text.components(separatedBy: "\r").enumerated() {
            if index > 0 {
                if let newline = pipelineLog.lastIndex(of: "\n") { pipelineLog = String(pipelineLog[...newline]) } else { pipelineLog = "" }
            }
            pipelineLog += part
        }
        if pipelineLog.count > 200_000 { pipelineLog = String(pipelineLog.suffix(150_000)) }
    }

    func export(_ name: String) {
        let files = store.exportFiles(name)
        guard !files.isEmpty else { return message = "Für \(name) gibt es noch keinen Splat. Zuerst die Pipeline laufen lassen." }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Hierhin exportieren"
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        let target = folder.appendingPathComponent(name)
        do {
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            for file in files {
                let copy = target.appendingPathComponent(file.lastPathComponent)
                try? FileManager.default.removeItem(at: copy)
                try FileManager.default.copyItem(at: file, to: copy)
            }
            NSWorkspace.shared.activateFileViewerSelecting([target])
        } catch {
            message = "Export fehlgeschlagen: \(error.localizedDescription)"
        }
    }

    func reveal(_ name: String) {
        let run = store.runURL(name)
        let target = FileManager.default.fileExists(atPath: run.path) ? run : store.metaURL(name)
        NSWorkspace.shared.activateFileViewerSelecting([target])
    }
}
