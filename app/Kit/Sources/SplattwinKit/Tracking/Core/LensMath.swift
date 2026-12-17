import Foundation

// Geometrie der Linse: vom Bildpunkt zu normierten Bildkoordinaten. Port aus dem Browser-Prototyp (Git-Tag browser-prototyp).
//
// Konventionen
// - Kamerakoordinaten: x nach rechts, y nach unten, z in Blickrichtung.
// - Normierte Bildkoordinaten n = K^-1 * Pixel, also n = [X/Z, Y/Z].

public enum LensMath {
    /** Brennweite in Bildhoehen aus dem vertikalen Oeffnungswinkel. */
    public static func focalFromFov(_ fovYDeg: Double) -> Double { 0.5 / tan((fovYDeg * Double.pi) / 360) }

    /** MediaPipe-Bildpunkt (0..1) -> normierte Bildkoordinaten. */
    public static func normalizePoint(_ p: Landmark, aspect: Double, focal: Double) -> Vec2 {
        Vec2(((p.x - 0.5) * aspect) / focal, (p.y - 0.5) / focal)
    }

    /**
     * Linsenverzeichnung rueckgaengig machen (OpenCV-Modell k1, k2, p1, p2, k3).
     * Eingabe: verzeichnete normierte Koordinaten. Das Modell ist nur vorwaerts
     * geschlossen loesbar, die Umkehrung laeuft als Fixpunkt-Iteration.
     */
    public static func undistort(_ xd: Double, _ yd: Double, _ dist: [Double]) -> Vec2 {
        let k = { (i: Int) -> Double in i < dist.count ? dist[i] : 0 }
        let k1 = k(0), k2 = k(1), p1 = k(2), p2 = k(3), k3 = k(4)
        var x = xd, y = yd
        for _ in 0..<20 {
            let r2 = x * x + y * y
            let radial = 1 + r2 * (k1 + r2 * (k2 + r2 * k3))
            let dx = 2 * p1 * x * y + p2 * (r2 + 2 * x * x)
            let dy = p1 * (r2 + 2 * y * y) + 2 * p2 * x * y
            x = (xd - dx) / radial
            y = (yd - dy) / radial
        }
        return Vec2(x, y)
    }
}
