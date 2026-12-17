import Foundation

// Was das Live-Tracking der App sich merkt: die Einstellungen und die Schachbrett-Kalibrierung pro Kamera.

/** Ablage in UserDefaults. */
public struct TrackingStore {
    public let defaults: UserDefaults
    public let prefix: String

    public init(defaults: UserDefaults = .standard, prefix: String = "tracking.") {
        self.defaults = defaults
        self.prefix = prefix
    }

    public func load<T: Decodable>(_ key: String, as type: T.Type = T.self) -> T? {
        defaults.data(forKey: prefix + key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }

    public func save<T: Encodable>(_ key: String, _ value: T?) {
        if let value, let data = try? JSONEncoder().encode(value) {
            defaults.set(data, forKey: prefix + key)
        } else {
            defaults.removeObject(forKey: prefix + key)
        }
    }

    public var settings: LiveTrackingSettings? {
        get { load("settings") }
        nonmutating set { save("settings", newValue) }
    }

    /** Schachbrett-Kalibrierung einer Kamera (nach RemoteCamera.id). */
    public func chessboard(for camera: String) -> LensIntrinsics? {
        let all: [String: LensIntrinsics] = load("chessboard") ?? [:]
        return all[camera]
    }

    public func setChessboard(_ k: LensIntrinsics?, for camera: String) {
        var all: [String: LensIntrinsics] = load("chessboard") ?? [:]
        all[camera] = k
        save("chessboard", all)
    }
}
