import Foundation

// Port von turn.ts aus dem Browser-Prototyp (Git-Tag browser-prototyp) (1:1, gleiche Zahlen bei gleichen Eingaben).
// Drehwinkel einer Person aus der Schulterlinie mitzaehlen (gefuehrte Aufnahme).

/** Winkel auf -180..180 Grad (Rest wie % in JS, Vorzeichen des Dividenden). */
public func wrapDegrees(_ deg: Double) -> Double {
    (deg + 540).truncatingRemainder(dividingBy: 360) - 180
}

/** Blickrichtung aus der Schulterlinie in 3D (Weltpunkte): 0 Grad = schaut in die Kamera. */
public func shoulderYaw(_ world: [Landmark]) -> Double {
    let dx = world[BodyJoint.lSh].x - world[BodyJoint.rSh].x
    let dz = world[BodyJoint.lSh].z - world[BodyJoint.rSh].z
    return (atan2(dz, dx) * 180) / Double.pi
}

/** Zaehlt den gedrehten Winkel und die Drehgeschwindigkeit aus aufeinanderfolgenden Blickrichtungen. */
public final class TurnCounter {
    /** gedrehter Winkel in Grad, Vorzeichen = Drehrichtung */
    public private(set) var turned = 0.0
    /** geglaettete Drehgeschwindigkeit in Grad pro Sekunde */
    public private(set) var speed = 0.0
    private var prevYaw: Double?
    private var prevT: Double

    /** now in Millisekunden wie im Original. */
    public init(yaw: Double?, now: Double) {
        prevYaw = yaw
        prevT = now
    }

    /** Anteil einer ganzen Umdrehung (0..1 und mehr). */
    public var fraction: Double { abs(turned) / 360 }

    /** yaw in Grad oder nil (keine Person), now in Millisekunden. */
    public func update(yaw: Double?, now: Double) {
        if let yaw, let prevYaw, now > prevT {
            let d = wrapDegrees(yaw - prevYaw)
            // Spruenge um fast 180 Grad sind vertauschte Schultern, keine echte Drehung.
            if abs(d) < 60 {
                turned += d
                speed += (abs(d) / ((now - prevT) / 1000) - speed) * 0.05
            }
        }
        if let yaw {
            prevYaw = yaw
            prevT = now
        }
    }
}
