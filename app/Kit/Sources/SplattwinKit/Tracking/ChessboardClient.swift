import Foundation

// Schachbrett-Kalibrierung ueber den lokalen Server, wie web/src/tracking/calibration-api.ts: einzelne
// Livebilder an /api/chessboard, der Server sucht die Ecken mit OpenCV; nach genug Ansichten rechnet
// /api/calibrate Kameramatrix und Verzeichnung (contracts/intrinsics).

/** Antwort auf ein Bild. */
public struct ChessboardView: Decodable, Equatable, Sendable {
    public var found: Bool
    public var accepted: Bool
    public var count: Int
    /** gefundene Ecken, 0..1 bezogen auf Breite und Hoehe */
    public var corners: [[Double]]?
}

/** Ergebnis von /api/calibrate (contracts/intrinsics.schema.json). */
public struct ChessboardIntrinsics: Decodable, Equatable, Sendable {
    public var fx: Double
    public var fy: Double
    public var cx: Double
    public var cy: Double
    public var dist: [Double]
    public var rms: Double?
    public var width: Int
    public var height: Int
    public var views: Int?

    public var lens: LensIntrinsics {
        LensIntrinsics(fx: fx, fy: fy, cx: cx, cy: cy, dist: dist, width: width, height: height,
                       views: views ?? 1, source: "chessboard")
    }
}

public struct ChessboardError: LocalizedError, Equatable {
    public var text: String
    public var errorDescription: String? { text }
}

public struct ChessboardClient: Sendable {
    /** So viele Ansichten wie im Browser */
    public static let views = 20
    /** Abstand zwischen zwei Bildern in s */
    public static let interval = 0.6

    public var server: URL

    public init(server: URL = LiveSender.defaultServer) {
        self.server = server
    }

    public func post(cam: TrackCamera, jpeg: Data, reset: Bool) async throws -> ChessboardView {
        try await request("api/chessboard", cam: cam, reset: reset, body: jpeg)
    }

    public func calibrate(cam: TrackCamera) async throws -> ChessboardIntrinsics {
        try await request("api/calibrate", cam: cam, reset: false, body: nil)
    }

    private func request<T: Decodable>(_ path: String, cam: TrackCamera, reset: Bool, body: Data?) async throws -> T {
        guard var parts = URLComponents(url: server.appendingPathComponent(path), resolvingAgainstBaseURL: false) else {
            throw ChessboardError(text: "Ungültige Serveradresse")
        }
        parts.queryItems = [URLQueryItem(name: "cam", value: cam.rawValue)] + (reset ? [URLQueryItem(name: "reset", value: "1")] : [])
        var req = URLRequest(url: parts.url!)
        req.httpMethod = "POST"
        req.httpBody = body
        req.timeoutInterval = 30
        let data: Data, response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: req)
        } catch {
            throw ChessboardError(text: "Server nicht erreichbar: \(error.localizedDescription)")
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if !(200..<300).contains(status) {
            let message = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
            throw ChessboardError(text: message ?? "Serverfehler \(status)")
        }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw ChessboardError(text: "Server ohne Kalibrierung. Bitte mit «uv run splattwin serve» starten.")
        }
    }
}
