import Foundation
import SplattwinKit

/// Der EasyMocap-Server auf diesem Rechner (Entscheidung 0019, `scripts/easymocap-live/server.py`, Port 8766).
/// Die App startet ihn, wenn «EasyMocap» gewaehlt ist und keine eigene Adresse eingetragen ist, und beendet
/// ihn mit sich. Einen schon laufenden Server (z. B. `make easymocap`) benutzt sie mit und laesst ihn laufen.
/// Eingerichtet wird er einmal mit `make easymocap-setup`.
@MainActor
final class EasymocapServer {
    static let python = "data/tools/easymocap/.venv/bin/python"
    static let script = "scripts/easymocap-live/server.py"

    private var process: Process?

    /// Antwortet etwas auf Port 8766? (Der WebSocket-Server antwortet auf HTTP mit 426, das reicht.)
    static func reachable() async -> Bool {
        guard let url = URL(string: "http://127.0.0.1:8766/") else { return false }
        var request = URLRequest(url: url)
        request.timeoutInterval = 1
        return (try? await URLSession.shared.data(for: request))?.1 is HTTPURLResponse
    }

    /// Laeuft der Server? Sonst aus dem Projektordner starten. Rueckgabe: Hinweis fuer die Oberflaeche, nil = laeuft
    /// oder startet (der Client verbindet sich von selbst, sobald er bereit ist).
    func ensure(projectDir: URL) async -> String? {
        if process?.isRunning == true { return nil }
        if await Self.reachable() { return nil }
        let python = projectDir.appendingPathComponent(Self.python)
        guard FileManager.default.isExecutableFile(atPath: python.path) else {
            return "EasyMocap ist nicht eingerichtet: im Projektordner «make easymocap-setup»"
        }
        let process = Process()
        process.executableURL = python
        process.arguments = [Self.script]
        process.currentDirectoryURL = projectDir
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return "EasyMocap-Server startet nicht (\(Self.script))" }
        self.process = process
        return nil
    }

    /// Beendet den Server, falls die App ihn gestartet hat.
    func terminate() {
        process?.terminate()
        process = nil
    }
}
