import Foundation
import SplattwinKit

/// Koerpererkennung fuer die gefuehrte Aufnahme (M-4 bis M-6, Entscheidung 0016): pro Kamera eine native
/// Erkennung mit dem Landmarkenmodell von MediaPipe, dieselbe wie im Live-Tracking. Sie rechnet nur, solange
/// `watch` Kameras nennt (Aufnahme sichtbar oder laufend), und meldet pro Bild eine `PoseObservation`.
@MainActor
final class CapturePose {
    var onObservation: ((String, PoseObservation) -> Void)?

    private struct Watch {
        let camera: RemoteCamera
        let tap: UUID
        let detector: VisionPoseDetector
    }

    private var watched: [String: Watch] = [:]
    private var model: URL?
    private let face = FaceCamera()

    /// Fehler beim Laden des Modells, sobald eine Erkennung es versucht hat.
    var error: String? { watched.values.lazy.compactMap(\.detector.landmarkerError).first }

    /// Diese Kameras beobachten (leer = nichts rechnen). Schon beobachtete Kameras behalten ihre Erkennung.
    func watch(_ cameras: [RemoteCamera], model: URL?) {
        if model != self.model { stop() }
        self.model = model
        guard let model else { return stop() }
        for (id, entry) in watched where !cameras.contains(where: { $0 === entry.camera }) {
            entry.camera.frames.remove(entry.tap)
            watched[id] = nil
        }
        for camera in cameras where watched[camera.id] == nil {
            let id = camera.id, face = face, gate = Gate()
            let detector = VisionPoseDetector(label: "aufnahme.\(id)", options: .init(landmarkerModel: model))
            let tap = camera.frames.add { [weak self] _, jpeg, hubTime in
                // hubTime: Aufnahmezeit auf der Mac-Uhr. Ist die Erkennung beschaeftigt, verwirft sie das Bild.
                detector.submit(jpeg: jpeg, stamp: hubTime, wantHands: false, wantFace: face.id == id) { frame in
                    // Hoechstens eine Beobachtung pro Kamera unterwegs zur Oberflaeche.
                    guard gate.enter() else { return }
                    let observation = PoseObservation(frame: frame)
                    Task { @MainActor in
                        gate.leave()
                        guard let self, self.watched[id]?.detector === detector else { return }
                        self.onObservation?(id, observation)
                    }
                }
            }
            watched[id] = Watch(camera: camera, tap: tap, detector: detector)
        }
    }

    func stop() {
        for entry in watched.values { entry.camera.frames.remove(entry.tap) }
        watched = [:]
    }

    /// Fuer diese Kamera zusaetzlich die Kopfdrehung messen (Gesichtsscan); nil schaltet es wieder ab.
    func setFaceCamera(_ id: String?) { face.id = id }
}

/// Kamera des Gesichtsscans, von den Bild-Rueckrufen (Netz-Strang) gelesen.
private final class FaceCamera: @unchecked Sendable {
    private let lock = NSLock()
    private var value: String?
    var id: String? {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}

/// Laesst hoechstens einen Durchgang gleichzeitig zu.
private final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var busy = false
    func enter() -> Bool { lock.withLock { busy ? false : { busy = true; return true }() } }
    func leave() { lock.withLock { busy = false } }
}
