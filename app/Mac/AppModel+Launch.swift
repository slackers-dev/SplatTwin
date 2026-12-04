import Combine
import Foundation
import SplattwinKit

// Startargumente fuer Tests ohne Kamera und ohne Bedienung.
extension AppModel {
    /// Fuer Tests ohne Kamera: `--video <Datei>` spielt ein Video als Kamera ab, `--testbild` zeigt ein Testbild,
    /// `--mac-kamera` fuegt die Kamera des Macs hinzu (wie der Knopf unter «Kameras»),
    /// `--auto` startet den Ablauf von selbst und schreibt den Verlauf ins Protokoll, `--stumm` ohne Ansagen.
    func handleLaunchArguments() {
        let arguments = CommandLine.arguments
        if let index = arguments.firstIndex(of: "--video"), index + 1 < arguments.count {
            addVideoFile(URL(fileURLWithPath: arguments[index + 1]))
        }
        if arguments.contains("--testbild") { addTestPattern() }
        if arguments.contains("--mac-kamera") { addMacCamera() }
        if let index = arguments.firstIndex(of: "--name"), index + 1 < arguments.count { captureName = arguments[index + 1] }
        if arguments.contains("--ohne-bewegung") { options.motion = false }
        if arguments.contains("--stumm") { muted = true }
        if arguments.contains("--nur-gesicht") { options.background = false; mode = .face }
        if let index = arguments.firstIndex(of: "--pose-log"), index + 1 < arguments.count {
            poseAlways = true
            // Jede Beobachtung von Kamera A in eine Datei: Zeit, Person da, Blickrichtung, Hinweise.
            FileManager.default.createFile(atPath: arguments[index + 1], contents: nil)
            let handle = FileHandle(forWritingAtPath: arguments[index + 1])
            var seen = 0.0
            $poses.sink { [weak self] poses in
                guard let id = self?.mainCamera?.id, let pose = poses[id], pose.time != seen else { return }
                seen = pose.time
                let line = String(format: "%.3f %d %@ %@ [%@|%@]\n", pose.time, pose.present ? 1 : 0,
                                  pose.yaw.map { String(format: "%.0f", $0) } ?? "-",
                                  pose.headYaw.map { String(format: "%.0f", $0) } ?? "-", pose.hintBody, pose.hintFace)
                handle?.write(Data(line.utf8))
            }.store(in: &bag)
        }
        if arguments.contains("--auto") { poseAlways = true }
        syncPose()
        guard arguments.contains("--auto") else { return }
        setvbuf(stdout, nil, _IOLBF, 0)
        Task {
            // Warten, bis Kamera und Koerpererkennung bereit sind, dann die Datei von vorne beginnen und aufnehmen.
            for _ in 0 ..< 300 {
                try? await Task.sleep(nanoseconds: 200_000_000)
                if poseReady, let main = mainCamera, main.isConnected, main.stats.fps > 5, poses[main.id] != nil { break }
            }
            print("AUTO bereit: Körpererkennung \(poseReady), Kamera \(mainCamera?.name ?? "keine"), Fehler \(poseError ?? "-")")
            if let main = mainCamera { restartFile(main) }
            startCapture()
            var last = ""
            while true {
                try? await Task.sleep(nanoseconds: 500_000_000)
                if phaseTitle != last { last = phaseTitle; print("AUTO \(String(format: "%.1f", Clock.now)) \(phaseTitle)") }
                switch run {
                case .finished(let summary):
                    print("AUTO fertig: \(summary.name)\n" + (summary.lines + summary.notes).joined(separator: "\n"))
                    exit(0)
                case .failed(let text):
                    print("AUTO fehlgeschlagen: \(text)")
                    exit(1)
                default:
                    break
                }
            }
        }
    }
}
