import Foundation

// Vektoren und 3x3-Matrizen wie web/src/core/vec.ts (Port 1:1, gleiche Zahlen bei gleichen Eingaben).
// Hinweis: Diese Datei ist eine Platzhalter-Kopie mit vereinbarter Schnittstelle; beim Zusammenfuehren
// mit dem Port von vec.ts wird angeglichen.

public typealias Vec3 = SIMD3<Double>

/** 3x3-Matrix zeilenweise: [r00, r01, r02, r10, ...] wie Mat3 in vec.ts. */
public struct Mat3: Equatable, Sendable, ExpressibleByArrayLiteral {
    public var m: [Double]

    public init(_ m: [Double]) {
        precondition(m.count == 9, "Mat3 braucht 9 Werte")
        self.m = m
    }

    public init(arrayLiteral elements: Double...) {
        self.init(elements)
    }

    public subscript(_ i: Int) -> Double {
        get { m[i] }
        set { m[i] = newValue }
    }
}

public let IDENTITY: Mat3 = [1, 0, 0, 0, 1, 0, 0, 0, 1]
public let ZERO: Vec3 = Vec3(0, 0, 0)

public func add(_ a: Vec3, _ b: Vec3) -> Vec3 { Vec3(a.x + b.x, a.y + b.y, a.z + b.z) }
public func sub(_ a: Vec3, _ b: Vec3) -> Vec3 { Vec3(a.x - b.x, a.y - b.y, a.z - b.z) }
public func scale(_ a: Vec3, _ s: Double) -> Vec3 { Vec3(a.x * s, a.y * s, a.z * s) }
public func dot(_ a: Vec3, _ b: Vec3) -> Double { a.x * b.x + a.y * b.y + a.z * b.z }
public func norm(_ a: Vec3) -> Double { dot(a, a).squareRoot() }
public func cross(_ a: Vec3, _ b: Vec3) -> Vec3 {
    Vec3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
}

/** R * v */
public func mulMV(_ R: Mat3, _ v: Vec3) -> Vec3 {
    Vec3(R[0] * v.x + R[1] * v.y + R[2] * v.z,
         R[3] * v.x + R[4] * v.y + R[5] * v.z,
         R[6] * v.x + R[7] * v.y + R[8] * v.z)
}

/** R^T * v */
public func mulMtV(_ R: Mat3, _ v: Vec3) -> Vec3 {
    Vec3(R[0] * v.x + R[3] * v.y + R[6] * v.z,
         R[1] * v.x + R[4] * v.y + R[7] * v.z,
         R[2] * v.x + R[5] * v.y + R[8] * v.z)
}

/** A * B */
public func mulMM(_ A: Mat3, _ B: Mat3) -> Mat3 {
    var C = [Double](repeating: 0, count: 9)
    for r in 0..<3 {
        for c in 0..<3 {
            C[r * 3 + c] = A[r * 3] * B[c] + A[r * 3 + 1] * B[3 + c] + A[r * 3 + 2] * B[6 + c]
        }
    }
    return Mat3(C)
}

public func median(_ values: [Double]) -> Double {
    let s = values.sorted()
    return s.isEmpty ? 0 : s[s.count / 2]
}
