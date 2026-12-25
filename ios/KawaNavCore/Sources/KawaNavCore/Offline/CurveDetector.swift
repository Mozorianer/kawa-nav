import Foundation

/// A bend on a line: a port of `CurveDetector.java`, with its thresholds.
public struct Bend: Equatable {
    /// Metres along the line.
    public let from: Double
    public let to: Double
    /// The dash's turn id: slight, normal, sharp, or the U-turn arrow for a hairpin.
    public let turn: Int
    /// Degrees in all, positive to the right.
    public let angle: Double
    /// The tightest part, metres.
    public let radius: Double

    /// 3 hairpin, 2 sharp, 1 normal, 0 slight.
    public var severity: Int { [7, 8].contains(turn) ? 3 : [3, 4].contains(turn) ? 2 : [1, 2].contains(turn) ? 1 : 0 }
    public var isRight: Bool { angle > 0 }

    /// m/s at which a rider leaning so many degrees takes it.
    public func speed(lean: Double) -> Double { (9.81 * radius * tan(min(45, lean) * .pi / 180)).squareRoot() }
}

enum CurveDetector {
    static let step = 5.0, windowM = 30.0, minAngle = 30.0, curving = 7.0

    static func bends(_ path: [Coordinate]) -> [Bend] {
        let ruler = Ruler(path), pts = ruler.each(step)
        guard pts.count >= 4 else { return [] }
        // flat metres from point to point: exact also over a long way
        var courses: [Double] = []
        courses.reserveCapacity(pts.count)
        for i in 1..<pts.count {
            let dx = (pts[i].longitude - pts[i - 1].longitude) * cos(pts[i].latitude * .pi / 180), dy = pts[i].latitude - pts[i - 1].latitude
            courses.append(dx == 0 && dy == 0 ? courses.last ?? 0 : atan2(dx, dy) * 180 / .pi)
        }
        // d[i]: the change at point i + 1
        let d = zip(courses, courses.dropFirst()).map { Geo.angleDiff($0, $1) }, m = d.count
        let half = Int((windowM / step).rounded()) / 2
        var sum = [0.0]
        for v in d { sum.append(sum.last! + v) }
        let win = (0..<m).map { sum[min(m, $0 + half + 1)] - sum[max(0, $0 - half)] }

        var out: [Bend] = [], i = 0
        while i < m {
            guard abs(win[i]) >= curving else {
                i += 1
                continue
            }
            let right = win[i] > 0
            func on(_ v: Double) -> Bool { v != 0 && (v > 0) == right }
            var b = i, j = i + 1, gap = 0
            while j < m {
                if abs(win[j]) >= curving {
                    if !on(win[j]) { break }
                    b = j
                    gap = 0
                } else {
                    gap += 1
                    if gap > 3 { break } // a short straight bit inside one bend
                }
                j += 1
            }
            let from = max(0, i - half), to = min(m - 1, b + half)
            let total = d[from...to].filter(on).reduce(0, +)
            let most = win[i...b].map(abs).max() ?? 0
            let radius = Double(2 * half + 1) * step / (most * .pi / 180)
            if abs(total) >= minAngle {
                // the bend begins where the road itself turns, not where the window first sees it
                let eps = curving / Double(2 * half + 1) / 2
                var first = from, last = to
                while first < to && !(on(d[first]) && abs(d[first]) >= eps) { first += 1 }
                while last > first && !(on(d[last]) && abs(d[last]) >= eps) { last -= 1 }
                out.append(Bend(from: Double(first + 1) * step, to: Double(last + 1) * step, turn: arrow(total, radius), angle: total, radius: radius))
            }
            i = max(b + 1, j)
        }
        return out
    }

    static func arrow(_ angle: Double, _ radius: Double) -> Int {
        let a = abs(angle), right = angle > 0
        if a >= 150 && radius < 35 { return right ? 8 : 7 }
        if a >= 100 || radius < 30 { return right ? 4 : 3 }
        if a >= 55 || radius < 60 { return right ? 2 : 1 }
        return right ? 6 : 5
    }
}
