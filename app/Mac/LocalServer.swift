import Foundation
import SplattwinKit

/// Der Server des Projekts auf diesem Rechner (`splattwin serve`, Port 8931): liefert Bühne, Regie und
/// Viewer aus und nimmt das Live-Tracking entgegen. Die App startet ihn bei Bedarf selbst und beendet ihn
/// mit sich; einen schon laufenden Server (z. B. `make serve`) benutzt sie mit und laesst ihn laufen.
@MainActor
final class LocalServer {
    static let url = LiveSender.defaultServer

    private var process: Process?

    static func reachable() async -> Bool {
        var request = URLRequest(url: url.appendingPathComponent("index.html"))
        request.httpMethod = "HEAD"
        request.timeoutInterval = 1
        return ((try? await URLSession.shared.data(for: request))?.1 as? HTTPURLResponse)?.statusCode == 200
    }

    /// Laeuft der Server? Sonst aus dem Projektordner starten und warten, bis er antwortet.
    func ensure(projectDir: URL) async -> Bool {
        if await Self.reachable() { return true }
        let python = projectDir.appendingPathComponent(".venv/bin/python")
        guard FileManager.default.isExecutableFile(atPath: python.path) else { return false }
        let process = Process()
        process.executableURL = python
        process.arguments = ["-m", "splattwin", "serve"]
        process.currentDirectoryURL = projectDir
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = PipelineRunner.searchPath // der Server ruft ffmpeg auf
        process.environment = environment
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return false }
        self.process = process
        for _ in 0 ..< 30 {
            try? await Task.sleep(nanoseconds: 200_000_000)
            if await Self.reachable() { return true }
        }
        return false
    }

    /// Beendet den Server, falls die App ihn gestartet hat.
    func terminate() {
        process?.terminate()
        process = nil
    }
}
