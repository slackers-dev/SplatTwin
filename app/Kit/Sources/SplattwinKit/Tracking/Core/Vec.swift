import Foundation

// Vektoren und 3x3-Matrizen, Port von vec.ts aus dem Browser-Prototyp (Git-Tag browser-prototyp).
// Vec3 ist SIMD3<Double> (Addition, Subtraktion und Skalierung elementweise wie im Original).
// Skalarprodukt, Laenge und Matrixprodukte sind ausgeschrieben, damit die Rechenreihenfolge
// genau der von vec.ts entspricht und gleiche Eingaben gleiche Zahlen ergeben.
// Bewusst keine freien Funktionen dot/cross/norm: die gibt es auch im Modul simd (Mehrdeutigkeit).

public typealias Vec3 = SIMD3<Double>
public typealias Vec2 = SIMD2<Double>

extension SIMD3 where Scalar == Double {
    /** Skalarprodukt, Reihenfolge wie in vec.ts */
    @inlinable public func dot(_ b: Vec3) -> Double { x * b.x + y * b.y + z * b.z }

    /** Kreuzprodukt */
    @inlinable public func cross(_ b: Vec3) -> Vec3 {
        Vec3(y * b.z - z * b.y, z * b.x - x * b.z, x * b.y - y * b.x)
    }

    /** Laenge */
    @inlinable public var norm: Double { dot(self).squareRoot() }

    /** Als Array [x, y, z] (z. B. fuer JSON) */
    public var array: [Double] { [x, y, z] }
}

/** 3x3-Matrix zeilenweise: [r00, r01, r02, r10, ...], wie Mat3 in vec.ts. */
public struct Mat3: Equatable, Hashable, Sendable, Codable {
    /** 9 Werte zeilenweise */
    public var e: [Double]

    public init(_ e: [Double]) {
        precondition(e.count == 9, "Mat3 braucht 9 Werte")
        self.e = e
    }

    public init(rows r0: Vec3, _ r1: Vec3, _ r2: Vec3) {
        e = [r0.x, r0.y, r0.z, r1.x, r1.y, r1.z, r2.x, r2.y, r2.z]
    }

    public static let identity = Mat3([1, 0, 0, 0, 1, 0, 0, 0, 1])

    @inlinable public subscript(i: Int) -> Double {
        get { e[i] }
        set { e[i] = newValue }
    }

    @inlinable public subscript(row: Int, col: Int) -> Double {
        get { e[row * 3 + col] }
        set { e[row * 3 + col] = newValue }
    }

    public var transposed: Mat3 { Mat3([e[0], e[3], e[6], e[1], e[4], e[7], e[2], e[5], e[8]]) }

    /** R * v */
    @inlinable public func mul(_ v: Vec3) -> Vec3 {
        Vec3(e[0] * v.x + e[1] * v.y + e[2] * v.z,
             e[3] * v.x + e[4] * v.y + e[5] * v.z,
             e[6] * v.x + e[7] * v.y + e[8] * v.z)
    }

    /** R^T * v */
    @inlinable public func mulT(_ v: Vec3) -> Vec3 {
        Vec3(e[0] * v.x + e[3] * v.y + e[6] * v.z,
             e[1] * v.x + e[4] * v.y + e[7] * v.z,
             e[2] * v.x + e[5] * v.y + e[8] * v.z)
    }

    /** A * B */
    public func mul(_ B: Mat3) -> Mat3 {
        var C = [Double](repeating: 0, count: 9)
        for r in 0..<3 {
            for c in 0..<3 {
                C[r * 3 + c] = e[r * 3] * B.e[c] + e[r * 3 + 1] * B.e[3 + c] + e[r * 3 + 2] * B.e[6 + c]
            }
        }
        return Mat3(C)
    }

    public static func * (A: Mat3, B: Mat3) -> Mat3 { A.mul(B) }
    public static func * (A: Mat3, v: Vec3) -> Vec3 { A.mul(v) }
}

/** Die Funktionen aus vec.ts unter ihren Originalnamen, fuer 1:1 portierten Code. */
public enum VecMath {
    public static let identity = Mat3.identity
    public static let zero = Vec3(0, 0, 0)

    @inlinable public static func add(_ a: Vec3, _ b: Vec3) -> Vec3 { a + b }
    @inlinable public static func sub(_ a: Vec3, _ b: Vec3) -> Vec3 { a - b }
    @inlinable public static func scale(_ a: Vec3, _ s: Double) -> Vec3 { a * s }
    @inlinable public static func dot(_ a: Vec3, _ b: Vec3) -> Double { a.dot(b) }
    @inlinable public static func norm(_ a: Vec3) -> Double { a.norm }
    @inlinable public static func cross(_ a: Vec3, _ b: Vec3) -> Vec3 { a.cross(b) }
    /** R * v */
    @inlinable public static func mulMV(_ R: Mat3, _ v: Vec3) -> Vec3 { R.mul(v) }
    /** R^T * v */
    @inlinable public static func mulMtV(_ R: Mat3, _ v: Vec3) -> Vec3 { R.mulT(v) }
    /** A * B */
    public static func mulMM(_ A: Mat3, _ B: Mat3) -> Mat3 { A.mul(B) }

    /** Median wie in vec.ts: bei gerader Anzahl das obere der beiden mittleren Elemente, leer = 0. */
    public static func median(_ values: [Double]) -> Double {
        let s = values.sorted()
        return s.isEmpty ? 0 : s[s.count / 2]
    }
}
