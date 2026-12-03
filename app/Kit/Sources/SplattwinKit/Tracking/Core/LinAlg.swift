import Foundation

// Kleine dichte Gleichungssysteme (Gauss mit Pivotsuche), Port von linalg.ts aus dem Browser-Prototyp (Git-Tag browser-prototyp).
// Fuer EKF und Stereo-Kalibrierung, die Matrizen haben hoechstens 6 Zeilen.

public enum LinAlg {
    /** Matrix als Zeilen */
    public typealias Matrix = [[Double]]

    public static func zeros(_ r: Int, _ c: Int) -> Matrix {
        Array(repeating: Array(repeating: 0, count: c), count: r)
    }

    public static func mul(_ A: Matrix, _ B: Matrix) -> Matrix {
        let cols = B[0].count
        return A.map { row in
            (0..<cols).map { j in
                var s = 0.0
                for k in 0..<row.count { s += row[k] * B[k][j] }
                return s
            }
        }
    }

    public static func transpose(_ A: Matrix) -> Matrix {
        (0..<A[0].count).map { j in A.map { $0[j] } }
    }

    /** Inverse (Gauss-Jordan), nil falls singulaer. */
    public static func inverse(_ M: Matrix) -> Matrix? {
        let n = M.count
        var A: Matrix = M.enumerated().map { i, row in row + (0..<n).map { j in i == j ? 1 : 0 } }
        for c in 0..<n {
            var p = c
            for r in (c + 1)..<max(n, c + 1) where abs(A[r][c]) > abs(A[p][c]) { p = r }
            if abs(A[p][c]) < 1e-15 { return nil }
            A.swapAt(c, p)
            let d = A[c][c]
            for k in 0..<(2 * n) { A[c][k] /= d }
            for r in 0..<n where r != c {
                let f = A[r][c]
                for k in 0..<(2 * n) { A[r][k] -= f * A[c][k] }
            }
        }
        return A.map { Array($0[n...]) }
    }

    /** Loest A x = b, nil falls singulaer. */
    public static func solve(_ A: Matrix, _ b: [Double]) -> [Double]? {
        let n = b.count
        var M: Matrix = A.enumerated().map { i, row in row + [b[i]] }
        for c in 0..<n {
            var p = c
            for r in (c + 1)..<max(n, c + 1) where abs(M[r][c]) > abs(M[p][c]) { p = r }
            if abs(M[p][c]) < 1e-14 { return nil }
            M.swapAt(c, p)
            for r in (c + 1)..<max(n, c + 1) {
                let f = M[r][c] / M[c][c]
                for k in c...n { M[r][k] -= f * M[c][k] }
            }
        }
        var x = [Double](repeating: 0, count: n)
        for r in stride(from: n - 1, through: 0, by: -1) {
            var s = M[r][n]
            for k in (r + 1)..<max(n, r + 1) { s -= M[r][k] * x[k] }
            x[r] = s / M[r][r]
        }
        return x
    }
}
