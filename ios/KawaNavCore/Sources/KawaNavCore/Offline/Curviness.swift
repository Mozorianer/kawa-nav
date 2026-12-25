import Foundation

/// How winding a road is, as the sum of its direction changes per kilometre. A port of `Curviness.java`,
/// where the numbers are explained. Coordinates in metres, x east, y north.
enum Curviness {
    static let stepM = 10.0, windowM = 1000.0, minSpanM = 500.0, maxTurn = 30.0
    static let levels = [130.0, 260, 455]

    /// Degrees per km at every point.
    static func atPoints(_ x: [Double], _ y: [Double]) -> [Double] {
        let n = x.count
        var out = [Double](repeating: 0, count: n)
        guard n >= 3 else { return out }
        var along = out
        for i in 1..<n { along[i] = along[i - 1] + ((x[i] - x[i - 1]) * (x[i] - x[i - 1]) + (y[i] - y[i - 1]) * (y[i] - y[i - 1])).squareRoot() }
        let total = along[n - 1]
        guard total >= 2 * stepM else { return out }

        let k = Int(total / stepM) + 1
        var sum = [Double](repeating: 0, count: k + 1), seg = 0
        var px = 0.0, py = 0.0, last: Double?
        for s in 0..<k {
            let d = min(total, Double(s) * stepM)
            while seg < n - 2 && along[seg + 1] < d { seg += 1 }
            let len = along[seg + 1] - along[seg], t = len <= 0 ? 0 : (d - along[seg]) / len
            let sx = x[seg] + (x[seg + 1] - x[seg]) * t, sy = y[seg] + (y[seg + 1] - y[seg]) * t
            if s > 0 {
                let course = atan2(sx - px, sy - py) * 180 / .pi
                // the turn at the sample before this one
                sum[s] = sum[s - 1] + (last.map { min(maxTurn, abs(Geo.angleDiff($0, course))) } ?? 0)
                last = course
            }
            (px, py) = (sx, sy)
        }
        sum[k] = sum[k - 1]
        let half = Int(windowM / 2 / stepM)
        for i in 0..<n {
            let s = min(k - 1, Int((along[i] / stepM).rounded()))
            var a = 0, b = k - 1
            if total > windowM {
                (a, b) = (max(0, s - half), min(k - 1, s + half))
                // the full window also near the ends
                if b - a < 2 * half { if a == 0 { b = min(k - 1, 2 * half) } else { a = max(0, k - 1 - 2 * half) } }
            }
            out[i] = (sum[b + 1] - sum[a]) / (max(Double(b - a) * stepM, minSpanM) / 1000)
        }
        return out
    }

    /// The mean of the points from...to, by length.
    static func between(_ at: [Double], _ x: [Double], _ y: [Double], _ from: Int, _ to: Int) -> Double {
        var sum = 0.0, len = 0.0
        for i in from..<to {
            let l = hypot(x[i + 1] - x[i], y[i + 1] - y[i])
            sum += l * (at[i] + at[i + 1]) / 2
            len += l
        }
        return len <= 0 ? at[from] : sum / len
    }

    /// 0 straight, 1 sweeping, 2 winding, 3 very winding.
    static func level(_ degreesPerKm: Double) -> Int { levels.filter { degreesPerKm >= $0 }.count }
}
